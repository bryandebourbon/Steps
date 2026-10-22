import SwiftUI

struct PeopleSearchSheet: View {
    var isActive: Bool
    var onClose: () -> Void
    @Binding var profileOpen: Bool
    @Environment(FriendStore.self) private var friends
    @State private var query = ""
    @State private var members: [MemberProfile] = []
    @State private var failed = false
    @State private var loading = true
    @State private var selected: MemberProfile?
    @FocusState private var focused: Bool

    private var trimmed: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var results: [MemberProfile] {
        let needle = trimmed
        guard !needle.isEmpty else { return [] }
        return members
            .filter { member in
                member.name.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                    || member.email.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                    || member.code.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
            .sorted { lhs, rhs in
                let left = rank(lhs, needle: needle)
                let right = rank(rhs, needle: needle)
                if left != right { return left < right }
                return lhs.listTitle.localizedCaseInsensitiveCompare(rhs.listTitle) == .orderedAscending
            }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchField
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 12)
                content
            }
            .background(Color.black)
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: onClose) {
                        Image(systemName: "chevron.left")
                    }
                    .tint(.white)
                    .accessibilityLabel("Back")
                }
            }
            .navigationDestination(item: $selected) { member in
                MemberProfilePage(member: member)
            }
        }
        .preferredColorScheme(.dark)
        .background(Color.black.ignoresSafeArea())
        .task {
            let directory = await friends.memberDirectory()
            members = directory.members
            failed = directory.failed
            loading = false
        }
        .onChange(of: isActive) { _, active in
            if active {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    if isActive { focused = true }
                }
            } else {
                focused = false
            }
        }
        .onChange(of: selected) { _, member in
            profileOpen = member != nil
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.55))
            TextField("Name, code, or Apple ID email", text: $query)
                .focused($focused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .foregroundStyle(.white)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Color.white.opacity(0.45))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder
    private var content: some View {
        if trimmed.isEmpty {
            if friends.friends.isEmpty {
                hint("Search by name, code, or Apple ID email.")
            } else {
                currentFriends
            }
        } else if loading {
            ProgressView()
                .tint(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if failed {
            hint("Couldn’t search. Check iCloud and try again.")
        } else if results.isEmpty {
            hint("No one matches.")
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(results) { member in
                        Button {
                            selected = member
                        } label: {
                            HStack(spacing: 14) {
                                FaceAvatar(
                                    image: friends.memberPhotos[member.recordName],
                                    name: member.listTitle,
                                    size: 44
                                )
                                Spacer(minLength: 12)
                                Text(member.listTitle)
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .task(id: member.recordName) {
                            await friends.loadMemberPhoto(recordName: member.recordName)
                        }
                    }
                }
                .padding(.bottom, 24)
            }
        }
    }

    private var currentFriends: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(friends.friends) { friend in
                    HStack(spacing: 14) {
                        FaceAvatar(
                            image: friends.memberPhotos[friend.id],
                            name: friend.name,
                            size: 44
                        )
                        Text(friend.name)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Spacer(minLength: 12)
                        Button {
                            friends.remove(code: friend.id)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.7))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Delete \(friend.name)")
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .task(id: friend.id) {
                        await friends.loadMemberPhoto(recordName: friend.id)
                    }
                }
            }
            .padding(.bottom, 12)
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(Color.white.opacity(0.55))
            .multilineTextAlignment(.center)
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func rank(_ member: MemberProfile, needle: String) -> Int {
        let query = needle.lowercased()
        if member.name.lowercased().hasPrefix(query) { return 0 }
        if member.code.lowercased().hasPrefix(query) { return 1 }
        if member.email.lowercased().hasPrefix(query) { return 2 }
        return 3
    }
}

private struct MemberProfilePage: View {
    @Environment(FriendStore.self) private var friends
    @Environment(\.dismiss) private var dismiss
    var member: MemberProfile
    @State private var busy = false
    @State private var status: String?

    private var isFriend: Bool {
        friends.friends.contains { $0.id == member.code }
    }

    private var isMe: Bool {
        member.code == friends.code
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 22) {
                    FaceAvatar(
                        image: friends.memberPhotos[member.recordName],
                        name: member.listTitle,
                        size: 132
                    )
                    .padding(.top, 12)
                    Text(member.listTitle)
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                    goalRow
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
            }
            if let status {
                Text(status)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.7))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 8)
            }
            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    Text("Back")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.white)
                if isMe {
                    Button {} label: {
                        Text("You")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                    .disabled(true)
                } else if isFriend {
                    Button {
                        Task { await toggleFriend() }
                    } label: {
                        Text("Remove")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                    .disabled(busy)
                } else {
                    Button {
                        Task { await toggleFriend() }
                    } label: {
                        Text("Add")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.white)
                    .foregroundStyle(.black)
                    .disabled(busy || friends.friends.count >= FriendStore.friendLimit)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 16)
        }
        .background(Color.black)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .task {
            await friends.loadMemberPhoto(recordName: member.recordName)
        }
    }

    private var goalRow: some View {
        HStack {
            Text("Walking goal")
                .font(.system(size: 16, weight: .semibold))
            Spacer(minLength: 12)
            Text(member.goal > 0 ? StepGoal.label(member.goal) : "—")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.7))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func toggleFriend() async {
        busy = true
        if isFriend {
            friends.remove(code: member.code)
            status = nil
        } else {
            let added = await friends.add(code: member.code)
            status = added ? nil : friends.message
        }
        busy = false
    }
}
