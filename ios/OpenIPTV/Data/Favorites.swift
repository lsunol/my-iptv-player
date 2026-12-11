import Foundation

/// One row of the Favourites screen: a playable channel (M3U channel or a
/// catalogue movie mapped to one) or a starred series (opens the drill-down).
enum FavoriteEntry: Identifiable, Hashable {
    case channel(Channel)
    case series(SeriesCard)

    var id: String {
        switch self {
        case .channel(let channel): return channel.id
        case .series(let card): return "series:\(card.seriesId)"
        }
    }

    var favoriteKey: String {
        switch self {
        case .channel(let channel): return channel.favoriteKey
        case .series(let card): return card.favoriteKey
        }
    }

    var sourceType: SourceType {
        switch self {
        case .channel(let channel): return channel.sourceType
        case .series: return .series
        }
    }
}

/// Channels first (every quality variant sharing a key), then catalogue items
/// whose key no channel already carries, so nothing is listed twice.
func buildFavorites(playlist: Playlist?, catalog: VodCatalog?, keys: Set<String>) -> [FavoriteEntry] {
    if keys.isEmpty { return [] }
    var result: [FavoriteEntry] = []
    var seen = Set<String>()
    for channel in playlist?.channels ?? [] where keys.contains(channel.favoriteKey) {
        result.append(.channel(channel))
        seen.insert(channel.favoriteKey)
    }
    for item in catalog?.movies ?? [] where keys.contains(item.favoriteKey) && seen.insert(item.favoriteKey).inserted {
        result.append(.channel(item.toChannel()))
    }
    for card in catalog?.series ?? [] where keys.contains(card.favoriteKey) && seen.insert(card.favoriteKey).inserted {
        result.append(.series(card))
    }
    return result
}
