import SwiftUI

struct BuddyWalkButton: View {
    @Environment(FriendStore.self) private var friends
    @State private var showingWalk = false
    @State private var walk = BuddyWalkSession()

    var body: some View {
        Button {
            showingWalk = true
        } label: {
            Label("Buddy Walk", systemImage: "person.2.fill")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .disabled(friends.accountCreated == nil || friends.friends.isEmpty)
        .sheet(isPresented: $showingWalk, onDismiss: walk.reset) {
            BuddyWalkSheet(walk: walk)
        }
    }
}

private struct BuddyWalkSheet: View {
    @Environment(FriendStore.self) private var friends
    @Environment(\.dismiss) private var dismiss
    let walk: BuddyWalkSession
    @State private var friendCode = ""
    @State private var scanning = false

    var body: some View {
        NavigationStack {
            Form {
                if walk.phase == .idle {
                    Picker("Friend", selection: $friendCode) {
                        Text("Choose a friend").tag("")
                        ForEach(friends.friends) { friend in
                            Text(friend.name).tag(friend.id)
                        }
                    }
                    Text("On both iPhones, choose each other and start a walk. When you’re done, compare in person to earn Walking Buddies.")
                    Text("GPS is recorded during this walk, including while the phone is locked. The routes are shared privately between the two phones when you compare.")
                    Button("Start Buddy Walk") { walk.begin(account: friends.code, friend: friendCode) }
                        .disabled(!friends.friends.contains { $0.id == friendCode })
                }
                if walk.phase == .recording {
                    Label("Recording Buddy Walk", systemImage: "location.fill")
                    Text("Walk together for at least five minutes, then finish on both phones.")
                    Button("Finish Recording") { Task { await walk.finish() } }
                }
                if walk.phase == .requesting || walk.phase == .checking {
                    ProgressView(walk.phase == .requesting ? "Waiting for location access…" : "Checking walking activity…")
                }
                if walk.phase == .ready {
                    Text("One of you shows a code and the other scans it. Keep both phones nearby.")
                    Button("Show Comparison Code", action: walk.showCode)
                    Button("Scan Comparison Code") { scanning = true }
                }
                if walk.phase == .comparing {
                    if let invite = walk.invite, let image = FriendCodeImage.make(invite) {
                        Image(uiImage: image)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 220, height: 220)
                            .padding(12)
                            .background(.white)
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel("Comparison QR code")
                        Text("Ask your friend to scan this code from their Buddy Walk screen.")
                    } else {
                        ProgressView("Comparing walks…")
                    }
                }
                if let message = walk.message {
                    Text(message)
                        .foregroundStyle(walk.phase == .finished ? .primary : .secondary)
                }
            }
            .navigationTitle("Buddy Walk")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(walk.phase == .idle || walk.phase == .finished ? "Done" : "Cancel") {
                        dismiss()
                    }
                }
            }
        }
        .interactiveDismissDisabled(walk.phase != .idle && walk.phase != .finished)
        .onChange(of: friends.code) { _, _ in
            walk.reset()
            dismiss()
        }
        .fullScreenCover(isPresented: $scanning) {
            FriendScanner(onCode: { code in
                scanning = false
                if let code { walk.scan(code) }
            }, validateCode: BuddyWalkExchange.invite)
        }
    }
}
