import AuthenticationServices
import Foundation
import UIKit
import WidgetKit

@MainActor
@Observable
final class AccountStore {
    private(set) var userID: String?
    var name: String {
        didSet {
            if name.count > 40 {
                name = String(name.prefix(40))
                return
            }
            guard name != oldValue else { return }
            defaults.set(name, forKey: Self.nameKey)
        }
    }
    private(set) var email: String
    private(set) var photo: UIImage?
    private(set) var photoData: Data?
    private(set) var generation = 0
    private(set) var profileToken = 0
    private(set) var signingOut = false

    var isSignedIn: Bool { userID != nil }

    private let defaults = UserDefaults.standard
    private var checkedCredential = false

    private static let userKey = "steps.account.userID"
    private static let nameKey = "steps.account.name"
    private static let emailKey = "steps.account.email"
    private static let pickedPhotoKey = "steps.account.didPickPhoto"

    init() {
        userID = defaults.string(forKey: Self.userKey)
        name = defaults.string(forKey: Self.nameKey) ?? ""
        email = defaults.string(forKey: Self.emailKey) ?? ""
        if userID != nil {
            loadPhoto()
        }
        if defaults.object(forKey: Self.pickedPhotoKey) == nil, photo != nil {
            defaults.set(true, forKey: Self.pickedPhotoKey)
        }
    }

    /// True after this person chooses their own photo. An assigned friend photo can replace anything else.
    var didPickPhoto: Bool {
        defaults.bool(forKey: Self.pickedPhotoKey)
    }

    /// GRID checks the stored Apple ID on launch and keeps the session if Apple doesn't answer in time.
    func restore() async -> Bool {
        guard !checkedCredential else { return false }
        checkedCredential = true
        guard let stored = userID, !stored.isEmpty else { return false }
        let state = await Self.credentialState(for: stored)
        if state == .revoked || state == .notFound {
            signOut()
            return true
        }
        return false
    }

    func signIn(_ credential: ASAuthorizationAppleIDCredential, friendName: String) {
        signingOut = false
        userID = credential.user
        defaults.set(credential.user, forKey: Self.userKey)
        if let mail = credential.email?.trimmingCharacters(in: .whitespacesAndNewlines), !mail.isEmpty {
            email = mail
            defaults.set(mail, forKey: Self.emailKey)
        }
        let friend = friendName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !friend.isEmpty, FriendCode.normalize(friend) == nil {
            name = friend
        } else if let apple = Self.appleName(credential.fullName) {
            name = apple
        }
        generation += 1
        profileToken += 1
    }

    func signOut() {
        signingOut = true
        generation += 1
        userID = nil
        email = ""
        name = ""
        photo = nil
        photoData = nil
        defaults.removeObject(forKey: Self.userKey)
        defaults.removeObject(forKey: Self.emailKey)
        defaults.removeObject(forKey: Self.nameKey)
        defaults.removeObject(forKey: Self.pickedPhotoKey)
        try? FileManager.default.removeItem(at: Self.photoURL)
        publishWidgetPhoto()
        profileToken += 1
    }

    func setPhoto(_ image: UIImage) {
        guard let data = AccountPhoto.jpegData(from: image) else { return }
        defaults.set(true, forKey: Self.pickedPhotoKey)
        photoData = data
        photo = UIImage(data: data)
        try? FileManager.default.createDirectory(
            at: Self.photoURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: Self.photoURL, options: .atomic)
        publishWidgetPhoto()
        profileToken += 1
    }

    func adoptCloudPhoto(_ image: UIImage) {
        guard !didPickPhoto, let data = AccountPhoto.jpegData(from: image) else { return }
        photoData = data
        photo = UIImage(data: data)
        try? FileManager.default.createDirectory(
            at: Self.photoURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: Self.photoURL, options: .atomic)
        publishWidgetPhoto()
    }

    func touchProfile() {
        guard isSignedIn else { return }
        profileToken += 1
    }

    private func loadPhoto() {
        guard let data = try? Data(contentsOf: Self.photoURL), let image = UIImage(data: data) else { return }
        photoData = data
        photo = image
        publishWidgetPhoto()
    }

    private func publishWidgetPhoto() {
        let shared = UserDefaults(suiteName: "group.com.bryandebourbon.steps")
        if let photo, let data = AccountPhoto.cloudJPEG(from: photo) {
            shared?.set(data, forKey: "steps.widget.userPhoto")
        } else {
            shared?.removeObject(forKey: "steps.widget.userPhoto")
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    private static var photoURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Steps/account-photo.jpg")
    }

    private static func appleName(_ components: PersonNameComponents?) -> String? {
        guard let components else { return nil }
        let formatted = PersonNameComponentsFormatter().string(from: components)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !formatted.isEmpty else { return nil }
        return String(formatted.prefix(40))
    }

    private static func credentialState(for userID: String) async -> ASAuthorizationAppleIDProvider.CredentialState? {
        let provider = ASAuthorizationAppleIDProvider()
        return await withTaskGroup(of: ASAuthorizationAppleIDProvider.CredentialState?.self) { group in
            group.addTask {
                try? await provider.credentialState(forUserID: userID)
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                return nil
            }
            guard let first = await group.next() else {
                group.cancelAll()
                return nil
            }
            group.cancelAll()
            return first
        }
    }
}

enum AccountPhoto {
    static func jpegData(from image: UIImage) -> Data? {
        let side: CGFloat = 512
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
        let square = renderer.image { _ in
            let source = image.size
            guard source.width > 0, source.height > 0 else { return }
            let scale = max(side / source.width, side / source.height)
            let width = source.width * scale
            let height = source.height * scale
            image.draw(in: CGRect(x: (side - width) / 2, y: (side - height) / 2, width: width, height: height))
        }
        return square.jpegData(compressionQuality: 0.82)
    }

    static func cloudJPEG(from image: UIImage) -> Data? {
        let side: CGFloat = 96
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
        let square = renderer.image { _ in
            let source = image.size
            guard source.width > 0, source.height > 0 else { return }
            let scale = max(side / source.width, side / source.height)
            let width = source.width * scale
            let height = source.height * scale
            image.draw(in: CGRect(x: (side - width) / 2, y: (side - height) / 2, width: width, height: height))
        }
        return square.jpegData(compressionQuality: 0.55)
    }
}
