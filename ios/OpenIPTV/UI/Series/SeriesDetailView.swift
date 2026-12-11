import SwiftUI

/// Series -> seasons -> episodes. `get_series_info` is fetched lazily on first
/// open and memoised for the session.
struct SeriesDetailView: View {
    let card: SeriesCard

    @Environment(AppModel.self) private var model
    @State private var info: SeriesInfo?
    @State private var error: UiText?
    @State private var season: Int?

    var body: some View {
        List {
            Section {
                header.listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            }
            if let info {
                if info.seasons.isEmpty || info.episodeCount == 0 {
                    Text(L("series_no_episodes")).foregroundStyle(Theme.onSurfaceVariant)
                } else {
                    if info.seasons.count > 1 {
                        Section {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(info.seasons, id: \.number) { s in
                                        Button {
                                            season = s.number
                                        } label: {
                                            ChipLabel(text: L("season_number", s.number), selected: s.number == selectedSeason?.number)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                        }
                    }
                    if let selectedSeason {
                        Section(L("season_number", selectedSeason.number)) {
                            ForEach(selectedSeason.episodes) { episode in
                                NavigationLink(value: Route.player(episode.toChannel(seriesName: info.name))) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(episode.title).foregroundStyle(Theme.onSurface).lineLimit(2)
                                        Text(L("episode_number", episode.season, episode.episodeNum))
                                            .font(.caption).foregroundStyle(Theme.onSurfaceVariant)
                                    }
                                }
                            }
                        }
                    }
                }
            } else if let error {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L("series_load_error")).foregroundStyle(Theme.onSurface)
                    Text(error.resolved).font(.footnote).foregroundStyle(Theme.onSurfaceVariant)
                    Button(L("retry")) { Task { await load() } }.buttonStyle(.bordered)
                }
            } else {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(L("series_loading")).foregroundStyle(Theme.onSurfaceVariant)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle(displayName(info?.name ?? card.name))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                let favorite = model.isFavorite(card.favoriteKey)
                Button { model.toggleFavorite(card.favoriteKey) } label: {
                    Image(systemName: favorite ? "star.fill" : "star").foregroundStyle(favorite ? .yellow : Theme.primary)
                }
                .accessibilityLabel(favorite ? L("remove_favorite") : L("add_favorite"))
            }
        }
        .task { if info == nil { await load() } }
    }

    private var selectedSeason: Season? {
        guard let info else { return nil }
        return info.seasons.first { $0.number == season } ?? info.seasons.first { !$0.episodes.isEmpty }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            RemoteImage(url: info?.posterUrl ?? card.posterUrl, points: 180, contentMode: .fill) {
                InitialAvatar(name: card.name, size: 120)
            }
            .frame(width: 120, height: 180)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 6) {
                Text(displayName(info?.name ?? card.name)).font(.title3.weight(.semibold))
                    .foregroundStyle(Theme.onSurface)
                Text(metaLine).font(.callout).foregroundStyle(Theme.onSurfaceVariant)
                if let info, info.episodeCount > 0 {
                    Text(L("series_episodes_count", Formatters.number(info.episodeCount)))
                        .font(.caption).foregroundStyle(Theme.onSurfaceVariant)
                }
                if let plot = info?.plot ?? card.plot {
                    Text(plot).font(.footnote).foregroundStyle(Theme.onSurface).lineLimit(8)
                }
            }
        }
        .padding()
    }

    private var metaLine: String {
        var parts: [String] = []
        if let info, info.firstYear > 0 {
            parts.append(info.lastYear > info.firstYear ? "\(info.firstYear) – \(info.lastYear)" : String(info.firstYear))
        } else if releaseYear(card.releaseKey) > 0 {
            parts.append(String(releaseYear(card.releaseKey)))
        }
        if card.runtimeMin > 0 { parts.append(L("series_runtime", card.runtimeMin)) }
        if card.rating > 0 { parts.append("★ \(Formatters.rating(card.rating))/10") }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        guard let config = model.activeList else { return }
        error = nil
        do {
            info = try await model.repository.seriesInfo(config, seriesId: card.seriesId, defaultName: card.name)
        } catch is CancellationError {
            return
        } catch {
            self.error = (error as? PlaylistError)?.userMessage ?? PlaylistError.unknown.userMessage
        }
    }
}

/// Favourites with per-category tabs (Live/Movies/Series/All).
struct FavoritesView: View {
    @Environment(AppModel.self) private var model
    @State private var tab: BrowseTab = .all
    @State private var entries: [FavoriteEntry] = []

    var body: some View {
        let shown = entries.filter { entry in
            guard let type = tab.sourceType else { return true }
            return entry.sourceType == type
        }
        VStack(spacing: 8) {
            Picker("", selection: $tab) {
                ForEach(BrowseTab.allCases, id: \.self) { tab in
                    let count = tab.sourceType.map { type in entries.filter { $0.sourceType == type }.count } ?? entries.count
                    Text("\(tab.label) \(count)").tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            if shown.isEmpty {
                EmptyStateView(text: L("favorites_empty"))
            } else {
                List(shown) { entry in
                    switch entry {
                    case .channel(let channel):
                        ChannelRow(channel: channel).listRowBackground(Theme.background)
                    case .series(let card):
                        NavigationLink(value: Route.series(card)) {
                            VodRow(name: card.name, posterUrl: card.posterUrl, rating: card.rating, subtitle: L("tab_series"),
                                   favorite: true, quality: card.qualityTag)
                        }
                        .swipeActions {
                            Button(L("remove_favorite"), role: .destructive) { model.toggleFavorite(card.favoriteKey) }
                        }
                        .listRowBackground(Theme.background)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle(L("favorites"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: model.favorites) {
            let playlist = model.playlist
            let catalog = model.catalog
            let keys = model.favorites
            entries = await Task.detached { buildFavorites(playlist: playlist, catalog: catalog, keys: keys) }.value
        }
    }
}
