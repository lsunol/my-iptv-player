import SwiftUI

/// "My playlists": pick the active list, add, edit and delete. Credentials are
/// never rendered: a row shows the name, the kind and the host only.
struct ListsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var editing: PlaylistConfig?
    @State private var adding = false
    @State private var pendingDelete: PlaylistConfig?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(model.lists) { list in
                        Button {
                            model.activate(list.id)
                            dismiss()
                        } label: {
                            ListRow(list: list, active: list.id == model.activeListId)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(L("delete"), role: .destructive) { pendingDelete = list }
                            Button(L("ios_edit")) { editing = list }.tint(Theme.secondary)
                        }
                        .contextMenu {
                            Button(L("edit_list"), systemImage: "pencil") { editing = list }
                            Button(L("delete_list"), systemImage: "trash", role: .destructive) { pendingDelete = list }
                        }
                    }
                } footer: {
                    Text(L("ios_list_privacy_help"))
                }
                Section {
                    Button {
                        adding = true
                    } label: {
                        Label(L("add_list"), systemImage: "plus.circle.fill")
                    }
                }
            }
            .navigationTitle(L("lists_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("ios_done")) { dismiss() }
                }
            }
            .sheet(item: $editing) { list in ListFormView(existing: list) }
            .sheet(isPresented: $adding) { ListFormView(existing: nil) }
            .confirmationDialog(
                L("delete_list_title"),
                isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                titleVisibility: .visible,
                presenting: pendingDelete
            ) { list in
                Button(L("delete"), role: .destructive) { model.delete(list.id) }
                Button(L("cancel"), role: .cancel) {}
            } message: { _ in
                Text(L("delete_list_message"))
            }
        }
    }
}

private struct ListRow: View {
    let list: PlaylistConfig
    let active: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: active ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(active ? Theme.primary : Theme.outline)
                .font(.title3)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(list.name).font(.headline).foregroundStyle(Theme.onSurface)
                    Badge(text: list.kind == .xtream ? L("list_kind_xtream") : L("list_kind_url"))
                }
                if let host = list.displayHost {
                    Text(host).font(.caption).foregroundStyle(Theme.onSurfaceVariant)
                }
                Text(list.lastLoadedDate.map { L("list_updated_at", Formatters.updated($0)) } ?? L("header_never_updated"))
                    .font(.caption)
                    .foregroundStyle(Theme.onSurfaceVariant)
            }
            Spacer()
        }
        .contentShape(Rectangle())
    }
}

/// Add or edit a list: an M3U URL, or Xtream server + username + password.
struct ListFormView: View {
    let existing: PlaylistConfig?

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var kind: PlaylistKind = .url
    @State private var url = ""
    @State private var server = ""
    @State private var username = ""
    @State private var password = ""
    @State private var showCredentials = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(L("list_name_hint"), text: $name)
                        .textInputAutocapitalization(.sentences)
                } header: {
                    Text(L("list_name_label"))
                } footer: {
                    Text(L("list_form_subtitle"))
                }

                Section(L("list_method_label")) {
                    Picker(L("list_method_label"), selection: $kind) {
                        Text(L("list_method_url")).tag(PlaylistKind.url)
                        Text(L("list_method_xtream")).tag(PlaylistKind.xtream)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)

                    if kind == .url {
                        credentialField(L("url_placeholder"), text: $url, label: L("url_label"))
                            .keyboardType(.URL)
                    } else {
                        TextField(L("xtream_server_hint"), text: $server)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        credentialField(L("xtream_user_label"), text: $username, label: L("xtream_user_label"))
                        credentialField(L("xtream_password_label"), text: $password, label: L("xtream_password_label"))
                    }
                    Toggle(L("show_credentials"), isOn: $showCredentials)
                }

                if kind == .xtream {
                    Section {
                        Text(L("xtream_help", xtreamBaseUrl(server) ?? "http://…"))
                            .font(.footnote)
                            .foregroundStyle(Theme.onSurfaceVariant)
                    }
                }

                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.error)
                    }
                }

                Section {
                    Text(L("ios_list_privacy_help")).font(.footnote).foregroundStyle(Theme.onSurfaceVariant)
                }
            }
            .navigationTitle(existing == nil ? L("new_list") : L("edit_list"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L("cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("save_list")) { save() }.fontWeight(.semibold)
                }
            }
            .onAppear(perform: fill)
        }
    }

    /// Credentials are masked unless the user asks to see them.
    @ViewBuilder
    private func credentialField(_ prompt: String, text: Binding<String>, label: String) -> some View {
        Group {
            if showCredentials {
                TextField(prompt, text: text)
            } else {
                SecureField(prompt, text: text)
            }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .accessibilityLabel(label)
    }

    private func fill() {
        guard let existing else { return }
        name = existing.name
        kind = existing.kind
        url = existing.url ?? ""
        server = existing.server ?? ""
        username = existing.username ?? ""
        password = existing.password ?? ""
    }

    private func save() {
        let trimmedName = name.trimmed
        guard !trimmedName.isEmpty else { error = L("error_list_name"); return }
        var config = existing ?? PlaylistConfig(id: PlaylistConfig.newId(), name: trimmedName, kind: kind)
        config.name = trimmedName
        config.kind = kind
        switch kind {
        case .url:
            let value = url.trimmed
            let lower = value.lowercased()
            guard lower.hasPrefix("http://") || lower.hasPrefix("https://"),
                  URL(string: value)?.host?.isEmpty == false else {
                error = L("error_list_url")
                return
            }
            config.url = value
            config.server = nil
            config.username = nil
            config.password = nil
        case .xtream:
            guard !server.trimmed.isEmpty, !username.trimmed.isEmpty, !password.isEmpty else {
                error = L("error_xtream_incomplete")
                return
            }
            guard !looksLikeFullXtreamUrl(server) else {
                error = L("error_xtream_server_full_url")
                return
            }
            config.url = nil
            config.server = server.trimmed
            config.username = username.trimmed
            config.password = password
        }
        model.save(config)
        dismiss()
    }
}
