import Foundation
import Observation

enum BrowseTab: String, CaseIterable, Hashable {
    case live, movies, series, all

    var sourceType: SourceType? {
        switch self {
        case .live: return .live
        case .movies: return .movie
        case .series: return .series
        case .all: return nil
        }
    }

    var label: String {
        switch self {
        case .live: return L("tab_live")
        case .movies: return L("tab_movies")
        case .series: return L("tab_series")
        case .all: return L("tab_all")
        }
    }
}

enum LoadPhase: Equatable {
    case idle
    case openingCache(parsed: Int)
    case downloading(LoadProgress)

    var isBusy: Bool { self != .idle }
}

/// The sort and sheet filters of one catalogue tab.
struct CatalogControls: Equatable {
    var sort: CatalogSort = .PROVIDER
    var reversed = false
    var genreKey: String?
    var minRating7 = false

    var activeFilterCount: Int { (genreKey != nil ? 1 : 0) + (minRating7 ? 1 : 0) }
}

enum Route: Hashable {
    case player(Channel)
    case series(SeriesCard)
    case favorites
}

/// The app state: configured lists, the active list's channels and
/// catalogue, and every browse control. Equivalent of the Android
/// `PlaylistViewModel`. Heavy work (parse, filter, index) runs off the main
/// actor; results are published here.
@MainActor
@Observable
final class AppModel {
    @ObservationIgnored let settings = SettingsStore()
    @ObservationIgnored let repository = PlaylistRepository()
    /// Now/Next of the live channels on screen (Xtream accounts only).
    @ObservationIgnored let guide: EpgGuide

    // MARK: Lists and preferences

    var lists: [PlaylistConfig] = []
    var activeListId: String?
    var favorites: Set<String> = []
    var muted = false { didSet { settings.playerMuted = muted } }
    var vodLayout: VodLayout = .grid { didSet { settings.vodLayout = vodLayout } }
    var movieHintSeen = false { didSet { settings.movieDetailHintSeen = movieHintSeen } }
    var path: [Route] = []

    var activeList: PlaylistConfig? { lists.first { $0.id == activeListId } }

    // MARK: Loaded content

    var playlist: Playlist?
    var catalogIndex: CatalogIndex?
    var catalogWarning: CatalogWarning?
    var phase: LoadPhase = .idle
    /// Shown when there is no list to fall back on.
    var loadError: UiText?
    /// Shown above a working list after a failed refresh (the list stays).
    var refreshError: UiText?
    var notice: String?
    /// The live channel last opened from the active list, to resume it.
    var lastChannel: Channel?
    /// Where each list was left: the folder last opened per tab and the
    /// channel last opened. Coming back scrolls to them instead of the top.
    @ObservationIgnored var folderAnchor: [BrowseTab: String] = [:]
    @ObservationIgnored var channelAnchor: String?

    var catalog: VodCatalog? { catalogIndex?.catalog }

    // MARK: Browse controls

    var tab: BrowseTab = .live { didSet { if tab != oldValue { tabChanged() } } }
    var query = "" { didSet { if query != oldValue { scheduleFilter(debounce: true) } } }
    var searchAll = false { didSet { if searchAll != oldValue { scheduleFilter() } } }
    var group: String? { didSet { if group != oldValue { scheduleFilter() } } }
    /// The user opened the "All channels" folder: the flat list of the tab.
    var showAllChannels = false
    var category: String? { didSet { if category != oldValue { scheduleFilter() } } }
    var movieControls = CatalogControls() { didSet { if movieControls != oldValue { controlsChanged(.movie) } } }
    var seriesControls = CatalogControls() { didSet { if seriesControls != oldValue { controlsChanged(.series) } } }
    var language: LanguageOption? { didSet { if language != oldValue { languageChanged() } } }

    // MARK: Results

