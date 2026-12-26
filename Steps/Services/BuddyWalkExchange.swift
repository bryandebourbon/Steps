import CryptoKit
import Foundation
import MultipeerConnectivity

@MainActor
final class BuddyWalkExchange: NSObject {
    nonisolated static let codePrefix = "steps-buddy:"
    private static let service = "steps-buddy"
    private static let maximumPayload = 256_000

    private let key: SymmetricKey
    private let tag: String
    private let isHost: Bool
    private var route: BuddyRouteMatcher.Route?
    private var receivedRoute: BuddyRouteMatcher.Route?
    private let friend: String
    private var session: MCSession?
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?
    private var invited: MCPeerID?
    private var connected: MCPeerID?
    private var result: ((BuddyRouteMatcher.Route) -> Void)?
    private var reportError: (() -> Void)?

    private enum Packet: Codable {
        case route(BuddyRouteMatcher.Route)
        case receipt
    }

    nonisolated static func invite(_ raw: String) -> String? {
        guard raw.hasPrefix(codePrefix), let id = UUID(uuidString: String(raw.dropFirst(codePrefix.count))) else {
            return nil
        }
        return codePrefix + id.uuidString
    }

    init(code: String, isHost: Bool, route: BuddyRouteMatcher.Route, friend: String) {
        let bytes = Data(SHA256.hash(data: Data(code.utf8)))
        key = SymmetricKey(data: bytes)
        tag = Data(SHA256.hash(data: bytes)).prefix(16).base64EncodedString()
        self.isHost = isHost
        self.route = route
        self.friend = friend
        super.init()
    }

    func start(onResult: @escaping (BuddyRouteMatcher.Route) -> Void, onError: @escaping () -> Void) {
        result = onResult
        reportError = onError
        let peer = MCPeerID(displayName: UUID().uuidString)
        let session = MCSession(peer: peer, securityIdentity: nil, encryptionPreference: .required)
        self.session = session
        session.delegate = self
        if isHost {
            let advertiser = MCNearbyServiceAdvertiser(peer: peer, discoveryInfo: ["session": tag],
                                                       serviceType: Self.service)
            self.advertiser = advertiser
            advertiser.delegate = self
            advertiser.startAdvertisingPeer()
        } else {
            let browser = MCNearbyServiceBrowser(peer: peer, serviceType: Self.service)
            self.browser = browser
            browser.delegate = self
            browser.startBrowsingForPeers()
        }
    }

    func stop() {
        advertiser?.stopAdvertisingPeer()
        browser?.stopBrowsingForPeers()
        session?.disconnect()
        advertiser = nil
        browser = nil
        session = nil
        connected = nil
        invited = nil
        result = nil
        reportError = nil
        route = nil
        receivedRoute = nil
    }

    private func fail() {
        let callback = reportError
        stop()
        callback?()
    }

    private func send(_ packet: Packet, to peer: MCPeerID, on session: MCSession) -> Bool {
        do {
            let payload = try JSONEncoder().encode(packet)
            guard let sealed = try AES.GCM.seal(payload, using: key).combined else { return false }
            try session.send(sealed, toPeers: [peer], with: .reliable)
            return true
        } catch {
            return false
        }
    }

    private func receive(_ data: Data, from peer: MCPeerID, on session: MCSession) {
        guard session === self.session, peer == invited, let result,
              data.count <= Self.maximumPayload,
              let box = try? AES.GCM.SealedBox(combined: data),
              let payload = try? AES.GCM.open(box, using: key),
              let packet = try? JSONDecoder().decode(Packet.self, from: payload) else { return }
        let remote: BuddyRouteMatcher.Route
        switch packet {
        case .route(let candidate):
            guard candidate.account == friend else { return }
            if isHost {
                guard receivedRoute == nil, let route else { return }
                receivedRoute = candidate
                if !send(.route(route), to: peer, on: session) { fail() }
                return
            }
            guard send(.receipt, to: peer, on: session) else {
                fail()
                return
            }
            remote = candidate
        case .receipt:
            guard isHost, let receivedRoute else { return }
            remote = receivedRoute
        }
        route = nil
        receivedRoute = nil
        self.result = nil
        reportError = nil
        advertiser?.stopAdvertisingPeer()
        browser?.stopBrowsingForPeers()
        result(remote)
    }
}

extension BuddyWalkExchange: MCNearbyServiceAdvertiserDelegate, MCNearbyServiceBrowserDelegate, MCSessionDelegate {
    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peer: MCPeerID,
                                withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        Task { @MainActor in
            guard advertiser === self.advertiser, invited == nil, context == Data(tag.utf8),
                  let session else {
                invitationHandler(false, nil)
                return
            }
            invited = peer
            invitationHandler(true, session)
        }
    }

    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        Task { @MainActor in
            if advertiser === self.advertiser { fail() }
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, foundPeer peer: MCPeerID,
                             withDiscoveryInfo info: [String: String]?) {
        Task { @MainActor in
            guard browser === self.browser, info?["session"] == tag, invited == nil, let session else { return }
            invited = peer
            browser.invitePeer(peer, to: session, withContext: Data(tag.utf8), timeout: 15)
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peer: MCPeerID) {}

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        Task { @MainActor in
            if browser === self.browser { fail() }
        }
    }

    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        Task { @MainActor in
            guard session === self.session, peerID == invited else { return }
            switch state {
            case .connected:
                guard connected == nil else { return }
                connected = peerID
                if !isHost, let route, !send(.route(route), to: peerID, on: session) { fail() }
            case .notConnected:
                if result != nil { fail() }
            case .connecting:
                break
            @unknown default:
                break
            }
        }
    }

    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        Task { @MainActor in receive(data, from: peerID, on: session) }
    }

    nonisolated func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String,
                             fromPeer peerID: MCPeerID) {}

    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String,
                             fromPeer peerID: MCPeerID, with progress: Progress) {}

    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String,
                             fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}
