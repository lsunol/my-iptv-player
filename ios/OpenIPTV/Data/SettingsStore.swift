import Foundation

enum VodLayout: String {
    case grid = "GRID"
    case list = "LIST"
}

/// Small persisted settings. The lists (which carry credentials) live in a
/// JSON file in app-private storage excluded from backups; the rest are plain
/// `UserDefaults` values (favourite keys, layout, mute, sort choices).
final class SettingsStore {
    private let defaults: UserDefaults
    private let listsFile: URL

    private enum Key {
        static let activeList = "active_list_id"
        static let favorites = "favorite_keys"
        static let vodLayout = "v1_vod_layout"
        static let muted = "v1_player_muted"
        static let movieHintSeen = "v1_movie_detail_hint_seen"
    }

    init(defaults: UserDefaults = .standard, dir: URL = AppDirectories.root) {
        self.defaults = defaults
        listsFile = dir.appendingPathComponent("lists.json")
    }

    // MARK: Lists

    func loadLists() -> [PlaylistConfig] {
        guard let data = try? Data(contentsOf: listsFile),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return [] }
        // Decode each list on its own: one corrupt entry must not hide the others.
        return raw.compactMap { element in
            guard let object = element as? [String: Any],
                  let itemData = try? JSONSerialization.data(withJSONObject: object) else { return nil }
            return try? JSONDecoder().decode(PlaylistConfig.self, from: itemData)
        }
    }

    func saveLists(_ lists: [PlaylistConfig]) {
        guard let data = try? JSONEncoder().encode(lists) else { return }
        try? data.write(to: listsFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    var activeListId: String? {
        get { defaults.string(forKey: Key.activeList) }
        set { defaults.set(newValue, forKey: Key.activeList) }
    }

    // MARK: Preferences

    var favoriteKeys: Set<String> {
        get { Set(defaults.stringArray(forKey: Key.favorites) ?? []) }
        set { defaults.set(Array(newValue).sorted(), forKey: Key.favorites) }
    }

    var vodLayout: VodLayout {
        get { defaults.string(forKey: Key.vodLayout).flatMap(VodLayout.init(rawValue:)) ?? .grid }
        set { defaults.set(newValue.rawValue, forKey: Key.vodLayout) }
    }

    /// Persisted player mute; no stored value means "with sound".
    var playerMuted: Bool {
        get { defaults.bool(forKey: Key.muted) }
        set { defaults.set(newValue, forKey: Key.muted) }
    }

    var movieDetailHintSeen: Bool {
        get { defaults.bool(forKey: Key.movieHintSeen) }
        set { defaults.set(newValue, forKey: Key.movieHintSeen) }
    }

    private func lastChannelKey(_ listId: String) -> String { "v1_last_channel_\(listId)" }

    /// The `Channel.id` last opened from [listId] (live channels only).
    func lastChannelId(_ listId: String) -> String? { defaults.string(forKey: lastChannelKey(listId)) }

    func setLastChannelId(_ listId: String, _ value: String?) {
        defaults.set(value, forKey: lastChannelKey(listId))
    }

    private func sortKey(_ listId: String, _ tab: SourceType) -> String { "v1_sort_\(listId)_\(tab.rawValue)" }
    private func languageKey(_ listId: String) -> String { "v1_lang_\(listId)" }

    func catalogSort(_ listId: String, _ tab: SourceType) -> String? { defaults.string(forKey: sortKey(listId, tab)) }

    func setCatalogSort(_ listId: String, _ tab: SourceType, _ value: String?) {
        defaults.set(value, forKey: sortKey(listId, tab))
    }

    func catalogLanguage(_ listId: String) -> String? { defaults.string(forKey: languageKey(listId)) }

    func setCatalogLanguage(_ listId: String, _ value: String?) {
        defaults.set(value, forKey: languageKey(listId))
    }

    func clearCatalogControls(_ listId: String) {
        defaults.removeObject(forKey: sortKey(listId, .movie))
        defaults.removeObject(forKey: sortKey(listId, .series))
        defaults.removeObject(forKey: languageKey(listId))
        defaults.removeObject(forKey: lastChannelKey(listId))
    }
}
