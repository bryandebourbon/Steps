import SwiftUI

struct FriendFoldersRow: View {
    @Environment(FriendStore.self) private var friends
    var onEdit: () -> Void
    var onAdd: () -> Void
    @State private var lastTap: (id: String, time: Date)?

    var body: some View {
        HStack(spacing: 8.4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8.4) {
                    ForEach(friends.folders) { folder in
                        let selected = friends.selectedFolderID == folder.id
                        Button {
                            open(folder)
                        } label: {
                            pill(folder.name, selected: selected)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(folder.name)
                        .accessibilityHint(selected ? "Edits this group" : "Shows this group. Tap again to edit.")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.leading, 16)
                .padding(.trailing, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            textButton("Add group", action: onAdd)
                .fixedSize()
                .padding(.trailing, 16)
        }
        .frame(height: 36.4)
    }

    private func open(_ folder: FriendFolder) {
        let now = Date()
        let alreadySelected = friends.selectedFolderID == folder.id
        let doubleTap = lastTap?.id == folder.id && now.timeIntervalSince(lastTap?.time ?? .distantPast) < 0.4
        lastTap = (folder.id, now)
        friends.selectedFolderID = folder.id
        if alreadySelected || doubleTap {
            onEdit()
        }
    }

    private func textButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            pill(title, selected: false)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func pill(_ text: String, selected: Bool) -> some View {
        Text(text)
            .font(.system(size: 16.8, weight: selected ? .semibold : .medium))
            .foregroundStyle(selected ? Color.black : Color.white.opacity(0.82))
            .lineLimit(1)
            .padding(.horizontal, 12.6)
            .padding(.vertical, 5.6)
            .background(selected ? Color.white : Color.clear, in: Capsule())
            .overlay {
                Capsule().stroke(Color.white.opacity(selected ? 0 : 0.28), lineWidth: 1.4)
            }
    }
}

struct FriendFolderSheet: View {
    @Environment(FriendStore.self) private var friends
    @Environment(AccountStore.self) private var account
    @Environment(\.dismiss) private var dismiss
    var folderID: String
    @State private var name = ""

    var body: some View {
        NavigationStack {
            List {
                if folder?.kind != .family {
                    Section {
                        TextField("Name", text: $name)
                            .onSubmit { friends.renameFolder(id: folderID, name: name) }
                    }
                }
                Section {
                    youRow
                    ForEach(friends.friends) { friend in
                        Button {
                            friends.setFolderMember(
                                id: folderID,
                                code: friend.id,
                                included: !included(friend.id)
                            )
                        } label: {
                            HStack(spacing: 12) {
                                FaceAvatar(image: friends.memberPhotos[friend.id], name: friend.name, size: 36)
                                Text(friend.name)
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(.white)
                                Spacer()
                                Image(systemName: included(friend.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 20, weight: .medium))
                                    .foregroundStyle(included(friend.id) ? Color.white : Color.white.opacity(0.28))
                            }
                        }
                        .listRowBackground(Color.white.opacity(0.04))
                    }
                } header: {
                    Text("People")
                } footer: {
                    Text("You stay in this group as white. Add people from the friends already in Steps.")
                }
                if folder?.kind != .family {
                    Section {
                        Button("Delete group", role: .destructive) {
                            friends.deleteFolder(id: folderID)
                            dismiss()
                        }
                        .foregroundStyle(.red)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.black)
            .navigationTitle(folder?.name ?? "Group")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        if folder?.kind != .family {
                            friends.renameFolder(id: folderID, name: name)
                        }
                        dismiss()
                    }
                    .foregroundStyle(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            name = folder?.name ?? ""
        }
    }

    private var folder: FriendFolder? {
        friends.folders.first(where: { $0.id == folderID })
    }

    private func included(_ code: String) -> Bool {
        folder?.codes.contains(code) ?? false
    }

    private var youRow: some View {
        HStack(spacing: 12) {
            FaceAvatar(
                image: account.photo,
                name: account.name.isEmpty ? friends.displayName : account.name,
                size: 36
            )
            .overlay(Circle().stroke(Color.white.opacity(0.85), lineWidth: 1.5))
            VStack(alignment: .leading, spacing: 2) {
                Text(account.name.isEmpty ? (friends.displayName.isEmpty ? "You" : friends.displayName) : account.name)
                    .font(.system(size: 16, weight: .semibold))
                Text("Always here")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.45))
            }
            Spacer()
            Circle()
                .fill(Color.white)
                .frame(width: 10, height: 10)
        }
        .listRowBackground(Color.white.opacity(0.04))
    }
}
