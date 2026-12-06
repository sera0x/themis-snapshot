import Foundation
import Observation

/// Offline copies of tracks. The web player can hand a file to the browser
/// cache; the app keeps the actual audio on disk, so a plane, a tunnel or a
/// dead network still plays the songs that were downloaded.
///
/// Files live in Application Support (not Caches) because iOS may evict
/// Caches whenever it wants, which would silently undo a download.
///
/// 1.17dd: downloads run on a BACKGROUND URLSession, so they keep going
/// when the app is backgrounded, suspended or terminated, and hand the
/// finished file back on relaunch. A foreground (default) session dies
/// with the app, which is why downloads used to stop the moment the user
/// left the app. Background sessions cannot use completion-handler tasks,
/// so this store is the session's delegate: progress, completion and
/// errors all arrive as delegate callbacks, on any queue, and hop to the
/// main actor to update state.
/// A download interrupted mid-flight is NOT restarted from zero: the
/// session hands back resume data, which is saved to disk and used to
/// resume the same transfer on the next attempt (or automatically when
/// the app relaunches and finds the transfer gone). The old 60s request
/// timeout is gone too: on a slow connection it killed a healthy
/// transfer halfway, and the retry then started from byte zero.
@MainActor
@Observable
final class DownloadStore: NSObject, URLSessionDownloadDelegate {
    static let shared = DownloadStore()

    /// The background session's identifier. Stable across launches: iOS
    /// replays pending delegate events to the session recreated with
    /// this identifier, which is how a download that finished while the
    /// app was away gets marked done instead of lost.
    static let backgroundIdentifier = "app.themis.downloads"

    enum State: Equatable {
        case downloading(Double)
        case done
        case failed(String)
    }

    struct Item: Identifiable, Equatable {
        var id: String { videoId }
        let videoId: String
        /// The catalogue track this download belongs to (1.17ds): a
        /// song's video id can change after download (dead video
        /// swapped for an alternate), and the track id is what lets
        /// playback find the file under the new id.
        var trackId: String? = nil
        var title: String
        var artist: String
        var bytes: Int64
        /// Catalogue length, kept so a downloaded track still shows its
        /// duration offline (the Downloads list builds its Tracks from
        /// this index, not from the server).
        var durationMs: Int?
        var state: State
    }

    private(set) var items: [String: Item] = [:]

    private var tasks: [String: URLSessionDownloadTask] = [:]

    private let directory: URL
    private let indexURL: URL
    private let pendingURL: URL

    private struct Stored: Codable {
        let video_id: String
        let title: String
        let artist: String
        let bytes: Int64
        /// Optional so an index written before this existed still decodes.
        var durationMs: Int?
        /// Optional so an index written before this existed still decodes.
        var track_id: String?
    }

    /// Created in init, not lazy: @Observable cannot track a lazy
    /// property whose initialiser references self, and a background
    /// session must exist from launch so iOS can replay pending
    /// delegate events to it. IUO because the session needs self as its
    /// delegate, which is only legal once every other stored property
    /// is set (an IUO counts as initialised to nil until then).
    private var session: URLSession!

    /// The completion handler iOS gave the app for background events.
    /// Called once the session has delivered every pending event.
    private var backgroundCompletionHandler: (() -> Void)?

