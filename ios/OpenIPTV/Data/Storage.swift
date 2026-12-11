import Foundation

/// App-private directories. Everything here may contain provider
/// credentials (playlists embed them), so it is excluded from iCloud/iTunes
/// backups, like the Android app disables backups.
enum AppDirectories {
    static let root: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return prepare(base.appendingPathComponent("OpenIPTV", isDirectory: true))
    }()

    static func prepare(_ url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var copy = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? copy.setResourceValues(values)
        return url
    }

    static func safeName(_ listId: String) -> String {
        let safe = listId.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return safe.isEmpty ? "list" : safe
    }
}

/// The last successfully downloaded playlist of each list, keyed by list id.
/// Opening a list parses this file without any network request.
final class PlaylistCache: @unchecked Sendable {
    let dir: URL

    init(dir: URL = AppDirectories.root) {
        self.dir = AppDirectories.prepare(dir)
    }

    func file(for listId: String) -> URL {
        dir.appendingPathComponent("playlist-\(AppDirectories.safeName(listId)).cache")
    }

    /// The cached file, or nil when there is none.
    func read(_ listId: String) -> URL? {
        let url = file(for: listId)
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        return size > 0 ? url : nil
    }

    /// A fresh unique temp file in the same directory (so the commit is an
    /// atomic same-volume replace, and two loads never share a temp).
    func stageTempFile(for listId: String) -> URL {
        dir.appendingPathComponent("playlist-\(AppDirectories.safeName(listId)).cache.\(UUID().uuidString).tmp")
    }

    /// Installs [temp] as the new cache entry. The previous entry is only
    /// replaced once the new one is fully on disk.
    @discardableResult
    func commit(_ temp: URL, listId: String) -> Bool {
        let target = file(for: listId)
        do {
            if FileManager.default.fileExists(atPath: target.path) {
                _ = try FileManager.default.replaceItemAt(target, withItemAt: temp)
            } else {
                try FileManager.default.moveItem(at: temp, to: target)
            }
            return true
        } catch {
            try? FileManager.default.removeItem(at: temp)
            return false
        }
    }

    func delete(_ listId: String) {
        let target = file(for: listId)
        try? FileManager.default.removeItem(at: target)
        // Sweep temps a killed load may have left behind.
        let prefix = target.lastPathComponent + "."
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        for name in files where name.hasPrefix(prefix) && name.hasSuffix(".tmp") {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }
}

/// The merged Xtream catalogue of one list, so the poster grid opens without
/// network. Written atomically and only after all four API calls succeeded.
final class XtreamCache: @unchecked Sendable {
    let dir: URL

    init(dir: URL = AppDirectories.root) {
        self.dir = AppDirectories.prepare(dir)
    }

    private func file(for listId: String) -> URL {
        dir.appendingPathComponent("xtream-\(AppDirectories.safeName(listId)).json")
    }

    func read(_ listId: String) -> VodCatalog? {
        guard let data = try? Data(contentsOf: file(for: listId)), !data.isEmpty else { return nil }
        return decodeVodCatalog(data)
    }

    func write(_ listId: String, catalog: VodCatalog) {
        guard let data = try? JSONEncoder().encode(catalog) else { return }
        try? data.write(to: file(for: listId), options: .atomic)
    }

    func delete(_ listId: String) {
        try? FileManager.default.removeItem(at: file(for: listId))
    }
}