    var visibleChannels: [Channel] = []
    var visibleMovies: [VodItem] = []
    var visibleSeries: [SeriesCard] = []

    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var filterTask: Task<Void, Never>?
    @ObservationIgnored private var loadGeneration = 0

    init() {
        guide = EpgGuide(client: repository.xtreamClient)
        lists = settings.loadLists()
        favorites = settings.favoriteKeys
        muted = settings.playerMuted
        vodLayout = settings.vodLayout
        movieHintSeen = settings.movieDetailHintSeen
        activeListId = settings.activeListId.flatMap { id in lists.contains { $0.id == id } ? id : nil } ?? lists.first?.id
        openActiveList()
    }

    // MARK: Derived

    /// The catalogue grid is shown on Movies/Series when the list has one and
    /// the search is not widened to every tab.
    var showsCatalog: Bool {
        guard catalogIndex != nil, !(searchAll && !query.isEmpty) else { return false }
        return tab == .movies || tab == .series
    }

    var tabIndex: TabIndex? {
        switch tab {
        case .movies: return catalogIndex?.movies
        case .series: return catalogIndex?.series
        default: return nil
        }
    }

    var controls: CatalogControls {
        get { tab == .series ? seriesControls : movieControls }
        set { if tab == .series { seriesControls = newValue } else { movieControls = newValue } }
    }

    var categories: [VodCategory] {
        switch tab {
        case .movies: return catalog?.movieCategories ?? []
        case .series: return catalog?.seriesCategories ?? []
        default: return []
        }
    }

    /// Category display name, without the language prefix when the language
    /// filter is on (the filter already says it).
    func categoryName(_ id: String) -> String {
        let name = categories.first { $0.id == id }?.name ?? id
        if language != nil, let stripped = tabIndex?.language?.strippedNames[id] { return stripped }
        return name
    }

    var groups: [GroupCount] {
        guard let playlist else { return [] }
        if searchAll && !query.isEmpty { return [] }
        return playlist.groupsFor(tab.sourceType)
    }

    /// The active tab's groups in provider order (plus "no group" if needed).
    var folders: [GroupCount] {
        guard let playlist, !showsCatalog else { return [] }
        return playlist.foldersFor(tab.sourceType)
    }

    /// The channel tabs open on their groups, as folders, until the user picks
    /// one or types a search. A tab with a single group shows its channels.
    var showsFolders: Bool {
        query.isEmpty && group == nil && !showAllChannels && folders.count > 1
    }

    /// Inside a folder (or "All channels") with somewhere to go back to.
    var canReturnToFolders: Bool {
        query.isEmpty && (group != nil || showAllChannels) && folders.count > 1
    }

    func returnToFolders() {
        group = nil
        showAllChannels = false
    }

    func count(_ tab: BrowseTab) -> Int {
        guard let playlist else { return 0 }
        guard let type = tab.sourceType else { return playlist.channels.count }
        if let catalog {
            if type == .movie, !catalog.movies.isEmpty { return catalog.movies.count }
            if type == .series, !catalog.series.isEmpty { return catalog.series.count }
        }
        return playlist.count(type)
    }

    /// Xtream list opened from cache without a catalogue yet.
    var catalogMissing: Bool {
        activeList?.kind == .xtream && playlist != nil && catalogIndex == nil && catalogWarning == nil && !phase.isBusy
    }

    // MARK: Lists

    func activate(_ id: String) {
        guard id != activeListId else { return }
        activeListId = id
        settings.activeListId = id
        path = []
        openActiveList()
    }

    /// Adds or edits a list. A changed source drops its caches and saved
    /// controls; the active list reloads.
    func save(_ config: PlaylistConfig) {
        var config = config
        if let index = lists.firstIndex(where: { $0.id == config.id }) {
            let old = lists[index]
            let sourceChanged = old.kind != config.kind || old.effectiveUrl != config.effectiveUrl
            if sourceChanged {
                dropCaches(config.id)
                config.lastLoadedAt = nil
            }
            lists[index] = config
            settings.saveLists(lists)
            if config.id == activeListId, sourceChanged { openActiveList() }
        } else {
            lists.append(config)
            settings.saveLists(lists)
            activeListId = config.id
            settings.activeListId = config.id
            path = []
            openActiveList()
        }
    }

