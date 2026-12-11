import SwiftUI

/// Movies/Series from the Xtream catalogue: a poster grid (3 columns on an
/// iPhone, more on an iPad) or a list, per the persisted layout.
struct CatalogContent: View {
    @Environment(AppModel.self) private var model
    let onDetail: (VodItem) -> Void

    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 170), spacing: 10, alignment: .top)]

    var body: some View {
        let isSeries = model.tab == .series
        let empty = isSeries ? model.visibleSeries.isEmpty : model.visibleMovies.isEmpty
        if empty {
            emptyState
        } else if model.vodLayout == .grid {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 14) {
                    if isSeries {
                        ForEach(model.visibleSeries) { card in
                            NavigationLink(value: Route.series(card)) {
                                PosterCell(name: card.name, posterUrl: card.posterUrl, rating: card.rating,
                                           favorite: model.isFavorite(card.favoriteKey))
                            }
                            .buttonStyle(.plain)
                            .contextMenu { seriesMenu(card) }
                        }
                    } else {
                        ForEach(model.visibleMovies) { item in
                            NavigationLink(value: Route.player(item.toChannel())) {
                                PosterCell(name: item.name, posterUrl: item.posterUrl, rating: item.rating,
                                           favorite: model.isFavorite(item.favoriteKey), quality: item.qualityTag)
                            }
                            .buttonStyle(.plain)
                            .contextMenu { movieMenu(item) }
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.immediately)
        } else {
            List {
                if isSeries {
                    ForEach(model.visibleSeries) { card in
                        NavigationLink(value: Route.series(card)) {
                            VodRow(name: card.name, posterUrl: card.posterUrl, rating: card.rating,
                                   subtitle: releaseYear(card.releaseKey) > 0 ? String(releaseYear(card.releaseKey)) : nil,
                                   favorite: model.isFavorite(card.favoriteKey), quality: card.qualityTag)
                        }
                        .contextMenu { seriesMenu(card) }
                        .listRowBackground(Theme.background)
                    }
                } else {
                    ForEach(model.visibleMovies) { item in
                        NavigationLink(value: Route.player(item.toChannel())) {
                            VodRow(name: item.name, posterUrl: item.posterUrl, rating: item.rating,
                                   subtitle: movieSubtitle(item),
                                   favorite: model.isFavorite(item.favoriteKey), quality: item.qualityTag)
                        }
                        .contextMenu { movieMenu(item) }
                        .listRowBackground(Theme.background)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.immediately)
        }
    }

    private func movieSubtitle(_ item: VodItem) -> String? {
        if model.controls.sort == .RECENT, item.added > 0 { return L("added_on", Formatters.shortDay(epochSeconds: item.added)) }
        let year = releaseYear(item.releaseKey)
        return year > 0 ? String(year) : nil
    }

    @ViewBuilder
    private func movieMenu(_ item: VodItem) -> some View {
        Button(L("play"), systemImage: "play.fill") { model.path.append(.player(item.toChannel())) }
        Button(L("movie_details"), systemImage: "info.circle") { onDetail(item) }
        favoriteButton(item.favoriteKey)
    }

    @ViewBuilder
    private func seriesMenu(_ card: SeriesCard) -> some View {
        Button(L("tab_series"), systemImage: "list.number") { model.path.append(.series(card)) }
        favoriteButton(card.favoriteKey)
    }

    private func favoriteButton(_ key: String) -> some View {
        let favorite = model.isFavorite(key)
        return Button(favorite ? L("remove_favorite") : L("add_favorite"), systemImage: favorite ? "star.slash" : "star") {
            model.toggleFavorite(key)
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        let filters = model.controls.activeFilterCount + (model.language != nil ? 1 : 0)
        if !model.query.isEmpty && filters > 0 {
            EmptyStateView(text: L("empty_search_filters"), actionTitle: L("filters_clear")) { model.clearFilters() }
        } else if !model.query.isEmpty {
            EmptyStateView(text: L("empty_search_titles"), actionTitle: L("clear_search")) { model.query = "" }
        } else if filters > 0 {
            EmptyStateView(text: L("empty_filters"), actionTitle: L("filters_clear")) { model.clearFilters() }
        } else if model.category != nil {
            EmptyStateView(text: L("empty_category"), actionTitle: L("empty_category_action")) { model.category = nil }
        } else {
            EmptyStateView(text: L("empty_tab_titles"))
        }
    }
}

/// One poster. The only per-cell state is the image itself (no list data).
struct PosterCell: View {
    let name: String
    let posterUrl: String?
    let rating: Double
    let favorite: Bool
    var quality: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Color.clear
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay {
                    RemoteImage(url: posterUrl, points: 240, contentMode: .fill) {
                        ZStack {
                            Theme.surfaceHigh
                            Text(displayName(name))
                                .font(.caption.weight(.semibold))
                                .multilineTextAlignment(.center)
                                .foregroundStyle(Theme.onSurfaceVariant)
                                .padding(8)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .topTrailing) {
                    if favorite {
                        Image(systemName: "star.fill")
                            .font(.caption)
                            .foregroundStyle(.yellow)
                            .padding(5)
                            .background(.black.opacity(0.55), in: Circle())
                            .padding(4)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if rating > 0 {
                        Text("★ \(Formatters.rating(rating))")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
                            .padding(4)
                            .accessibilityLabel(L("rating_cd", Formatters.rating(rating)))
                    }
                }
            Text(displayName(name))
                .font(.caption)
                .foregroundStyle(Theme.onSurface)
                .lineLimit(2, reservesSpace: true)
        }
        .contentShape(Rectangle())
    }
}

struct VodRow: View {
    let name: String
    let posterUrl: String?
    let rating: Double
    let subtitle: String?
    let favorite: Bool
    var quality: String?

    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(url: posterUrl, points: 72, contentMode: .fill) {
                InitialAvatar(name: name, size: 48)
            }
            .frame(width: 48, height: 72)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 4) {
                Text(displayName(name)).font(.body.weight(.medium)).foregroundStyle(Theme.onSurface).lineLimit(2)
                HStack(spacing: 6) {
                    if let quality { Badge(text: quality, color: Theme.primary) }
                    if rating > 0 { Text("★ \(Formatters.rating(rating))").font(.caption).foregroundStyle(.yellow) }
                    if let subtitle { Text(subtitle).font(.caption).foregroundStyle(Theme.onSurfaceVariant) }
                }
            }
            Spacer()
            if favorite { Image(systemName: "star.fill").foregroundStyle(.yellow).font(.caption) }
        }
    }
}

// MARK: - Category picker

struct CategoryPickerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var filter = ""

    var body: some View {
        let key = SearchNormalizer.query(filter)
        let titles = titlesPerCategory
        let categories = model.categories.filter { category in
            (titles[category.id] ?? 0) > 0 && (key.isEmpty || SearchNormalizer.key(model.categoryName(category.id)).contains(key))
        }
        NavigationStack {
            List {
                Button {
                    model.category = nil
                    dismiss()
                } label: {
                    PickerRow(title: L("categories_all"), count: nil, selected: model.category == nil)
                }
                ForEach(categories) { category in
                    Button {
                        model.category = category.id
                        dismiss()
                    } label: {
                        PickerRow(title: model.categoryName(category.id), count: titles[category.id],
                                  selected: model.category == category.id)
                    }
                }
                if categories.isEmpty, !filter.isEmpty {
                    Text(L("categories_none_match", filter)).foregroundStyle(Theme.onSurfaceVariant)
                }
            }
            .searchable(text: $filter, placement: .navigationBarDrawer(displayMode: .always), prompt: L("categories_filter_hint"))
            .navigationTitle(L("categories_sheet_title", Formatters.number(categories.count)))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("cancel")) { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// Titles per category under the language filter only, so the counts
    /// match what choosing a category will show.
    private var titlesPerCategory: [String: Int] {
        var counts: [String: Int] = [:]
        let byCategory = model.tabIndex?.language?.byCategory
        let language = model.language
        func include(_ categoryId: String) -> Bool {
            guard let language, let byCategory else { return true }
            return (byCategory[categoryId] ?? .other) == language
        }
        if model.tab == .series {
            for card in model.catalog?.series ?? [] where include(card.categoryId) { counts[card.categoryId, default: 0] += 1 }
        } else {
            for item in model.catalog?.movies ?? [] where include(item.categoryId) { counts[item.categoryId, default: 0] += 1 }
        }
        return counts
    }
}

// MARK: - Filters

struct FiltersSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var model = model
        let index = model.tabIndex
        NavigationStack {
            Form {
                if let facet = index?.language {
                    Section(L("filter_language")) {
                        Picker(L("filter_language"), selection: $model.language) {
                            Text(L("filter_all")).tag(LanguageOption?.none)
                            ForEach(facet.options, id: \.self) { option in
                                Text(option.label).tag(LanguageOption?.some(option))
                            }
                        }
                        .pickerStyle(.menu)
                    }
                }
                if let genres = index?.genres {
                    Section {
                        Picker(L("filter_genre"), selection: $model.controls.genreKey) {
                            Text(L("filter_all")).tag(String?.none)
                            ForEach(genres.options.sorted { $0.label.text.localizedCompare($1.label.text) == .orderedAscending }, id: \.key) { option in
                                Text("\(option.label.text) (\(Formatters.number(option.titles)))").tag(String?.some(option.key))
                            }
                        }
                        .pickerStyle(.menu)
                    } header: {
                        Text(L("filter_genre"))
                    } footer: {
                        if genres.capped { Text(L("filter_genre_capped", maxGenreOptions)) }
                    }
                }
                if index?.ratingFilter == true {
                    Section {
                        Toggle(L("filter_rating_min"), isOn: $model.controls.minRating7)
                    } header: {
                        Text(L("filter_rating"))
                    } footer: {
                        Text(L("filter_rating_help"))
                    }
                }
                if index?.filtersHidden == true {
                    Section { Text(L("filters_unavailable_hint")).font(.footnote).foregroundStyle(Theme.onSurfaceVariant) }
                }
                Section {
                    Button(L("filters_clear"), role: .destructive) { model.clearFilters() }
                }
            }
            .navigationTitle(model.tab == .series ? L("filters_title_series") : L("filters_title_movies"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    let count = model.tab == .series ? model.visibleSeries.count : model.visibleMovies.count
                    Button(L("filters_show_results", count)) { dismiss() }.fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Movie detail

/// Long-press detail from `get_vod_info`: display only, never used for playback.
struct MovieDetailSheet: View {
    let item: VodItem

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var info: MovieInfo?
    @State private var failed: UiText?
    @State private var loading = true

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 16) {
                        RemoteImage(url: info?.posterUrl ?? item.posterUrl, points: 180, contentMode: .fill) {
                            InitialAvatar(name: item.name, size: 120)
                        }
                        .frame(width: 120, height: 180)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 8) {
                            Text(displayName(item.name)).font(.title3.weight(.semibold))
                            metaLine
                            if let info, !info.genres.isEmpty {
                                Text(info.genres.map(\.text).joined(separator: " · "))
                                    .font(.caption).foregroundStyle(Theme.onSurfaceVariant)
                            }
                            Button {
                                dismiss()
                                model.path.append(.player(item.toChannel()))
                            } label: {
                                Label(L("play"), systemImage: "play.fill").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .foregroundStyle(Theme.onPrimary)
                        }
                    }
                    if loading {
                        HStack { ProgressView(); Text(L("movie_detail_loading")).foregroundStyle(Theme.onSurfaceVariant) }
                    } else if let failed {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L("movie_detail_error")).font(.headline)
                            Text(failed.resolved).font(.footnote).foregroundStyle(Theme.onSurfaceVariant)
                            Text(L("movie_detail_error_play")).font(.footnote).foregroundStyle(Theme.onSurfaceVariant)
                            Button(L("retry")) { Task { await load() } }.buttonStyle(.bordered)
                        }
                    } else if let info {
                        if info.isEmpty {
                            Text(L("movie_detail_empty")).foregroundStyle(Theme.onSurfaceVariant)
                        }
                        if let plot = info.plot { Text(plot).font(.body) }
                        if let director = info.director {
                            Text(L("movie_director", director)).font(.callout).foregroundStyle(Theme.onSurfaceVariant)
                        }
                        if !info.cast.isEmpty {
                            Text(L("movie_cast", info.cast.joined(separator: ", "))).font(.callout).foregroundStyle(Theme.onSurfaceVariant)
                        }
                    }
                }
                .padding()
            }
            .navigationTitle(L("movie_details"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L("ios_done")) { dismiss() } }
                ToolbarItem(placement: .topBarLeading) {
                    let favorite = model.isFavorite(item.favoriteKey)
                    Button { model.toggleFavorite(item.favoriteKey) } label: {
                        Image(systemName: favorite ? "star.fill" : "star").foregroundStyle(favorite ? .yellow : Theme.primary)
                    }
                    .accessibilityLabel(favorite ? L("remove_favorite") : L("add_favorite"))
                }
            }
            .task { await load() }
        }
        .presentationDetents([.medium, .large])
    }

    private var metaLine: some View {
        let year = info?.year ?? releaseYear(item.releaseKey)
        let rating = (info?.rating10 ?? 0) > 0 ? info!.rating10 : item.rating
        var parts: [String] = []
        if year > 0 { parts.append(String(year)) }
        if let seconds = info?.durationSec, seconds > 0 { parts.append(Formatters.duration(seconds)) }
        if rating > 0 { parts.append("★ \(Formatters.rating(rating))/10") }
        return HStack(spacing: 6) {
            if let tag = item.qualityTag { Badge(text: tag, color: Theme.primary) }
            Text(parts.joined(separator: " · ")).font(.callout).foregroundStyle(Theme.onSurfaceVariant)
        }
    }

    private func load() async {
        guard let config = model.activeList else { return }
        loading = true
        failed = nil
        do {
            info = try await model.repository.movieInfo(config, vodId: item.streamId)
        } catch is CancellationError {
            return
        } catch {
            failed = (error as? PlaylistError)?.userMessage ?? UiText("movie_detail_error_generic")
        }
        loading = false
    }
}