    /// Called from the app delegate when iOS wakes the app for this
    /// session's events. The session already exists from init, so iOS
    /// replays the pending delegate callbacks to it.
    func handleBackgroundEvents(completionHandler: @escaping () -> Void) {
        backgroundCompletionHandler = completionHandler
        reconcile()
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            DownloadStore.shared.backgroundCompletionHandler?()
            DownloadStore.shared.backgroundCompletionHandler = nil
        }
    }

    private override init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory,
                                               in: .userDomainMask)[0]
        directory = support.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        indexURL = directory.appendingPathComponent("index.json")
        pendingURL = directory.appendingPathComponent("pending.json")
        super.init()
        let config = URLSessionConfiguration.background(withIdentifier: Self.backgroundIdentifier)
        config.httpCookieStorage = .shared
        config.httpShouldSetCookies = true
        // A download may legitimately wait hours for connectivity or for
        // the app to be woken; the old 900s resource timeout could kill
        // a queued transfer. A day is the practical bound.
        config.timeoutIntervalForResource = 86400
        config.waitsForConnectivity = true
        config.sessionSendsLaunchEvents = true
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        load()
        reconcile()
    }

    // MARK: - Disk

    nonisolated private static func filename(_ videoId: String) -> String {
        // Video ids are already URL-safe; sanitise anyway so nothing can shape
        // a path.
        videoId.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } + ".m4a"
    }

    nonisolated private static func destination(_ videoId: String) -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory,
                                               in: .userDomainMask)[0]
        let dir = support.appendingPathComponent("Downloads", isDirectory: true)
        return dir.appendingPathComponent(filename(videoId))
    }

    /// Where an interrupted transfer's resume data lives, so the next
    /// attempt (or the next launch) continues it instead of restarting.
    nonisolated private static func resumeDataURL(_ videoId: String) -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory,
                                               in: .userDomainMask)[0]
        let dir = support.appendingPathComponent("Downloads", isDirectory: true)
        return dir.appendingPathComponent("resume-" + filename(videoId) + ".data")
    }

    nonisolated private static func loadResumeData(_ videoId: String) -> Data? {
        try? Data(contentsOf: resumeDataURL(videoId))
    }

    nonisolated private static func saveResumeData(_ data: Data, videoId: String) {
        try? data.write(to: resumeDataURL(videoId), options: .atomic)
    }

    nonisolated private static func clearResumeData(_ videoId: String) {
        try? FileManager.default.removeItem(at: resumeDataURL(videoId))
    }

    func localURL(_ videoId: String?) -> URL? {
        guard let videoId, !videoId.isEmpty else { return nil }
        let url = Self.destination(videoId)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// (1.17ds) Find a downloaded file for a track, by the track
    /// itself first (a download cached under an older video id still
    /// counts when the catalogue swapped the id), then by video id.
    func localURL(for track: Track) -> URL? {
        if let hit = items.values.first(where: { $0.trackId == track.id }),
           let url = localURL(hit.videoId) { return url }
        return localURL(track.videoId)
    }

    /// The download item for a track, by track id first then video id.
    /// The track menu's size must come from the same item the player
    /// finds, or a video-id swap shows "0 MB" for a file that is there.
    func item(for track: Track) -> Item? {
        if let hit = items.values.first(where: { $0.trackId == track.id }) { return hit }
        guard let videoId = track.videoId else { return nil }
        return items[videoId]
    }

    func isDownloaded(_ videoId: String?) -> Bool {
        localURL(videoId) != nil
    }

    func state(of videoId: String?) -> State? {
        guard let videoId else { return nil }
        return items[videoId]?.state
    }

    var downloaded: [Item] {
        items.values
            .filter { $0.state == .done }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    var totalBytes: Int64 {
        items.values.filter { $0.state == .done }.reduce(0) { $0 + $1.bytes }
    }

    var activeCount: Int {
        items.values.filter { if case .downloading = $0.state { return true }; return false }.count
    }

    func sizeText(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useMB, .useGB]
        return formatter.string(fromByteCount: bytes)
    }

    // MARK: - Downloading

    func download(_ track: Track) {
        guard let videoId = track.videoId, !videoId.isEmpty else { return }
        if isDownloaded(videoId) {
            items[videoId]?.state = .done
            return
        }
        if tasks[videoId] != nil { return }
        startTask(videoId: videoId, track: track, resumeData: Self.loadResumeData(videoId))
    }

    /// Create (or resume) the transfer for a track. A fresh transfer
    /// first warms the server-side file (prepare, download=1): the
    /// server fetches the audio to its own disk in parallel, so the
    /// phone's GET is served from a finished file instead of waiting
    /// behind a cold yt-dlp resolve + fetch. The phone never re-resolves
    /// YouTube itself -- audioURL is pure URL building, no network --
    /// and the proxy URL (not a direct googlevideo URL, whose carrier
    /// path stalls on this phone) is the reliable path. No request
    /// timeout: the old 60s timeout killed slow transfers halfway, and
    /// the retry then started from zero.
    private func startTask(videoId: String, track: Track, resumeData: Data?) {
        let task: URLSessionDownloadTask
        if let resumeData {
            task = session.downloadTask(withResumeData: resumeData)
        } else {
            guard let url = API.audioURL(videoId: videoId) else { return }
            API.shared.prepare(videoId: videoId, download: true)
            var request = URLRequest(url: url)
            // Same rendition AVPlayer decodes, and a plain full-file GET so the
            // server can keep a copy of exactly this encoding.
            request.setValue("bytes=0-", forHTTPHeaderField: "Range")
            task = session.downloadTask(with: request)
        }
        items[videoId] = Item(videoId: videoId, trackId: track.id, title: track.title, artist: track.artist,
                              bytes: 0, durationMs: track.durationMs, state: .downloading(0))
        save()
        // The delegate callbacks carry only the task, so the video id
        // rides here -- it is also how a relaunched app re-attaches a
        // transfer it did not start in this process.
        task.taskDescription = videoId
        tasks[videoId] = task
        task.resume()
    }

    /// Re-attach to transfers that outlived the app, and resume the
    /// ones iOS dropped. Runs at launch and when iOS wakes the app for
    /// background events. A transfer with neither a live task nor resume
    /// data cannot be continued, so it is marked failed (tap to retry)
    /// instead of silently vanishing or restarting from zero unasked.
    func reconcile() {
        session.getAllTasks { [weak self] all in
            Task { @MainActor in
                guard let self else { return }
                var live: [String: URLSessionDownloadTask] = [:]
                for task in all {
                    guard let task = task as? URLSessionDownloadTask,
                          let videoId = task.taskDescription, !videoId.isEmpty else { continue }
                    live[videoId] = task
                    self.tasks[videoId] = task
                    if self.items[videoId] == nil {
                        self.items[videoId] = Item(videoId: videoId, title: videoId, artist: "",
                                                   bytes: 0, durationMs: nil, state: .downloading(0))
                    } else if case .downloading = self.items[videoId]?.state ?? .done {
                        // Keep the downloading state; progress resumes on
                        // the next delegate callback.
                    } else {
                        self.items[videoId]?.state = .downloading(0)
                    }
                }
                for (videoId, item) in self.items {
                    guard case .downloading = item.state, live[videoId] == nil else { continue }
                    if let resumeData = Self.loadResumeData(videoId) {
                        let track = Track(id: item.videoId, videoId: item.videoId, title: item.title,
                                          artist: item.artist, durationMs: item.durationMs)
                        self.startTask(videoId: videoId, track: track, resumeData: resumeData)
                    } else {
                        var failed = item
                        failed.state = .failed("Download interrupted — tap to retry.")
                        self.items[videoId] = failed
                    }
                }
                self.save()
            }
        }
    }

    // MARK: - Background session delegate

    /// Progress. Background sessions have no completion-handler tasks
    /// and no KVO progress object to keep, so this is the progress UI.
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                                totalBytesExpectedToWrite: Int64) {
        guard let videoId = downloadTask.taskDescription, !videoId.isEmpty else { return }
        let value = totalBytesExpectedToWrite > 0
            ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : 0
        Task { @MainActor in
            DownloadStore.shared.progress(videoId, value)
        }
    }

    /// The transfer finished: move the file into place now -- the temp
    /// file is deleted as soon as this returns.
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        guard let videoId = downloadTask.taskDescription, !videoId.isEmpty else { return }
        let destination = Self.destination(videoId)
        var moved = false
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.moveItem(at: location, to: destination)
            moved = FileManager.default.fileExists(atPath: destination.path)
        } catch {
            moved = false
        }
        Self.clearResumeData(videoId)
        let finished = moved
        Task { @MainActor in
            DownloadStore.shared.finish(videoId: videoId, moved: finished,
                                        failure: finished ? nil : "Could not save the file.")
        }
    }

    /// A transfer ended, with or without an error. With an error, keep
    /// the resume data so the next attempt continues where this one
    /// stopped instead of starting from zero.
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
                                didCompleteWithError error: Error?) {
        guard let videoId = task.taskDescription, !videoId.isEmpty else { return }
        guard let error else { return }
        if let data = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
            Self.saveResumeData(data, videoId: videoId)
        }
        let message = error.localizedDescription
        Task { @MainActor in
            DownloadStore.shared.finish(videoId: videoId, moved: false, failure: message)
        }
    }

    private func progress(_ videoId: String, _ value: Double) {
        guard var item = items[videoId] else { return }
        if case .done = item.state { return }
        item.state = .downloading(min(0.99, max(0, value)))
        items[videoId] = item
    }

    private func finish(videoId: String, moved: Bool, failure: String?) {
        tasks[videoId] = nil
        var item = items[videoId]
            ?? Item(videoId: videoId, title: videoId, artist: "", bytes: 0,
                    durationMs: nil, state: .downloading(0))
        if moved {
            let url = Self.destination(videoId)
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
            item.bytes = size
            item.state = .done
            ToastCenter.shared.show("Downloaded.")
        } else {
            item.state = .failed(failure ?? "Download failed.")
            ToastCenter.shared.show(failure ?? "Download failed.")
        }
        items[videoId] = item
        save()
    }

    func cancel(_ videoId: String) {
        // Capture resume data first: cancelling outright would throw
        // away the bytes already fetched.
        if let task = tasks[videoId] {
            task.cancel { data in
                if let data { Self.saveResumeData(data, videoId: videoId) }
            }
        }
        tasks[videoId] = nil
        if case .done = items[videoId]?.state ?? .done { return }
        items[videoId] = nil
        save()
    }

    func remove(_ videoId: String) {
        cancel(videoId)
        Self.clearResumeData(videoId)
        try? FileManager.default.removeItem(at: Self.destination(videoId))
        items[videoId] = nil
        save()
    }

    func removeAll() {
        for (videoId, _) in items {
            remove(videoId)
        }
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        items.removeAll()
        save()
    }

    // MARK: - Index

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let stored = try? JSONDecoder().decode([Stored].self, from: data) else {
            loadPending()
            return
        }
        for row in stored {
            let url = directory.appendingPathComponent(Self.filename(row.video_id))
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            // Trust the file on disk, not the stored count: an index saved
            // mid-download (or a finish that read 0) shows "0 MB" for a
            // file that is really there.
            let diskBytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? row.bytes
            items[row.video_id] = Item(videoId: row.video_id, trackId: row.track_id, title: row.title,
                                       artist: row.artist, bytes: diskBytes,
                                       durationMs: row.durationMs, state: .done)
        }
        loadPending()
    }

    /// Transfers that were in flight when the app last went away.
    /// Without this, a relaunch would forget the download entirely.
    private func loadPending() {
        guard let data = try? Data(contentsOf: pendingURL),
              let stored = try? JSONDecoder().decode([Stored].self, from: data) else { return }
        for row in stored where items[row.video_id] == nil {
            items[row.video_id] = Item(videoId: row.video_id, trackId: row.track_id, title: row.title,
                                       artist: row.artist, bytes: row.bytes,
                                       durationMs: row.durationMs, state: .downloading(0))
        }
    }

    private func save() {
        let rows = downloaded.map {
            Stored(video_id: $0.videoId, title: $0.title, artist: $0.artist, bytes: $0.bytes,
                   durationMs: $0.durationMs, track_id: $0.trackId)
        }
        guard let data = try? JSONEncoder().encode(rows) else { return }
        try? data.write(to: indexURL, options: .atomic)
        let pending = items.values.filter {
            if case .downloading = $0.state { return true }; return false
        }.map {
            Stored(video_id: $0.videoId, title: $0.title, artist: $0.artist, bytes: $0.bytes,
                   durationMs: $0.durationMs, track_id: $0.trackId)
        }
        guard let pendingData = try? JSONEncoder().encode(pending) else { return }
        try? pendingData.write(to: pendingURL, options: .atomic)
    }
}