    func delete(_ id: String) {
        lists.removeAll { $0.id == id }
        settings.saveLists(lists)
        dropCaches(id)
        if activeListId == id {
            activeListId = lists.first?.id
            settings.activeListId = activeListId
            path = []
            openActiveList()
        }
    }

    private func dropCaches(_ id: String) {
        repository.cache.delete(id)
        repository.xtreamCache.delete(id)
        repository.forget(id)
        settings.clearCatalogControls(id)
    }

    // MARK: Loading

    /// Opens the active list: the disk cache first (no network), else a download.
    func openActiveList() {
        loadTask?.cancel()
        filterTask?.cancel()
        loadGeneration += 1
        let generation = loadGeneration
        playlist = nil
        lastChannel = nil
        folderAnchor = [:]
        channelAnchor = nil
        catalogIndex = nil
        catalogWarning = nil
        loadError = nil
        refreshError = nil
        notice = nil
        query = ""
        searchAll = false
        group = nil
        showAllChannels = false
        category = nil
        language = nil
        movieControls = CatalogControls()
        seriesControls = CatalogControls()
        visibleChannels = []
        visibleMovies = []
        visibleSeries = []
        phase = .idle
        guide.configure(activeList)
        guard let config = activeList else { return }

        loadTask = Task { [weak self] in
            guard let self else { return }
            self.phase = .openingCache(parsed: 0)
            do {
                let cached = try await self.repository.loadCached(config) { parsed in
                    Task { @MainActor [weak self] in
                        guard let self, self.loadGeneration == generation, case .openingCache = self.phase else { return }
                        self.phase = .openingCache(parsed: parsed)
                    }
                }
                guard self.loadGeneration == generation else { return }
                if let cached {
                    let catalog = config.kind == .xtream ? self.repository.xtreamCache.read(config.id) : nil
                    await self.install(cached, catalog: catalog, warning: nil, config: config, initial: true, generation: generation)
                    if config.kind == .xtream {
                        await self.repository.registerChannels(listId: config.id, channels: cached.channels)
                    }
                    self.phase = .idle
                    return
                }
            } catch is CancellationError {
                return
            } catch {
                // An unreadable cache is not fatal: download instead.
            }
            guard self.loadGeneration == generation else { return }
            await self.download(config, initial: true, generation: generation)
        }
    }

    /// Manual refresh: keeps the current list visible and only replaces it on success.
    func refresh() {
        guard let config = activeList, !phase.isBusy else { return }
        loadTask?.cancel()
        let generation = loadGeneration
        refreshError = nil
        guide.invalidateXmltv()
        loadTask = Task { [weak self] in
            await self?.download(config, initial: self?.playlist == nil, generation: generation)
        }
    }

    private func download(_ config: PlaylistConfig, initial: Bool, generation: Int) async {
        phase = .downloading(LoadProgress())
        loadError = nil
        do {
            let loaded = try await repository.loadWithCatalog(config) { progress in
                Task { @MainActor [weak self] in
                    guard let self, self.loadGeneration == generation, case .downloading = self.phase else { return }
                    self.phase = .downloading(progress)
                }
            }
            guard loadGeneration == generation else { return }
            // A failed catalogue refresh keeps the working catalogue.
            let catalog = loaded.catalog ?? catalogIndex?.catalog
            await install(loaded.playlist, catalog: catalog, warning: loaded.catalogWarning, config: config,
                          initial: initial, generation: generation)
            markLoaded(config.id)
        } catch is CancellationError {
            if loadGeneration == generation { phase = .idle }
            return
        } catch {
            guard loadGeneration == generation else { return }
            let message = (error as? PlaylistError)?.userMessage ?? PlaylistError.unknown.userMessage
            if playlist == nil { loadError = message } else { refreshError = message }
        }
        if loadGeneration == generation { phase = .idle }
    }

