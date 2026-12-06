import Foundation

/// Cache for recently STREAMED audio (1.17ds): a song you already
/// streamed plays from disk instead of re-downloading the full file.
/// Explicit downloads (DownloadStore) are separate and never evicted;
/// this cache is automatic and LRU-evicted under a size cap. Audio
/// quality is untouched -- it stores the exact file the player
/// streamed.
final class StreamCache: @unchecked Sendable {
    static let shared = StreamCache()

    /// Keep at most this much streamed audio on disk.
    private static let maxBytes: Int64 = 500 * 1024 * 1024

    private let directory: URL
    private let indexURL: URL
    private let lock = NSLock()
    private var inFlight: Set<String> = []
    /// videoId -> (trackId, lastAccess). Persisted as JSON.
    private var index: [String: IndexRow] = [:]

    private struct IndexRow: Codable {
        var trackId: String?
        var lastAccess: Date
    }

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        directory = support.appendingPathComponent("stream-cache", isDirectory: true)
        indexURL = directory.appendingPathComponent("index.json")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var backupValues = URLResourceValues()
        backupValues.isExcludedFromBackup = true
        var mutableDirectory = directory
        try? mutableDirectory.setResourceValues(backupValues)
        loadIndex()
    }

    private static func filename(_ videoId: String) -> String {
        videoId + ".m4a"
    }

    /// A cached file for a track, by the track itself first (a stream
    /// cached under an older video id still counts when the catalogue
    /// swapped the id), then by video id. Touching the access time
    /// keeps a replayed song from being evicted.
    func localURL(for track: Track) -> URL? {
        lock.lock()
        defer { lock.unlock() }
        if let videoId = index.first(where: { $0.value.trackId == track.id })?.key,
           let url = fileIfExists(videoId) {
            touch(videoId: videoId)
            return url
        }
        if let videoId = track.videoId, let url = fileIfExists(videoId) {
            touch(videoId: videoId)
            return url
        }
        return nil
    }

    private func fileIfExists(_ videoId: String) -> URL? {
        let url = directory.appendingPathComponent(Self.filename(videoId))
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Fetch the proxy file in the background while the track plays.
    /// Fire and forget: playback never waits on it, and a failed fetch
    /// just means the next play streams again. Skips when already
    /// cached or already fetching.
    func store(track: Track, sourceURL: URL) async {
        guard let videoId = track.videoId, !videoId.isEmpty else { return }
        lock.lock()
        if fileIfExists(videoId) != nil || inFlight.contains(videoId) {
            lock.unlock()
            return
        }
        inFlight.insert(videoId)
        lock.unlock()
        defer {
            lock.lock()
            inFlight.remove(videoId)
            lock.unlock()
        }
        var request = URLRequest(url: sourceURL)
        request.setValue("bytes=0-", forHTTPHeaderField: "Range")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) || http.statusCode == 206,
              !data.isEmpty else { return }
        let dest = directory.appendingPathComponent(Self.filename(videoId))
        try? data.write(to: dest, options: .atomic)
        lock.lock()
        index[videoId] = IndexRow(trackId: track.id, lastAccess: Date())
        saveIndex()
        evictIfNeeded()
        lock.unlock()
    }

    /// Called with the lock held.
    private func touch(videoId: String) {
        index[videoId]?.lastAccess = Date()
        saveIndex()
    }

    /// Called with the lock held.
    private func evictIfNeeded() {
        var total: Int64 = 0
        var sizes: [String: Int64] = [:]
        for videoId in index.keys {
            let url = directory.appendingPathComponent(Self.filename(videoId))
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
            sizes[videoId] = size
            total += size
        }
        guard total > Self.maxBytes else { return }
        let ordered = index.keys.sorted { (index[$0]?.lastAccess ?? .distantPast) < (index[$1]?.lastAccess ?? .distantPast) }
        for videoId in ordered {
            if total <= Self.maxBytes { break }
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(Self.filename(videoId)))
            total -= sizes[videoId] ?? 0
            index.removeValue(forKey: videoId)
        }
        saveIndex()
    }

    private func loadIndex() {
        guard let data = try? Data(contentsOf: indexURL),
              let stored = try? JSONDecoder().decode([String: IndexRow].self, from: data) else { return }
        index = stored
    }

    /// Called with the lock held.
    private func saveIndex() {
        guard let data = try? JSONEncoder().encode(index) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }
}
