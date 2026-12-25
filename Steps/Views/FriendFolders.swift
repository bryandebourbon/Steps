import SwiftUI

struct GroupSelector: View {
    @Environment(FriendStore.self) private var friends
    let onEdit: (String) -> Void

    var body: some View {
        let current = friends.folders.first { $0.id == friends.selectedFolderID }
        SelectorPill(title: current?.name ?? "Groups") {
            Picker("Group", selection: Binding(
                get: { friends.selectedFolderID },
                set: { friends.selectedFolderID = $0 }
            )) {
                ForEach(friends.folders) { folder in
                    Text(folder.name).tag(Optional(folder.id))
                }
            }
            .pickerStyle(.inline)
            Divider()
            if let current {
                Button("Edit group", systemImage: "pencil") { onEdit(current.id) }
            }
            Button("Add group", systemImage: "plus") {
                onEdit(friends.addFolder().id)
            }
        }
        .accessibilityLabel("Group, " + (current?.name ?? "Select group"))
        .accessibilityHint("Choose, edit or add a group")
    }
}

struct AddGroupOrFriendMenu: View {
    @Environment(FriendStore.self) private var friends
    let onEditGroup: (String) -> Void
    let onAddFriend: () -> Void

    var body: some View {
        Menu {
            Button("Add group", systemImage: "person.2.badge.plus") {
                onEditGroup(friends.addFolder().id)
            }
            Button("Add friend", systemImage: "person.badge.plus", action: onAddFriend)
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .selectorGlass()
        .accessibilityLabel("Add group or friend")
    }
}

struct SelectorPill<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        Menu {
            content()
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .frame(height: 44)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .selectorGlass()
    }
}

private extension View {
    @ViewBuilder
    func selectorGlass() -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular.interactive(), in: Capsule())
        } else {
            background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 1))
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