    private func install(_ playlist: Playlist, catalog: VodCatalog?, warning: CatalogWarning?,
                         config: PlaylistConfig, initial: Bool, generation: Int) async {
        let index: CatalogIndex? = await Task.detached(priority: .userInitiated) {
            catalog.map { CatalogIndex(catalog: $0) }
        }.value
        guard loadGeneration == generation else { return }
        self.playlist = playlist
        self.catalogIndex = index
        self.catalogWarning = warning
        if let index { applyStoredControls(index, listId: config.id) }
        resolveLastChannel(in: playlist, listId: config.id)
        guide.adoptXmltv(playlist.epgUrl, channels: playlist.channels)
        if initial {
            if playlist.count(.live) == 0, !playlist.channels.isEmpty {
                tab = .all
                notice = L("ios_start_on_all")
            } else {
                tab = .live
            }
        }
        scheduleFilter()
    }

    /// Remembers [channel] as the one to resume (live channels only: a movie
    /// or an episode is not "the channel I was watching").
    func noteWatched(_ channel: Channel) {
        guard channel.sourceType == .live, let listId = activeListId else { return }
        settings.setLastChannelId(listId, channel.id)
        lastChannel = channel
    }

    /// Looks the stored id up in the loaded list; a channel that is gone from
    /// the provider simply gives no shortcut.
    private func resolveLastChannel(in playlist: Playlist, listId: String) {
        guard let id = settings.lastChannelId(listId) else { lastChannel = nil; return }
        lastChannel = playlist.channels.first { $0.id == id && $0.sourceType == .live }
    }

    private func markLoaded(_ id: String) {
        guard let index = lists.firstIndex(where: { $0.id == id }) else { return }
        lists[index].lastLoadedAt = Int64(Date().timeIntervalSince1970 * 1000)
        settings.saveLists(lists)
    }

    // MARK: Controls persistence

    private func applyStoredControls(_ index: CatalogIndex, listId: String) {
        let storedMovie = settings.catalogSort(listId, .movie)
        let storedSeries = settings.catalogSort(listId, .series)
        let storedLanguage = settings.catalogLanguage(listId)
        let movieSort = CatalogSort.fromName(storedMovie).flatMap { index.movies.sorts.contains($0) ? $0 : nil }
        let seriesSort = CatalogSort.fromName(storedSeries).flatMap { index.series.sorts.contains($0) ? $0 : nil }
        let lang = storedLanguage.flatMap(LanguageOption.init(rawValue:)).flatMap { option in
            (index.movies.language?.options.contains(option) == true ||
             index.series.language?.options.contains(option) == true) ? option : nil
        }
        restoring = true
        movieControls.sort = movieSort ?? .PROVIDER
        movieControls.reversed = movieSort != nil && movieSort != .PROVIDER && CatalogSort.isReversedName(storedMovie)
        seriesControls.sort = seriesSort ?? .PROVIDER
        seriesControls.reversed = seriesSort != nil && seriesSort != .PROVIDER && CatalogSort.isReversedName(storedSeries)
        language = lang
        restoring = false
        if index.outdated {
            notice = L("catalog_outdated")
            return
        }
        func invalid(_ raw: String?, _ resolved: CatalogSort?) -> Bool {
            raw != nil && resolved == nil && raw != CatalogSort.PROVIDER.rawValue
        }
        if invalid(storedMovie, movieSort) || invalid(storedSeries, seriesSort) || (storedLanguage != nil && lang == nil) {
            notice = L("controls_reset")
            settings.setCatalogSort(listId, .movie, movieSort.map { CatalogSort.storedName($0, reversed: movieControls.reversed) })
            settings.setCatalogSort(listId, .series, seriesSort.map { CatalogSort.storedName($0, reversed: seriesControls.reversed) })
            settings.setCatalogLanguage(listId, lang?.rawValue)
        }
    }

