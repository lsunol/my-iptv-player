import SwiftUI

/// The active list: tabs, search, group/category pickers, catalogue controls
/// and the channel list or poster grid.
struct PlaylistScreen: View {
    @Environment(AppModel.self) private var model
    @State private var showLists = false
    @State private var showGroups = false
    @State private var showCategories = false
    @State private var showFilters = false
    @State private var editingList: PlaylistConfig?
    @State private var movieDetail: VodItem?

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            header
            content
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle(model.activeList?.name ?? "Open IPTV")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarTitleMenu { titleMenu }
        .toolbar { toolbar }
        .searchable(
            text: $model.query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: model.showsCatalog ? L("search_hint_titles") : L("search_hint")
        )
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .sheet(isPresented: $showLists) { ListsView() }
        .sheet(isPresented: $showGroups) { GroupPickerSheet() }
        .sheet(isPresented: $showCategories) { CategoryPickerSheet() }
        .sheet(isPresented: $showFilters) { FiltersSheet() }
        .sheet(item: $editingList) { ListFormView(existing: $0) }
        .sheet(item: $movieDetail) { MovieDetailSheet(item: $0) }
        .refreshable { model.refresh() }
    }

    // MARK: Toolbar

    @ViewBuilder
    private var titleMenu: some View {
        ForEach(model.lists) { list in
            Button {
                model.activate(list.id)
            } label: {
                if list.id == model.activeListId {
                    Label(list.name, systemImage: "checkmark")
                } else {
                    Text(list.name)
                }
            }
        }
        Divider()
        Button(L("lists_title"), systemImage: "list.bullet") { showLists = true }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button {
                showLists = true
            } label: {
                Image(systemName: "list.bullet.rectangle")
            }
            .accessibilityLabel(L("switch_list"))
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            NavigationLink(value: Route.favorites) {
                Image(systemName: "star")
            }
            .accessibilityLabel(L("favorites"))
            Menu {
                Button(L("refresh"), systemImage: "arrow.clockwise") { model.refresh() }
                    .disabled(model.phase.isBusy)
                if model.catalogIndex != nil {
                    Picker(selection: Binding(get: { model.vodLayout }, set: { model.vodLayout = $0 })) {
                        Label(L("layout_grid"), systemImage: "square.grid.3x3").tag(VodLayout.grid)
                        Label(L("layout_list"), systemImage: "list.bullet").tag(VodLayout.list)
                    } label: { EmptyView() }
                }
                if let list = model.activeList {
                    Button(L("edit_list"), systemImage: "pencil") { editingList = list }
                }
                Button(L("lists_title"), systemImage: "list.bullet") { showLists = true }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityLabel(L("more_options"))
        }
    }

    // MARK: Header

    private var header: some View {
        @Bindable var model = model
        return VStack(spacing: 8) {
            Picker("", selection: $model.tab) {
                ForEach(BrowseTab.allCases, id: \.self) { tab in
                    Text(tab.label).tag(tab)
                }
            }
            .pickerStyle(.segmented)

            statusLine
            if model.playlist != nil { ControlsRow(showGroups: $showGroups, showCategories: $showCategories, showFilters: $showFilters) }
            resumeRow
            banners
        }
        .padding(.horizontal)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    /// "Continue watching": the last live channel, on the channel tabs while
    /// browsing (not while searching, and not on the poster catalogues).
    @ViewBuilder
    private var resumeRow: some View {
        if let channel = model.lastChannel, model.query.isEmpty, !model.showsCatalog,
           model.tab == .live || model.tab == .all {
            NavigationLink(value: Route.player(channel)) {
                HStack(spacing: 10) {
                    Image(systemName: "play.circle.fill").font(.title3).foregroundStyle(Theme.primary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(L("ios_resume_title")).font(.caption).foregroundStyle(Theme.onSurfaceVariant)
                        Text(displayName(channel.name))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.onSurface)
                            .lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.outline)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Theme.surfaceHighest.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(L("ios_resume_title")): \(displayName(channel.name))")
        }
    }

    private var statusLine: some View {
        HStack(spacing: 6) {
            if model.phase.isBusy, model.playlist != nil {
                ProgressView().controlSize(.mini)
                Text(Formatters.loading(model.phase)).lineLimit(1)
            } else {
                Text(countText)
                if let date = model.activeList?.lastLoadedDate {
                    Text("·")
                    Text(L("header_updated", Formatters.updated(date))).lineLimit(1)
                }
            }
            Spacer()
        }
        .font(.caption)
        .foregroundStyle(Theme.onSurfaceVariant)
    }

    private var countText: String {
        if model.showsCatalog {
            let shown = model.tab == .series ? model.visibleSeries.count : model.visibleMovies.count
            let total = model.tabIndex?.size ?? shown
            return shown == total ? L("items_count", Formatters.number(total))
                : L("items_count_of", Formatters.number(shown), Formatters.number(total))
        }
        let total = model.count(model.tab)
        let shown = model.visibleChannels.count
        if model.playlist == nil { return "" }
        let wide = model.searchAll && !model.query.isEmpty
        return shown == total && !wide ? L("channels_count", Formatters.number(total))
            : L("channels_count_of", Formatters.number(shown), Formatters.number(wide ? model.playlist?.channels.count ?? 0 : total))
    }

    @ViewBuilder
    private var banners: some View {
        if let error = model.refreshError {
            NoticeBanner(text: error.resolved, systemImage: "wifi.exclamationmark", tint: Theme.error,
                         onClose: { model.refreshError = nil })
        }
        if let notice = model.notice {
            NoticeBanner(text: notice, onClose: { model.notice = nil })
        }
        if model.showsCatalog || model.tab == .movies || model.tab == .series {
            if let warning = model.catalogWarning {
                NoticeBanner(text: warning.message, systemImage: "exclamationmark.triangle", tint: Theme.tertiary,
                             onClose: { model.catalogWarning = nil })
            } else if model.catalogMissing {
                NoticeBanner(text: L("catalog_missing"), systemImage: "photo.on.rectangle.angled",
                             actionTitle: L("refresh"), action: { model.refresh() })
            }
        }
        if model.searchAll, !model.query.isEmpty, model.tab == .movies || model.tab == .series, model.catalogIndex != nil {
            NoticeBanner(text: L("catalog_search_all"))
        }
        if model.showsCatalog, model.tab == .movies, !model.movieHintSeen {
            NoticeBanner(text: L("movie_detail_hint"), systemImage: "hand.tap",
                         actionTitle: L("got_it"), action: { model.movieHintSeen = true })
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if model.playlist == nil {
            if let error = model.loadError {
                LoadErrorView(message: error.resolved, onRetry: { model.refresh() },
                              onEdit: { editingList = model.activeList })
            } else {
                LoadingView(phase: model.phase)
            }
        } else if model.showsCatalog {
            CatalogContent(onDetail: { item in
                model.movieHintSeen = true
                movieDetail = item
            })
        } else if model.showsFolders {
            GroupFolderList()
        } else {
            ChannelList()
        }
    }
}

// MARK: - Controls row

/// Group chip (channel lists), category chip + sort + filters (catalogue), and
/// the "search everywhere" toggle while a query is typed.
private struct ControlsRow: View {
    @Environment(AppModel.self) private var model
    @Binding var showGroups: Bool
    @Binding var showCategories: Bool
    @Binding var showFilters: Bool

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if model.canReturnToFolders {
                    Button { model.returnToFolders() } label: {
                        ChipLabel(text: L("ios_groups_back"), systemImage: "chevron.left")
                    }
                    .accessibilityLabel(L("ios_groups_back_cd"))
                }
                if !model.query.isEmpty {
                    Button {
                        model.searchAll.toggle()
                    } label: {
                        ChipLabel(text: L("search_all"), systemImage: "magnifyingglass", selected: model.searchAll)
                    }
                }
                if model.showsCatalog {
                    catalogChips
                } else if !model.groups.isEmpty {
                    if let group = model.group {
                        Button { model.group = nil } label: {
                            ChipLabel(text: L("group_chip", groupLabel(group)), selected: true, trailingClose: true)
                        }
                        .accessibilityLabel(L("group_clear_cd", groupLabel(group)))
                    }
                    Button { showGroups = true } label: {
                        ChipLabel(text: model.group == nil ? L("groups_all") : L("groups_sheet_title", Formatters.number(model.groups.count)),
                                  systemImage: "line.3.horizontal.decrease")
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private var catalogChips: some View {
        if let category = model.category {
            Button { model.category = nil } label: {
                ChipLabel(text: model.categoryName(category), selected: true, trailingClose: true)
            }
            .accessibilityLabel(L("category_clear_cd", model.categoryName(category)))
        }
        if !model.categories.isEmpty {
            Button { showCategories = true } label: {
                ChipLabel(text: model.category == nil ? L("categories_all") : L("category_chip"), systemImage: "square.stack")
            }
        }
        if let index = model.tabIndex, index.sorts.count > 1 {
            Menu {
                ForEach(index.sorts, id: \.self) { sort in
                    Button {
                        model.selectSort(sort)
                    } label: {
                        if model.controls.sort == sort {
                            Label(sort.label + (sort.direction(reversed: model.controls.reversed).map { " · \($0)" } ?? ""),
                                  systemImage: model.controls.reversed ? "arrow.up" : "arrow.down")
                        } else {
                            Text(sort.label)
                        }
                    }
                }
                if index.sortsHidden {
                    Text(L("sort_unavailable_hint"))
                }
            } label: {
                ChipLabel(text: model.controls.sort.label, systemImage: "arrow.up.arrow.down",
                          selected: model.controls.sort != .PROVIDER)
            }
            .accessibilityLabel(L("sort_cd", model.controls.sort.label))
        }
        if let index = model.tabIndex, index.hasFilters {
            let active = model.controls.activeFilterCount + (model.language != nil ? 1 : 0)
            Button { showFilters = true } label: {
                ChipLabel(text: active > 0 ? "\(L("filters")) · \(active)" : L("filters"),
                          systemImage: "slider.horizontal.3", selected: active > 0)
            }
        }
        if let language = model.language {
            Button { model.language = nil } label: { ChipLabel(text: language.label, selected: true, trailingClose: true) }
                .accessibilityLabel(L("filter_remove_cd", language.label))
        }
        if let key = model.controls.genreKey,
           let option = model.tabIndex?.genres?.options.first(where: { $0.key == key }) {
            Button { model.controls.genreKey = nil } label: {
                ChipLabel(text: option.label.text, selected: true, trailingClose: true)
            }
            .accessibilityLabel(L("filter_remove_cd", option.label.text))
        }
        if model.controls.minRating7 {
            Button { model.controls.minRating7 = false } label: {
                ChipLabel(text: L("filter_rating_chip"), selected: true, trailingClose: true)
            }
            .accessibilityLabel(L("filter_remove_cd", L("filter_rating_chip")))
        }
    }
}

// MARK: - Group folders

/// The first level of a channel tab: "All channels" and then every group in
/// the provider's order. Tapping a folder filters the list to that group.
private struct GroupFolderList: View {
    @Environment(AppModel.self) private var model
    /// Row id of "All channels" (a control character cannot be a group name).
    private static let allChannelsId = "\u{1}all"

    var body: some View {
        ScrollViewReader { proxy in
            List {
                Button {
                    model.folderAnchor[model.tab] = Self.allChannelsId
                    model.showAllChannels = true
                } label: {
                    FolderRow(title: L("ios_folders_all_channels"), count: model.count(model.tab),
                              systemImage: "square.stack.fill")
                }
                .id(Self.allChannelsId)
                ForEach(model.folders, id: \.name) { folder in
                    Button {
                        model.folderAnchor[model.tab] = folder.name
                        model.group = folder.name
                    } label: {
                        FolderRow(title: groupLabel(folder.name), count: folder.count,
                                  systemImage: folder.name == ungroupedGroup ? "questionmark.folder" : "folder")
                    }
                }
                .listRowBackground(Theme.background)
                .listRowSeparatorTint(Theme.outline.opacity(0.5))
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.immediately)
            .onAppear {
                // Back from a folder: the list is built again, so it is put
                // back where that folder was instead of at the top.
                guard let anchor = model.folderAnchor[model.tab] else { return }
                DispatchQueue.main.async { proxy.scrollTo(anchor, anchor: .center) }
            }
        }
    }
}

private struct FolderRow: View {
    let title: String
    let count: Int
    let systemImage: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(Theme.primary)
                .frame(width: 32)
            Text(title)
                .font(.body.weight(.medium))
                .foregroundStyle(Theme.onSurface)
                .lineLimit(2)
            Spacer()
            Text(Formatters.number(count))
                .font(.callout)
                .monospacedDigit()
                .foregroundStyle(Theme.onSurfaceVariant)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.outline)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

// MARK: - Channel list

private struct ChannelList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.visibleChannels.isEmpty {
            emptyState
        } else {
            ScrollViewReader { proxy in
                List(model.visibleChannels) { channel in
                    ChannelRow(channel: channel)
                        .listRowBackground(Theme.background)
                        .listRowSeparatorTint(Theme.outline.opacity(0.5))
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .scrollDismissesKeyboard(.immediately)
                .onAppear {
                    // Back from the player (or into this folder again): the
                    // channel last opened is put back in view.
                    guard let anchor = model.channelAnchor,
                          model.visibleChannels.contains(where: { $0.id == anchor }) else { return }
                    DispatchQueue.main.async { proxy.scrollTo(anchor, anchor: .center) }
                }
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.playlist?.channels.isEmpty == true {
            EmptyStateView(text: L("empty_playlist"))
        } else if !model.query.isEmpty {
            EmptyStateView(text: L("empty_search"), actionTitle: L("clear_search")) { model.query = "" }
        } else if model.group != nil {
            EmptyStateView(text: L("empty_tab"), actionTitle: L("empty_group_action")) { model.group = nil }
        } else {
            EmptyStateView(text: L("empty_tab"))
        }
    }
}

struct ChannelRow: View {
    @Environment(AppModel.self) private var model
    let channel: Channel

    var body: some View {
        let favorite = model.isFavorite(channel.favoriteKey)
        HStack(spacing: 12) {
            NavigationLink(value: Route.player(channel)) {
                HStack(spacing: 12) {
                    ChannelLogo(name: channel.name, url: channel.logoUrl)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(displayName(channel.name))
                            .font(.body.weight(.medium))
                            .foregroundStyle(Theme.onSurface)
                            .lineLimit(2)
                        HStack(spacing: 6) {
                            if let tag = channel.qualityTag { Badge(text: tag, color: Theme.primary) }
                            if let group = channel.group {
                                Text(group).font(.caption).foregroundStyle(Theme.onSurfaceVariant).lineLimit(1)
                            }
                        }
                        if let nowNext = model.guide.nowNext(for: channel) {
                            MarqueeText(text: nowNext.line, color: Theme.primary,
                                        accessibilityText: nowNext.accessibilityText)
                                .id(nowNext.line)
                        }
                    }
                }
            }
            Button {
                model.toggleFavorite(channel.favoriteKey)
            } label: {
                Image(systemName: favorite ? "star.fill" : "star")
                    .foregroundStyle(favorite ? Color.yellow : Theme.onSurfaceVariant)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(favorite ? L("remove_favorite") : L("add_favorite"))
        }
        // Re-checked every 30 s (the guide's clock): a no-op while the
        // programme on air is known, a fetch once it has run out.
        .task(id: "\(channel.id)@\(model.guide.clock.timeIntervalSince1970)") {
            await model.guide.load(for: channel)
        }
    }
}

// MARK: - States

struct EmptyStateView: View {
    let text: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "tray").font(.largeTitle).foregroundStyle(Theme.outline)
            Text(text).multilineTextAlignment(.center).foregroundStyle(Theme.onSurfaceVariant)
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(.bordered)
            }
            Spacer()
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct LoadingView: View {
    let phase: LoadPhase

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            if let fraction = Formatters.fraction(phase) {
                ProgressView(value: fraction).frame(maxWidth: 280)
            } else {
                ProgressView().controlSize(.large)
            }
            Text(Formatters.loading(phase).isEmpty ? L("loading_cache") : Formatters.loading(phase))
                .font(.callout)
                .monospacedDigit()
                .foregroundStyle(Theme.onSurface)
            Text(L("list_loading_subtitle"))
                .font(.footnote)
                .multilineTextAlignment(.center)
                .foregroundStyle(Theme.onSurfaceVariant)
                .frame(maxWidth: 360)
            Spacer()
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct LoadErrorView: View {
    let message: String
    let onRetry: () -> Void
    let onEdit: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 44)).foregroundStyle(Theme.error)
            Text(message)
                .multilineTextAlignment(.center)
                .foregroundStyle(Theme.onSurface)
                .frame(maxWidth: 420)
            HStack(spacing: 12) {
                Button(L("retry"), action: onRetry).buttonStyle(.borderedProminent).foregroundStyle(Theme.onPrimary)
                Button(L("edit_list"), action: onEdit).buttonStyle(.bordered)
            }
            Spacer()
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Group picker

struct GroupPickerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var filter = ""

    var body: some View {
        let key = SearchNormalizer.query(filter)
        let groups = key.isEmpty ? model.groups : model.groups.filter { SearchNormalizer.key($0.name).contains(key) }
        NavigationStack {
            List {
                Button {
                    model.group = nil
                    dismiss()
                } label: {
                    PickerRow(title: L("groups_all"), count: nil, selected: model.group == nil)
                }
                ForEach(groups, id: \.name) { group in
                    Button {
                        model.group = group.name
                        dismiss()
                    } label: {
                        PickerRow(title: group.name, count: group.count, selected: model.group == group.name)
                    }
                }
                if groups.isEmpty, !filter.isEmpty {
                    Text(L("groups_none_match", filter)).foregroundStyle(Theme.onSurfaceVariant)
                }
            }
            .searchable(text: $filter, placement: .navigationBarDrawer(displayMode: .always), prompt: L("groups_filter_hint"))
            .navigationTitle(L("groups_sheet_title", Formatters.number(model.groups.count)))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("cancel")) { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct PickerRow: View {
    let title: String
    let count: Int?
    let selected: Bool

    var body: some View {
        HStack {
            Text(title).foregroundStyle(Theme.onSurface)
            Spacer()
            if let count { Text(Formatters.number(count)).font(.caption).foregroundStyle(Theme.onSurfaceVariant) }
            if selected { Image(systemName: "checkmark").foregroundStyle(Theme.primary) }
        }
        .contentShape(Rectangle())
    }
}