    @ObservationIgnored private var restoring = false

    private func controlsChanged(_ type: SourceType) {
        if !restoring, let id = activeListId {
            let controls = type == .series ? seriesControls : movieControls
            settings.setCatalogSort(id, type, CatalogSort.storedName(controls.sort, reversed: controls.reversed))
        }
        scheduleFilter()
    }

    private func languageChanged() {
        if !restoring, let id = activeListId { settings.setCatalogLanguage(id, language?.rawValue) }
        scheduleFilter()
    }

    func selectSort(_ sort: CatalogSort) {
        var current = controls
        if current.sort == sort, sort != .PROVIDER {
            current.reversed.toggle()
        } else {
            current.sort = sort
            current.reversed = false
        }
        controls = current
    }

    func clearFilters() {
        var current = controls
        current.genreKey = nil
        current.minRating7 = false
        controls = current
        language = nil
    }

    private func tabChanged() {
        group = nil
        showAllChannels = false
        category = nil
        scheduleFilter()
    }

    // MARK: Favourites

    func isFavorite(_ key: String) -> Bool { favorites.contains(key) }

    func toggleFavorite(_ key: String) {
        if favorites.contains(key) { favorites.remove(key) } else { favorites.insert(key) }
        settings.favoriteKeys = favorites
    }

    // MARK: Filtering

    /// Recomputes the visible rows off the main actor. Typing is debounced
    /// ~150 ms; tens of thousands of in-memory items filter in a few ms.
    func scheduleFilter(debounce: Bool = false) {
        filterTask?.cancel()
        guard let playlist else { return }
        let tab = self.tab
        let query = SearchNormalizer.query(self.query)
        let wide = searchAll && !query.isEmpty
        let group = wide ? nil : self.group
        let showsCatalog = self.showsCatalog
        let index = catalogIndex
        let category = self.category
        let controls = self.controls
        let language = self.language
        filterTask = Task { [weak self] in
            if debounce { try? await Task.sleep(for: .milliseconds(150)) }
            if Task.isCancelled { return }
            if showsCatalog, let index {
                if tab == .series {
                    let result = await Task.detached(priority: .userInitiated) {
                        filterCatalog(index.catalog.series, index: index.series, sort: controls.sort, categoryId: category,
                                      query: query, language: language, genreKey: controls.genreKey,
                                      minRating7: controls.minRating7, reversed: controls.reversed)
                    }.value
                    if !Task.isCancelled { self?.visibleSeries = result }
                } else {
                    let result = await Task.detached(priority: .userInitiated) {
                        filterCatalog(index.catalog.movies, index: index.movies, sort: controls.sort, categoryId: category,
                                      query: query, language: language, genreKey: controls.genreKey,
                                      minRating7: controls.minRating7, reversed: controls.reversed)
                    }.value
                    if !Task.isCancelled { self?.visibleMovies = result }
                }
            } else {
                let type = wide ? nil : tab.sourceType
                let channels = playlist.channels
                let result = await Task.detached(priority: .userInitiated) {
                    AppModel.filterChannels(channels, type: type, group: group, query: query)
                }.value
                if !Task.isCancelled { self?.visibleChannels = result }
            }
        }
    }

    nonisolated static func filterChannels(_ channels: [Channel], type: SourceType?, group: String?, query: String) -> [Channel] {
        if type == nil, group == nil, query.isEmpty { return channels }
        return channels.filter { channel in
            if let type, channel.sourceType != type { return false }
            if let group, channel.group != (group == ungroupedGroup ? nil : group) { return false }
            if !query.isEmpty, !channel.searchKey.contains(query) { return false }
            return true
        }
    }
}
