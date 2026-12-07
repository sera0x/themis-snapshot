import AVFoundation
import CoreMedia
import MediaPlayer
import Observation
import UIKit
import WidgetKit

/// The playback engine. One AVPlayer, a queue of tracks, the now playing
/// entry the lock screen reads, and the remote commands it sends back.
///
/// This is the whole reason for a native build: audio comes out of AVPlayer
/// under an explicit `.playback` session, so it keeps running when the app is
/// backgrounded or the screen is locked, which a WKWebView cannot promise.
@MainActor
@Observable
final class Player {
    static let shared = Player()

    // Two players, like the web's two audio elements: a real crossfade
    // needs two sounds at once. `player` is always the active one, so every
    // existing call site keeps working unchanged.
    private let playerA = AVPlayer()
    private let playerB = AVPlayer()
    private var activeIsA = true
    private var player: AVPlayer { activeIsA ? playerA : playerB }
    private var idlePlayer: AVPlayer { activeIsA ? playerB : playerA }
    private var timeObserverPlayer: AVPlayer?
    private var isCrossfading = false
    private var crossfadeTask: Task<Void, Never>?

    var crossfadeSeconds: Double {
        get {
            // Default is 6s, not 0: UserDefaults.double returns 0 for a
            // key that was never set, which made crossfade look broken
            // out of the box (it was simply off). An explicit Off (0)
            // still works.
            if UserDefaults.standard.object(forKey: "themis.crossfade") == nil {
                return 6.0
            }
            return UserDefaults.standard.double(forKey: "themis.crossfade")
        }
        set { UserDefaults.standard.set(newValue, forKey: "themis.crossfade") }
    }
    var normaliseOn: Bool {
        get { UserDefaults.standard.object(forKey: "themis.normalise") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "themis.normalise") }
    }
    var lowDataOn: Bool {
        get { UserDefaults.standard.bool(forKey: "themis.lowData") }
        set {
            UserDefaults.standard.set(newValue, forKey: "themis.lowData")
            NotificationCenter.default.post(name: .themisLowDataChanged, object: nil)
        }
    }

    /// FlowMix: when a queue runs out, the next songs are picked to
    /// match the feel of what is playing (audio fingerprint + the
    /// listener's own session flow), instead of the regular radio.
    /// Off by default; a choice in Settings -> Playback.
    var flowMixOn: Bool {
        get { UserDefaults.standard.object(forKey: "themis.flowMix") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "themis.flowMix") }
    }

    /// True once the player has run out of the user's queue and is
    /// auto-picking what plays next by flow. Cleared when the user
    /// manually starts a track or playlist.
    var isAutomixing = false
    /// The artist whose radio is driving the queue. Set when an artist
    /// shelf is tapped (This Is / radio / Sounds like / top mix / album):
    /// the queue then keeps topping up from that artist + similar artists
    /// + same-feel tracks, endlessly, instead of drifting back to random
    /// songs from history. Cleared by any other play.
    var radioArtist: String?
    /// A queue started by playSingle (one track + recommender top-up),
    /// as opposed to a user-chosen playlist/album. A radio queue re-seeds
    /// from every track: each song starts its own algorithm.
    private var isRadioQueue = false
    /// The track the current radio queue was seeded from. When a different
    /// track starts, the queue re-seeds from it and this moves to it.
    private var radioSeedId: String?

    /// Audio quality: 0 = Auto, 1 = High, 2 = Data saver. Auto is High on
    /// Wi-Fi and Data saver on mobile data (an expensive network).
    var audioQuality: Int {
        get { UserDefaults.standard.integer(forKey: "themis.audioQuality") }
        set {
            let old = UserDefaults.standard.integer(forKey: "themis.audioQuality")
            UserDefaults.standard.set(newValue, forKey: "themis.audioQuality")
            // (1.17dp) Turning Data saver off must start motion on the
            // track already playing, not only on the next one.
            if old != newValue {
                NotificationCenter.default.post(name: .themisDataSaverChanged, object: nil)
            }
        }
    }

    /// Audio visualizer (the mod's): the Now Playing background pulses
    /// with the bass, mids and highs. Off by default; a choice in
    /// Settings -> Playback, never forced on.
    var visualizerOn: Bool {
        get { UserDefaults.standard.bool(forKey: "themis.visualizer") }
        set { UserDefaults.standard.set(newValue, forKey: "themis.visualizer") }
    }

    /// Accent follows the cover (the mod's): the player's accent colour
    /// comes from the current artwork instead of the fixed peach.
    /// Follow the cover's colours in the player background. ON by
    /// default (the artwork-led player); the user can turn it off in
    /// Settings. A plain bool(forKey:) reads false when the key was
    /// never set, so default to true until the user chooses.
    var followArtworkColors: Bool {
        get {
            if UserDefaults.standard.object(forKey: "themis.followArtworkColors") == nil { return true }
            return UserDefaults.standard.bool(forKey: "themis.followArtworkColors")
        }
        set { UserDefaults.standard.set(newValue, forKey: "themis.followArtworkColors") }
    }

    /// Playback speed, 0.5-2x. Pitch is preserved (timeDomain), so a
    /// faster song does not chipmunk.
    var playbackRate: Double {
        get { UserDefaults.standard.object(forKey: "themis.playbackRate") as? Double ?? 1.0 }
        set { UserDefaults.standard.set(newValue, forKey: "themis.playbackRate") }
    }
    /// Bumped on every setPlaybackRate. playbackRate itself is a computed
    /// UserDefaults read, so @Observable never sees it change and the
    /// speed button's label never updated after a tap -- the view only
    /// re-renders when a stored property it read changes. The label
    /// reads this version (via .id) so it refreshes with the new rate.
    private(set) var playbackRateVersion = 0

    /// Apply a new speed now (and keep it for play()/resume(), which use
    /// defaultRate).
    func setPlaybackRate(_ rate: Double) {
        playbackRate = rate
        playbackRateVersion += 1
        player.defaultRate = Float(rate)
        if isPlaying { player.rate = Float(rate) }
    }
    /// True when the current quality choice means a low-bitrate stream.
    var isDataSaver: Bool {
        if audioQuality == 2 { return true }
        if audioQuality == 1 { return false }
        return Connectivity.shared.isExpensive
    }

    /// iOS system Low Data Mode (Settings -> Mobile Data -> Low Data
    /// Mode), from NWPath.isConstrained -- NOT the app's own manual
    /// lowDataOn toggle. When the system says the network is
    /// constrained, animated art must not load or play: the static
    /// cover shows instead. Read live (not cached) so flipping the
    /// system switch takes effect without an app restart.
    var systemLowData: Bool { Connectivity.shared.isConstrained }

    /// The three switches that can block animated art, as one
    /// combined state (1.17dr). Before this, the gates were checked
    /// in three separate places (loadAnimatedArtwork, bigAnimated,
    /// motionBlocker) and re-run from two separate observers -- and
    /// the app's own lowDataOn toggle had no observer at all, so
    /// flipping it mid-track did nothing until the next song. One
    /// object, one reason, one refresh.
    struct MotionGate {
        let systemLowData: Bool
        let appLowData: Bool
        let dataSaver: Bool

        var blocked: Bool { systemLowData || appLowData || dataSaver }

        /// Short clause naming the blocking switch, e.g. "Data saver
        /// is on (Settings → Audio quality)". Checked in the same
        /// order the old guards ran (app Low Data, system Low Data,
        /// Data saver).
        var reason: String? {
            if appLowData { return "Low Data Mode is on (THEMIS Settings → Playback)" }
            if systemLowData { return "iOS Low Data Mode is on (Settings → Mobile Data)" }
            if dataSaver { return "Data saver is on (Settings → Audio quality)" }
            return nil
        }

        /// One line for the diag, so Settings shows the live state
        /// of every gate instead of a bare zero count.
        var summary: String {
            "Gates: iOS Low Data \(systemLowData ? "on" : "off") · THEMIS Low Data \(appLowData ? "on" : "off") · Data saver \(dataSaver ? "on" : "off")"
        }
    }

    /// The three motion gates as one object (1.17dr).
    var motionGate: MotionGate {
        MotionGate(systemLowData: systemLowData, appLowData: lowDataOn, dataSaver: isDataSaver)
    }

    /// One refresh for every gate change (1.17dr MotionGate): any of
    /// the three switches flipping re-runs the motion load for the
    /// track playing now. loadAnimatedArtwork re-checks the gates
    /// itself, so one call covers both directions (a gate turning on
    /// diverts to the Fluid still, one turning off loads the real
    /// motion).
    private func refreshMotionForGateChange() {
        motionToken += 1
        guard let current else { return }
        loadAnimatedArtwork(for: current)
    }

    /// The item now playing, for the visualizer tap to check it is
    /// still current before installing.
    var currentItem: AVPlayerItem? { player.currentItem }

    /// Durations the player measured from the real audio file, keyed by
    /// video id. Once a duration is learned it sticks: a replay never shows
    /// the catalogue's wrong value (0:01, or 5m for a 2m song) again.
    private static let learnedDurationsKey = "themis.learnedDurations"
    func learnedDuration(for videoId: String) -> Double? {
        (UserDefaults.standard.dictionary(forKey: Self.learnedDurationsKey) as? [String: Double])?[videoId]
    }
    func saveLearnedDuration(_ seconds: Double, for videoId: String) {
        guard seconds.isFinite, seconds > 5 else { return }
        var dict = (UserDefaults.standard.dictionary(forKey: Self.learnedDurationsKey) as? [String: Double]) ?? [:]
        dict[videoId] = seconds
        UserDefaults.standard.set(dict, forKey: Self.learnedDurationsKey)
    }
    /// The duration to report to the server for the current track: the
    /// EFFECTIVE length the player displays, not the raw file length.
    /// A file can be longer than the song (Limerence: file 11:36, song
    /// 5:48); reporting the file's length made the server overwrite the
    /// correct catalogue value with it on the next play.
    private var currentLearnedDurationMs: Int? {
        guard let vid = current?.videoId else { return nil }
        if duration > 5 { return Int(duration * 1000) }
        if let item = player.currentItem?.duration.seconds, item.isFinite, item > 5 {
            return Int(item * 1000)
        }
        if let learned = learnedDuration(for: vid) { return Int(learned * 1000) }
        return nil
    }
    var muted: Bool {
        get { UserDefaults.standard.bool(forKey: "themis.muted") }
        set { UserDefaults.standard.set(newValue, forKey: "themis.muted") }
    }
    private var timeObserver: Any?
    /// Widget commands (AppIntent -> Keychain -> here). The nonce of
    /// the last command acted on, so a tap is never executed twice.
    private var lastWidgetCommandNonce: String?
    private var widgetCommandTimer: Timer?
    private var backgroundSaveObserver: NSObjectProtocol?
    private var constrainedObserver: NSObjectProtocol?
    private var dataSaverObserver: NSObjectProtocol?
    private var lowDataObserver: NSObjectProtocol?
    private var itemEndObserver: NSObjectProtocol?
    private var failureObserver: NSObjectProtocol?
    private var stallObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var mediaResetObserver: NSObjectProtocol?
    private var routeObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var artworkToken = 0
    private var motionToken = 0
    private var tickCounter = 0
    private var retryCount = 0
    /// Tracks in a row that would not play. The second one in a row stops
    /// the queue instead of spinning through songs that will all fail the
    /// same way. Reset the moment a track really plays.
    private var consecutiveFailures = 0
    private var retryTrackId: String?
    /// Where to resume after a retry. An early end is a stream hiccup, not
    /// a finished song, so the retry picks up where it stopped (1s before,
    /// for a smooth overlap) instead of starting the song over.
    private var pendingResumeAt: Double?
    /// Stall detector: the last position that actually advanced, and when.
    private var lastAdvanceAt = Date()
    private var lastAdvancePosition = 0.0
    /// When the player has been waiting for data this long, it is stuck.
    private var stalledSince: Date?
    /// Mid-song stall recovery (1.17dh): a song that played fine and
    /// then died partway through must hold its position and retry
    /// until the audio is back — not be abandoned after one retry.
    /// `midSongRetryCount` is the attempts spent on THIS track since
    /// it was last really playing; `midSongStallPosition` is where
    /// the audio died; `midSongRetrying` means a retry is in flight
    /// or the song is being watched after one; `midSongBackoffPending`
    /// means a retry is queued (so the 12s detector cannot queue a
    /// second one for the same stall). A track gets at most
    /// `midSongMaxRetries` attempts, alternating the proxy and the
    /// direct URL, before the player stops on it with a message.
    private var midSongRetryCount = 0
    private var midSongStallPosition = 0.0
    private var midSongRetrying = false
    private var midSongBackoffPending = false
    private var midSongStallTask: Task<Void, Never>?
    private let midSongMaxRetries = 6

    /// The stall detector compares the clock with the last position that
    /// moved. That bookkeeping belongs to one song: carrying it over made a
    /// new song (position 0) look frozen against the old one's 200s, so ~10s
    /// into every following track it "stalled", reloaded the song (the 2s
    /// restart) and used up the single retry, so the next real hiccup skipped.
    private func resetStallClock() {
        lastAdvancePosition = 0
        lastAdvanceAt = Date()
        stalledSince = nil
    }
    private var loudnessToken = 0
    private var resumeAfterInterruption = false
    private var resumeRetries = 0
    /// True only when the listener pressed pause. A phone call, a video in
    /// another app or a route change must not count as "they wanted silence",
    /// or the music never comes back on its own.
    private var userStopped = false
    private var extending = false
    /// When the current refill started. A refill's awaits are bounded
    /// by the API session (30s request / 120s resource), so a fetch
    /// older than 150s is stale by definition -- a hung task must never
    /// freeze every later refill forever (1.17df).
    private var extendingSince: Date?
    /// True when a refill is in flight AND fresh. A stale one counts as free.
    private var isExtendingStale: Bool {
        guard extending, let since = extendingSince else { return false }
        return Date().timeIntervalSince(since) > 150
    }
    /// Guard so one track end advances the queue exactly once (web's
    /// _advancedFor). Without it the 0.25s clock and the end notification
    /// can both fire for the same ending and skip tracks into silence.
    private var advancingFor: String?
    /// The track the user explicitly skipped FROM with Next/Previous.
    /// Set synchronously by next()/previous(); advanceAfterEnd's
    /// repeat-one branch refuses to replay it. See that branch.
    private var skippedTrackId: String?
    /// What the widget timeline was last reloaded for. WidgetKit gives
    /// ~40-70 reloads a day; calling reloadAllTimelines on every
    /// publishNowPlaying burned the budget in about an hour and iOS
    /// then froze the last snapshot. Only a real change reloads it.
    private var lastWidgetTrackId: String?
    private var lastWidgetIsPlaying = false
    /// Track id whose cover art was last uploaded to /nowplaying. The
    /// 2s tick reports position every time, but the ~239 KB base64
    /// cover is only (re-)sent when the track changes. (1.17do: the
    /// every-2s full-art upload was ~4.5 MB/min -- the 4.32 GB leak.)
    private var lastReportedArtworkTrackId: String?
    /// Last static artwork, re-applied on every publish so a later publish
    /// can never lose the lock-screen cover.
    /// The MPMediaItemArtwork built ONCE per image (in didSet), reused by
    /// every publishNowPlaying instead of rebuilt on every now-playing
    /// update (the tick publishes every 2s). Rebuilding it each time
    /// re-registered the same image with the system over and over.
    private var lastArtwork: UIImage? {
        didSet {
            if let art = lastArtwork {
                lastArtworkItem = MPMediaItemArtwork(boundsSize: art.size) { _ in art }
            } else {
                lastArtworkItem = nil
            }
        }
    }
    private var lastArtworkItem: MPMediaItemArtwork?
    /// Day 1: a blank cover that replaces the previous track's art
    /// the moment the song changes. Removing the artwork key leaves
    /// iOS showing the cached old sleeve under the new title; setting
    /// a new (blank) artwork forces the refresh, and the real cover
    /// replaces it when loadArtwork finishes.
    private static let blankArtwork: MPMediaItemArtwork = {
        let size = CGSize(width: 1, height: 1)
        UIGraphicsBeginImageContextWithOptions(size, true, 1)
        UIColor.black.setFill()
        UIRectFill(CGRect(origin: .zero, size: size))
        let img = UIGraphicsGetImageFromCurrentImageContext() ?? UIImage()
        UIGraphicsEndImageContext()
        return MPMediaItemArtwork(boundsSize: size) { _ in img }
    }()
    /// The animated artwork objects for the current track, stored like
    /// lastArtworkItem and re-applied on every publishNowPlaying. The
    /// animated keys used to be set once, at the end of
    /// loadAnimatedArtwork, and every later publish rebuilt the dict
    /// from the getter: if the system does not hand the animated
    /// objects back, the tick publish (every 2s) silently dropped them
    /// within seconds of them being set, so the lock screen never
    /// animated while the in-app player -- which plays the HLS directly
    /// and never touches these keys -- worked fine. Stored as Any so
    /// the iOS 26-only type needs no availability on the property.
    private var lastAnimatedSquare: Any?
    private var lastAnimatedTall: Any?
    /// Next-track prefetch, once per track (web prefetches at dur-30).
    private var prefetchedFor: String?
    /// Direct URLs resolved ahead of time, keyed by video id, so the next
    /// track starts at once instead of paying an on-device resolve gap.
    private var prefetchedURLs: [String: (url: URL, headers: [String: String])] = [:]
    /// The videoId whose AVPlayerItem is already sitting on the idle
    /// player, buffering, from the dur-30 warm-up. beginCrossfade uses
    /// it when it matches the next track instead of building a fresh
    /// item with no buffer.
    private var prebufferedVid: String?
    /// A volume the listener set by hand; the server loudness gain must not
    /// overwrite it mid-song.
    private var manualVolume: Float?
    /// The mini player can ask the full player to open with lyrics or the
    /// queue already showing, like the web bar's pills do.
    var presentLyrics = false
    var presentQueue = false

    /// Sleep timer, the same one the web player has: either a countdown that
    /// fades out, or "at the end of this track".
    private(set) var sleepUntil: Date?
    private(set) var sleepAtTrackEnd = false
    private var sleepTask: Task<Void, Never>?

    private(set) var queue: [Track] = []
    /// Tracks the user explicitly queued (Add to queue / Play next).
    /// The radio reseed (reseedRadio) rebuilds everything after the
    /// current track from the new song's algorithm, and without this
    /// it wiped those picks the moment the next track started -- the
    /// song sat in Up Next until the current track ended, then was
    /// gone. Kept picks survive a reseed, ahead of the fresh radio.
    private var userQueuedIds: Set<String> = []
    private(set) var index = 0
    private(set) var isPlaying = false
    private(set) var isLoading = false
    private(set) var lastError: String?

    /// Day 0: one completion event per play session. The id of the
    /// track whose full_listen/skip was already reported, so a track
    /// that ends twice (end observer + crossfade + safety net) does
    /// not report twice and poison completion_ratio.
    private var completionReportedFor: String?

    /// Day 0: report how one play session ended, once.
    /// - full_listen: played to the end, or past ~85% of the track.
    /// - skip: advanced away early (before 30s, or before half).
    /// - source: who advanced it — "user" (Next/Previous/tap),
    ///   "natural_end" (played out), "auto_after_failure" (the player
    ///   moved on because the track could not play; never a user skip).
    private func reportCompletion(source: String) {
        guard let t = current else { return }
        guard completionReportedFor != t.id else { return }
        completionReportedFor = t.id
        let limit = catalogueDuration > 5 ? catalogueDuration : duration
        let ms = Int(position * 1000)
        if limit > 0, position >= limit * 0.85 {
            API.shared.markFullListen(t, msPlayed: ms, learnedDurationMs: currentLearnedDurationMs)
            print("[THEMIS-PLAY] full_listen track=\(t.id) video=\(t.videoId ?? "-") ms=\(ms) source=\(source)")
        } else if position < 30 || (limit > 0 && position < limit * 0.5) {
            API.shared.markSkipped(t, msPlayed: ms, source: source, learnedDurationMs: currentLearnedDurationMs)
            print("[THEMIS-PLAY] skip track=\(t.id) video=\(t.videoId ?? "-") ms=\(ms) source=\(source)")
        } else {
            // Mid-track advance: a plain play already covers it.
            print("[THEMIS-PLAY] partial track=\(t.id) video=\(t.videoId ?? "-") ms=\(ms) source=\(source)")
        }
    }

    /// Day 0: one structured line per failed resolve attempt, so a
    /// dead track can be diagnosed from the log alone — which track,
    /// which stage, and what the error was.
    private func logResolveFailure(videoId: String, stage: String, error: String) {
        print("[THEMIS-RESOLVE] FAIL video=\(videoId) stage=\(stage) error=\(error)")
    }
    /// Set when a track cannot play at all (no direct URL and no proxy):
    /// the full player shows a "sign in with YouTube" prompt. Cleared
    /// the moment a new item is installed.
    var youTubeSignInSuggested = false
    var position: Double = 0
    var duration: Double = 0
    /// Catalogue length (track.durationMs). The file/stream can be longer than the song
    /// (different upload, trailing silence) — the clock, scrubber and end-of-track must never run past this.
    private var catalogueDuration: Double = 0
    private var loudnessFactor: Float = 1
    private var fadeTask: Task<Void, Never>?
    var isShuffled = false
    enum RepeatMode { case off, all, one }
    var repeatMode: RepeatMode = .off
    private var originalQueue: [Track] = []

    var current: Track? { queue.indices.contains(index) ? queue[index] : nil }
    var hasTrack: Bool { current != nil }
    /// Confirmed audio playback: the player is actually rendering
    /// sound right now — rate above zero, timeControlStatus .playing,
    /// and the item ready. timeControlStatus alone is not enough: a
    /// stalled or failed item can sit in a "playing" state while
    /// nothing comes out, and the lock screen already gates its rate
    /// on this same condition (see publishNowPlaying). The progress
    /// bar and the play/pause state follow this, never the bare flag.
    private var isConfirmedPlaying: Bool {
        player.rate > 0 && player.timeControlStatus == .playing
            && player.currentItem?.status == .readyToPlay
    }
    var progress: Double {
        guard duration > 1 else { return 0 }
        return min(1, max(0, position / duration))
    }

    private init() {
        MainThreadWatchdog.start()
        // Starting at once beats waiting for the buffer to look comfortable:
        // the server streams the file while it downloads, and a stall is
        // handled below rather than paid for up front on every track.
        player.automaticallyWaitsToMinimizeStalling = true
        activateSession()
        registerRemoteCommands()
        observeSessionEvents()
        // NO checkWidgetCommands() here (1.17de): a command left in the
        // Keychain from a previous session (widget tapped while the app
        // was suspended/killed) used to fire on next launch, when
        // `current` was nil, so toggleOrResumeLast() fell through to
        // restoreLastPlayed(autoplay: true) -- the app auto-played on
        // open. The 0.5s timer below still drains commands while the
        // app is alive, scenePhase.active drains one the moment the
        // app wakes, and checkWidgetCommands() itself now ignores
        // commands older than ~60s. Launch only ever restores PAUSED.
        restoreLastPlayed()
        // Persist the last played song when the app backgrounds, so a
        // force-quit or a background kill never loses it: the tick saves
        // are the freshness, this is the guarantee.
        backgroundSaveObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil,
            queue: .main
        ) { [weak self] _ in self?.saveLastPlayed() }
        // Widget AppIntents write commands into the shared Keychain;
        // poll them so the widget toggles in place without opening
        // the app. Fires while the app is alive (foreground, or
        // background with audio); a suspended app picks the command
        // up when it wakes.
        widgetCommandTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkWidgetCommands() }
        }
        // Any motion gate flipping while the app is alive (1.17dr
        // MotionGate): one refresh re-runs the motion load for the
        // track playing now. loadAnimatedArtwork re-checks the gates
        // itself, so one call covers both directions (a gate turning
        // on diverts to the Fluid still, one turning off loads the
        // real motion). The system switch posts
        // .themisLowDataModeChanged, the app toggle posts
        // .themisLowDataChanged, Data saver posts
        // .themisDataSaverChanged.
        constrainedObserver = NotificationCenter.default.addObserver(
            forName: .themisLowDataModeChanged, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshMotionForGateChange() }
        }
        // Data saver and the app's own Low Data toggle flipping
        // while the app is alive: the same single refresh as the
        // system switch above (1.17dr MotionGate). The app toggle had
        // no observer at all before this -- flipping it did nothing
        // until the next song.
        dataSaverObserver = NotificationCenter.default.addObserver(
            forName: .themisDataSaverChanged, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshMotionForGateChange() }
        }
        lowDataObserver = NotificationCenter.default.addObserver(
            forName: .themisLowDataChanged, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshMotionForGateChange() }
        }
        itemEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main
        ) { [weak self] note in
            // Capture which track ended NOW, synchronously: if the user
            // taps Next before the Task below runs, `current` is already
            // the next song, and a repeat-one replay would restart the
            // wrong track. That is the bug: with repeat-one on, tapping
            // Next replayed the repeated song until repeat was turned off.
            let endedId = self?.current?.id
            Task { @MainActor in
                guard let self,
                      let item = note.object as? AVPlayerItem,
                      item === self.player.currentItem else { return }
                // The stream ended. The catalogue duration is NULL
                // for most tracks and wrong for duplicates, so it
                // cannot say whether the song was cut short. The
                // audio itself can: its own duration, when known,
                // is the ground truth. Only retry when the audio
                // ended well before its own (or the catalogue's)
                // length; otherwise the song is done, move on.
                // Retrying a finished song is what made it replay
                // and then skip to the next track.
                let itemDur = self.player.currentItem?.duration.seconds ?? 0
                let endAt: Double
                if itemDur.isFinite, itemDur > 5 {
                    endAt = itemDur
                } else if self.catalogueDuration > 5 {
                    endAt = self.catalogueDuration
                } else {
                    endAt = 0
                }
                if endAt == 0 {
                    // No length is known at all: the file never really
                    // loaded, so this "end" is a failed load, not a
                    // finished song. Route it through handleFailure
                    // (retry + circuit breaker) instead of advancing
                    // straight to the next track.
                    self.handleFailure(nil)
                    return
                }
                // Only a song that ended very early is a cut-short
                // stream worth retrying. The catalogue duration is wrong
                // for many tracks, so a finished song often sits well
                // under 70% of it — and retrying a finished song is what
                // made it replay and then skip to the next track.
                if endAt > 30, self.position < endAt * 0.3 {
                    self.handleFailure(nil)
                    return
                }
                self.advanceAfterEnd(endedTrackId: endedId)
            }
        }
        failureObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: nil, queue: .main
        ) { [weak self] note in
            Task { @MainActor in
                guard let self,
                      let item = note.object as? AVPlayerItem,
                      item === self.player.currentItem else { return }
                self.handleFailure(item.error)
            }
        }
        stallObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemPlaybackStalled, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isPlaying else { return }
                self.isLoading = true
            }
        }
    }

    // MARK: - Session events

    /// A phone call, a headphone unplug or a route change all have to leave the
    /// app in a state the lock screen agrees with; otherwise the phone shows
    /// "playing" while nothing comes out.
    private func observeSessionEvents() {
        // A media-services reset (a crash in the audio daemon, a Bluetooth
        // stack restart) deactivates everyone's session without an
        // interruption notification. Without this the app went quiet for good.
        mediaResetObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.activateSession()
                if self.resumeAfterInterruption || (self.isPlaying && !self.userStopped) {
                    self.resumeRetries = 0
                    self.attemptResume()
                }
            }
        }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            Task { @MainActor in
                guard let self,
                      let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
                if type == .began {
                    // Remember the intent before pausing; whether iOS offers
                    // `.shouldResume` afterwards depends on which app took the
                    // session, and it is usually absent when another player
                    // grabbed it and has since gone away.
                    self.resumeAfterInterruption = self.isPlaying && !self.userStopped
                    self.player.pause()
                    self.isPlaying = false
                    self.publishNowPlaying(reloadWidget: true)
                } else {
                    // Only resume when the interruption began while music was
                    // playing. An interruption that began while paused must
                    // not start playback on its own.
                    guard self.resumeAfterInterruption else { return }
                    // The session is not always ready the instant the
                    // interruption ends; retry activation instead of giving up
                    // and leaving the app silent until the next tap.
                    self.resumeRetries = 0
                    self.attemptResume()
                }
            }
        }
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] note in
            Task { @MainActor in
                guard let self,
                      let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
                self.pause()
            }
        }
    }

    // MARK: - Session

    private func activateSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setActive(true)
    }

    // MARK: - Queue

    func play(_ tracks: [Track], startAt start: Int = 0, artist: String? = nil) {
        let playable = tracks.filter { $0.isPlayable }
        guard !playable.isEmpty else { return }
        // The user chose this music: flow is no longer driving.
        isAutomixing = false
        // A list the user picked (playlist / album / shelf) is theirs,
        // not the recommender's: it never re-seeds.
        isRadioQueue = false
        radioSeedId = nil
        // An artist shelf hands its artist along, and the queue then keeps
        // topping up from that artist's world. Any other play clears it.
        radioArtist = artist
        // Capture the track that is actually playing BEFORE swapping the
        // queue: capturing it after the swap reads the new queue's track at
        // the old index, which made Shuffle resume the same audio.
        let wanted = current?.id
        queue = playable
        // A list the user picked replaces the queue outright: any
        // picks queued into the old queue belonged to it, not this one.
        userQueuedIds = []
        index = min(max(0, start), playable.count - 1)
        if let wanted, playable[index].id == wanted, player.currentItem != nil {
            resume()
            return
        }
        loadCurrent(autoplay: true)
    }

    /// Play one song and keep going: the queue is topped up with the
    /// recommender's radio for it, so the end of the list is never a dead end.
    func playSingle(_ track: Track) {
        radioArtist = nil
        play([track], startAt: 0)
        isRadioQueue = true
        radioSeedId = track.id
        if let videoId = track.videoId { topUpRadio(seed: videoId) }
    }

    /// Claim the refill slot: false when a fresh refill is already in
    /// flight, true otherwise (free, or stale -- the old flag is reset).
    private func claimExtending() -> Bool {
        guard !extending || isExtendingStale else { return false }
        extending = true
        extendingSince = Date()
        return true
    }

    private func releaseExtending() {
        extending = false
        extendingSince = nil
    }

    /// One retry for a transient failure: a single 500 / blip must not
    /// leave the queue stale. Returns nil only if both attempts fail.
    private func retryOnce<T>(_ work: () async throws -> T) async -> T? {
        if let v = try? await work() { return v }
        return try? await work()
    }

    private func topUpRadio(seed: String) {
        guard claimExtending() else { return }
        Task { [weak self] in
            defer { self?.releaseExtending() }
            guard let self else { return }
            let queued = self.queue.map { $0.id }
            // An artist radio is running: stay in that artist's world
            // (more of them, similar artists, same-feel tracks), endlessly.
            if let artist = self.radioArtist,
               let radio = await self.retryOnce({
                   try await API.shared.artistRadio(
                       artist: artist, userId: Session.shared.userId,
                       exclude: queued)
               }),
               !radio.isEmpty, self.enqueueNext(radio) > 0 {
                // Artist radio, not automixing: the pill stays for flow.
                return
            }
            if self.flowMixOn,
               let flow = await self.retryOnce({
                   try await API.shared.flow(seedVideoId: seed,
                                             userId: Session.shared.userId,
                                             exclude: queued)
               }),
               !flow.isEmpty, self.enqueueNext(flow) > 0 {
                self.isAutomixing = true
                return
            }
            if let radio = await self.retryOnce({
                try await API.shared.radio(seedVideoId: seed,
                                           userId: Session.shared.userId)
            }),
               !radio.isEmpty, self.enqueueNext(radio) > 0 {
                return
            }
            // Every fetch failed or handed back only duplicates: fall
            // back to a fresh fetch for the track playing NOW (its
            // artist's radio), then radio from an earlier queue track
            // -- the same fallbacks extendQueue has -- instead of
            // leaving the stale queue silently in place.
            if let artist = self.current?.artist,
               let radio = await self.retryOnce({
                   try await API.shared.artistRadio(
                       artist: artist, userId: Session.shared.userId,
                       exclude: queued)
               }),
               !radio.isEmpty, self.enqueueNext(radio) > 0 {
                return
            }
            for track in self.queue.reversed().prefix(3) where track.videoId != seed {
                if let vid = track.videoId,
                   let radio = try? await API.shared.radio(seedVideoId: vid,
                                                           userId: Session.shared.userId),
                   !radio.isEmpty, self.enqueueNext(radio) > 0 {
                    return
                }
            }
        }
    }

    /// Fetch more tracks when the queue runs out. `next` used to pause at the
    /// last item, which felt like the queue had capped out.
    /// Endless: the refill must actually add something. The server could
    /// hand back the same tracks that are already queued, and enqueueNext
    /// dedupes those away, so a refill could add zero and playback stopped
    /// even though the queue "had" 30 tracks. Flow now takes the whole
    /// queue as exclude; if a fetch still adds nothing, fall back to the
    /// last track's artist radio, then to radio from an earlier queue
    /// track. Only when every fallback is empty does the caller stop.
    private func extendQueue(from seed: String) async {
        if extending {
            // A top-up is already in flight for this song; wait for it
            // to land (up to 10s -- a slow 3G refill that landed just
            // after the old 3s wait used to make Next give up and pause
            // while the queue refilled a second later). A stale flag
            // does not wait at all: claimExtending below resets it.
            for _ in 0..<40 where extending && !isExtendingStale {
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
        guard claimExtending() else { return }
        defer { releaseExtending() }
        let queued = queue.map { $0.id }
        // An artist radio is running: stay in that artist's world.
        if let artist = radioArtist,
           let radio = try? await API.shared.artistRadio(
               artist: artist, userId: Session.shared.userId,
               exclude: queued),
           !radio.isEmpty, enqueueNext(radio) > 0 {
            // Artist radio, not automixing: the pill stays for flow.
            return
        }
        if flowMixOn,
           let flow = try? await API.shared.flow(seedVideoId: seed,
                                                 userId: Session.shared.userId,
                                                 exclude: queued),
           !flow.isEmpty, enqueueNext(flow) > 0 {
            isAutomixing = true
            return
        }
        if let radio = try? await API.shared.radio(seedVideoId: seed,
                                                   userId: Session.shared.userId),
           !radio.isEmpty, enqueueNext(radio) > 0 {
            return
        }
        // Nothing new from the seed: the last track's artist radio (with
        // the whole queue excluded), then radio from an earlier queue
        // track, so the queue never just ends on a refill that came back
        // all duplicates.
        if let artist = current?.artist,
           let radio = try? await API.shared.artistRadio(
               artist: artist, userId: Session.shared.userId,
               exclude: queued),
           !radio.isEmpty, enqueueNext(radio) > 0 {
            return
        }
        for track in queue.reversed().prefix(3) where track.videoId != seed {
            if let vid = track.videoId,
               let radio = try? await API.shared.radio(seedVideoId: vid,
                                                       userId: Session.shared.userId),
               !radio.isEmpty, enqueueNext(radio) > 0 {
                return
            }
        }
    }

    func toggle() {
        isPlaying ? pause() : resume()
    }

    /// Widget play button: toggle the current track, or resume the last
    /// played track when nothing is loaded (so the button works even
    /// after a force-close).
    func toggleOrResumeLast() {
        if current != nil {
            toggle()
        } else {
            // Nothing loaded: restore the last-played track and play it
            // -- the user tapped the resume widget, so this is explicit.
            restoreLastPlayed(autoplay: true)
        }
    }

    /// Act on a widget AppIntent command (toggle-play / next /
    /// previous / resume-last) written into the shared Keychain. The nonce makes
    /// each tap fire exactly once, even though the time observer
    /// and the timer both poll. Format is "name:nonce:unix-timestamp"
    /// (see WidgetCommand.send). A command older than ~60s is IGNORED:
    /// it was tapped while the app was dead/suspended and the user has
    /// long since moved on -- firing it on a later launch is what made
    /// the app auto-play on open. An old two-part "name:nonce" command
    /// (pre-1.17de widget) is stale by definition and ignored too.
    func checkWidgetCommands() {
        guard let raw = ThemisKeychain.loadCommand(), !raw.isEmpty else { return }
        let parts = raw.split(separator: ":").map(String.init)
        guard parts.count == 3 else { ThemisKeychain.clearCommand(); return }
        let (name, nonce, tsString) = (parts[0], parts[1], parts[2])
        guard let ts = Double(tsString) else { ThemisKeychain.clearCommand(); return }
        if Date().timeIntervalSince1970 - ts > 60 {
            // Stale: clear it so it can never fire later, and do nothing.
            ThemisKeychain.clearCommand()
            return
        }
        guard nonce != lastWidgetCommandNonce else { return }
        lastWidgetCommandNonce = nonce
        ThemisKeychain.clearCommand()
        switch name {
        case "toggle-play": toggleOrResumeLast()
        case "next": next()
        case "previous": previous()
        case "resume-last": resume()
        default: break
        }
    }

    func pause() {
        cancelCrossfade()
        userStopped = true
        resumeAfterInterruption = false
        player.pause()
        // A user pause stops the mid-song retry loop too: the user
        // asked for silence, and a queued retry must not start the
        // song back up on its own.
        midSongStallTask?.cancel()
        midSongStallTask = nil
        midSongRetrying = false
        midSongBackoffPending = false
        isPlaying = false
        // A pause mid-load must clear the loading flag too, or the
        // button keeps showing pause on a song that is now paused.
        isLoading = false
        // Persist the effective duration at pause time, so a resume
        // after any length of pause has it to show (the tick only
        // learns it while playing, and a streamed item's duration can
        // stay indefinite -- without this there was nothing to restore
        // from). Same condition as the tick's saveLearnedDuration.
        if let vid = current?.videoId, duration > 5,
           (catalogueDuration == 0 || abs(duration - catalogueDuration) <= 5) {
            saveLearnedDuration(duration, for: vid)
        }
        saveLastPlayed()
        publishNowPlaying(reloadWidget: true)
    }

    func resume() {
        // No item yet (fresh launch, or the launch restore bailed): the
        // play button must still start the song. Load the current track
        // on the proxy fast path instead of swallowing the tap; when
        // nothing is loaded at all, restore the last played song first.
        guard player.currentItem != nil else {
            if current != nil {
                // The player item was dropped (e.g. after a failure):
                // reload from the queue, resuming from the paused
                // position instead of restarting at 0.
                if position > 1 { pendingResumeAt = max(0, position - 1) }
                loadCurrent(autoplay: true, preferProxy: true)
            } else {
                // No track at all: restore the last-played track and
                // play it -- resume() is only called from an explicit play.
                restoreLastPlayed(autoplay: true)
            }
            return
        }
        // A failed item never plays again: tapping play on it is a
        // no-op, which is how the player wedged silent and only a
        // force-close fixed it. The same goes for a track the player
        // stopped on after its mid-song retries ran out (lastError
        // set, item wedged but not .failed): tapping play must reload
        // the track (fresh resolve) instead of playing the dead item.
        if player.currentItem?.status == .failed || lastError != nil {
            // The last attempt failed: retry the resolve from scratch,
            // resuming from the paused position instead of 0.
            if position > 1 { pendingResumeAt = max(0, position - 1) }
            retryCount = 0
            midSongRetryCount = 0
            midSongRetrying = false
            loadCurrent(autoplay: true)
            return
        }
        // The stall detector's clock froze at the pause: while paused
        // the tick skips its stall block (isPlaying false, userStopped
        // true), so lastAdvanceAt is still the pre-pause time. Without
        // a reset, a pause longer than the 12s patience makes the very
        // first tick after resume read "frozen for 12s" and fire
        // retryMidSongStall, which re-resolves the track 2s later --
        // the play -> quiet -> play stutter. A resume is a new
        // playback epoch: restart the clock here, like loadCurrent
        // and seek do. (Resetting in pause() would NOT fix it: the
        // pause itself still accrues after that reset.)
        resetStallClock()
        userStopped = false
        resumeAfterInterruption = false
        fadeTask?.cancel(); fadeTask = nil
        activateSession()
        player.volume = loudnessFactor
        player.play()
        isPlaying = true
        isLoading = player.timeControlStatus != .playing
        publishNowPlaying(reloadWidget: true)
    }

    /// Called when the app comes back to the foreground. This only resumes
    /// when an interruption actually began while music was playing and its
    /// ``.ended`` never arrived (some apps release the session without one).
    /// A plain return to the app must NOT start playback: reopening THEMIS
    /// leaves the song on rest until the play button is tapped.
    func resumeIfInterrupted() {
        guard hasTrack, resumeAfterInterruption, !userStopped, !isPlaying else { return }
        resumeRetries = 0
        attemptResume()
    }

    /// Reactivate and retry: session activation can fail for a second or two
    /// after another app lets go, and one failed attempt used to leave the app
    /// paused until it was tapped.
    private func attemptResume() {
        guard hasTrack, !userStopped else { return }
        guard resumeRetries < 6 else {
            resumeAfterInterruption = false
            return
        }
        resumeRetries += 1
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setActive(true)
        } catch {
            retryResumeLater()
            return
        }
        // As in resume(): the stall clock froze while the session was
        // away, and a stale lastAdvanceAt would fire a false mid-song
        // retry on the first tick back.
        resetStallClock()
        player.volume = loudnessFactor
        player.play()
        isPlaying = true
        isLoading = player.timeControlStatus != .playing
        publishNowPlaying(reloadWidget: true)
        resumeAfterInterruption = false
        // If the player did not actually start (the route is still owned by
        // the other app), try again shortly instead of pretending to play.
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard let self else { return }
            if self.player.rate == 0, !self.userStopped {
                self.retryResumeLater()
            } else {
                self.resumeRetries = 0
            }
        }
    }

    private func retryResumeLater() {
        guard resumeRetries < 6 else { return }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard let self, !self.userStopped else { return }
            self.attemptResume()
        }
    }

    func toggleShuffle() {
        isShuffled.toggle()
        if isShuffled {
            originalQueue = queue
            let cur = current
            var rest = queue; if !rest.isEmpty { rest.remove(at: index) }
            rest.shuffle()
            queue = (cur.map { [$0] } ?? []) + rest; index = 0
            // Shuffle only reorders what comes next. The song playing
            // now keeps playing — tapping shuffle must never change
            // the track.
        } else if !originalQueue.isEmpty {
            let cur = current; queue = originalQueue; originalQueue = []
            index = cur.flatMap { c in queue.firstIndex { $0.id == c.id } } ?? 0
        }
        publishNowPlaying(reloadWidget: true)
    }
    func toggleRepeat() {
        repeatMode = repeatMode == .off ? .all : (repeatMode == .all ? .one : .off)
        // Turning repeat-one ON must stop an advance already running: a
        // crossfade triggered before the tap would otherwise finish and
        // move to the next track even though repeat-one is now on.
        // cancelCrossfade restores the outgoing volume and stops the
        // incoming player; the track then ends naturally and
        // advanceAfterEnd replays it.
        if repeatMode == .one { cancelCrossfade() }
        publishNowPlaying(reloadWidget: true)
    }
    func next() {
        // An explicit skip cancels a queued mid-song retry: the user
        // has moved on, and a retry firing into the new (or restarted)
        // track would drag it back to the old dropout point.
        midSongStallTask?.cancel()
        midSongStallTask = nil
        midSongRetrying = false
        midSongBackoffPending = false
        // Repeat-one must never override an explicit Next: remember the
        // track being skipped from, so a late end notification for it
        // cannot replay it (see advanceAfterEnd).
        skippedTrackId = current?.id
        // Day 0: a user Next is a skip signal (or a full listen when
        // past ~85%). Report the outcome, not just a bare play.
        if position > 3 {
            reportCompletion(source: "user")
        } else if let t = current {
            API.shared.markPlayed(t, msPlayed: Int(position * 1000), learnedDurationMs: currentLearnedDurationMs)
        }
        if isShuffled, queue.count > 1 {
            // Never "next" onto the song already playing: a random pick
            // over the whole queue could land on the current index and
            // replay it.
            var nextIndex = index
            while nextIndex == index { nextIndex = Int.random(in: 0..<queue.count) }
            index = nextIndex
            loadCurrent(autoplay: true); return
        }
        if index + 1 < queue.count {
            index += 1
            loadCurrent(autoplay: true)
            return
        }
        // Repeat-all wraps to the first track instead of fetching more:
        // Next at the end of the queue with repeat-all on should loop,
        // not stall on a slow 3G extendQueue that can return nothing
        // and leave the app sitting at isLoading with no song.
        if repeatMode == .all, !queue.isEmpty {
            index = 0
            loadCurrent(autoplay: true)
            return
        }
        // Repeat-one with no next track replays the current song
        // instead of fetching more: repeat-one means "this song, again".
        if repeatMode == .one {
            position = 0
            resetStallClock()
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            player.play()
            isPlaying = true
            publishNowPlaying(reloadWidget: true)
            return
        }
        guard let seed = current?.videoId else {
            pause()
            return
        }
        isLoading = true
        Task { [weak self] in
            guard let self else { return }
            await self.extendQueue(from: seed)
            if self.index + 1 < self.queue.count {
                self.index += 1
                self.loadCurrent(autoplay: true)
            } else {
                self.isLoading = false
                self.pause()
            }
        }
    }

    func previous() {
        // As in next(): an explicit navigation cancels a queued
        // mid-song retry (a Previous restart from 0 must not be
        // dragged back to the old dropout point by a late retry).
        midSongStallTask?.cancel()
        midSongStallTask = nil
        midSongRetrying = false
        midSongBackoffPending = false
        // A fade in flight when Previous is tapped must die: the user
        // explicitly navigated, and a crossfade that keeps running
        // finishes by advancing to the NEXT track -- the opposite of
        // what was asked -- while its volume ramp leaves this player
        // quiet. (The seek(0) branch below used to leave it running.)
        cancelCrossfade()
        // Mid-track "previous" restarts the song, like every player people
        // already use; before three seconds it moves to the last track.
        if position > 3 {
            seek(0)
            return
        }
        guard index > 0 else {
            seek(0)
            return
        }
        // Same as next(): an explicit Previous beats repeat-one.
        skippedTrackId = current?.id
        if position > 3 {
            reportCompletion(source: "user")
        }
        index -= 1
        loadCurrent(autoplay: true)
    }

    func addToQueue(_ track: Track) {
        guard track.isPlayable else { return }
        if let videoId = track.videoId,
           queue.contains(where: { $0.videoId == videoId }) { return }
        queue.append(track)
        userQueuedIds.insert(track.id)
        publishNowPlaying()
    }

    func playNext(_ track: Track) {
        guard track.isPlayable else { return }
        // Already playing: there is nothing to queue, and inserting a second
        // copy of the current track put two rows with the same id in the
        // queue, which crashed the app.
        if track.id == current?.id { return }
        // Snapshot the current id before mutating: reading `current` inside
        // the removeAll predicate saw a shifting index as rows were removed.
        let currentId = current?.id
        queue.removeAll { $0.videoId == track.videoId && $0.id != currentId }
        if queue.isEmpty {
            play([track])
            return
        }
        // Already up next: do not stack a second copy behind the current one.
        if queue.indices.contains(index + 1), queue[index + 1].id == track.id { return }
        queue.insert(track, at: min(index + 1, queue.count))
        userQueuedIds.insert(track.id)
        publishNowPlaying()
    }

    func seek(_ seconds: Double) {
        let limit = catalogueDuration > 5 ? catalogueDuration : duration
        let clamped = max(0, min(seconds, limit > 0 ? limit : seconds))
        position = clamped
        resetStallClock()
        lastAdvancePosition = clamped
        // Day 1: a seek issued while the item is still loading is
        // lost -- AVPlayer drops it and the playhead stays at 0:00
        // while the UI shows the scrubbed position. Hold it and let
        // the readyToPlay handler apply it once the item is ready.
        guard player.currentItem?.status == .readyToPlay else {
            pendingSeek = clamped
            publishNowPlaying(reloadWidget: true)
            return
        }
        pendingSeek = nil
        // Exact seeking over a stream means waiting on a fresh HTTP range for
        // every drag; a third of a second is inaudible and returns at once.
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600),
                    toleranceBefore: CMTime(seconds: 0.35, preferredTimescale: 600),
                    toleranceAfter: CMTime(seconds: 0.35, preferredTimescale: 600))
        publishNowPlaying(reloadWidget: true)
    }

    func skip(to track: Track) {
        // As in next()/previous(): explicit navigation cancels a
        // queued mid-song retry for the old track.
        midSongStallTask?.cancel()
        midSongStallTask = nil
        midSongRetrying = false
        midSongBackoffPending = false
        if position > 3 {
            reportCompletion(source: "user")
        } else if let t = current {
            API.shared.markPlayed(t, msPlayed: Int(position * 1000), learnedDurationMs: currentLearnedDurationMs)
        }
        if let found = queue.firstIndex(where: { $0.id == track.id }) {
            index = found
            switchQueueContextIfNeeded(to: track)
            loadCurrent(autoplay: true)
        } else {
            queue.insert(track, at: min(index + 1, queue.count))
            index = min(index + 1, queue.count - 1)
            switchQueueContextIfNeeded(to: track)
            loadCurrent(autoplay: true)
        }
    }

    /// Up Next tap jumped to a track from a different artist than the
    /// one whose radio is driving the queue (1.17df: LUCKI's radio kept
    /// feeding Up Next after the user tapped a King Krule track inside
    /// it). The tapped track is a new context: the old artist's radio
    /// must not keep inheriting. Clear it and turn the queue into a
    /// radio queue seeded from the tapped track; loadCurrent's tail
    /// re-seeds the upcoming tracks from it. A tap on another track
    /// by the SAME artist keeps the radio running, and playlists /
    /// albums (no radioArtist) are untouched.
    private func switchQueueContextIfNeeded(to track: Track) {
        guard let radio = radioArtist,
              track.artist != "Unknown Artist",
              track.artist.lowercased() != radio.lowercased() else { return }
        radioArtist = nil
        isRadioQueue = true
        // Nil, not the tapped track: loadCurrent's tail re-seeds
        // exactly when the playing track differs from the seed,
        // and sets the seed there.
        radioSeedId = nil
    }

    /// Appends fresh tracks after the current one. Returns how many were
    /// actually added, so the endless refill knows when the server handed
    /// back nothing new (all duplicates) and must fall back instead of
    /// stopping.
    @discardableResult
    func enqueueNext(_ tracks: [Track]) -> Int {
        // Same song, different upload is the most common duplicate: radio can
        // hand back "Let You Go" after it has just played. Compare on the
        // words, not the video id, so the queue does not repeat itself.
        func key(_ track: Track) -> String {
            let raw = "\(track.title) \(track.artist)".lowercased()
            return raw.filter { $0.isLetter || $0.isNumber }
        }
        var seen = Set(queue.map(key))
        var fresh: [Track] = []
        for track in tracks where track.isPlayable {
            let k = key(track)
            if seen.contains(k) { continue }
            seen.insert(k)
            fresh.append(track)
        }
        guard !fresh.isEmpty else { return 0 }
        // A "Play next" pick sits right behind the current track:
        // radio goes after it, not in front of it, or the pick the
        // user just made would be pushed behind a fresh block of
        // radio and would not play next at all.
        var at = min(index + 1, queue.count)
        while at < queue.count, userQueuedIds.contains(queue[at].id) { at += 1 }
        queue.insert(contentsOf: fresh, at: at)
        return fresh.count
    }


    // MARK: - Crossfade

    private func cancelCrossfade() {
        guard isCrossfading else { return }
        crossfadeTask?.cancel()
        crossfadeTask = nil
        isCrossfading = false
        idlePlayer.pause()
        player.volume = Float(manualVolume ?? loudnessFactor)
    }

    private func beginCrossfade() {
        // Repeat-one never crossfades: the track must replay at its end,
        // not hand over to the next track. The tick also guards this, but
        // the fade must not be startable from anywhere with repeat-one on.
        guard !isCrossfading, crossfadeSeconds > 0, repeatMode != .one, index + 1 < queue.count else { return }
        let nextTrack = queue[index + 1]
        guard let vid = nextTrack.videoId else { return }
        // The dur-30 prefetch already resolved the next track's direct
        // URL (with the headers it needs), so use it when it is there —
        // the server proxy is slower to start and the fade would be
        // over before the next song is audible. Fall back to the proxy.
        let direct = prefetchedURLs[vid]
        let proxy = direct == nil ? API.audioURL(videoId: vid) : nil
        guard direct != nil || proxy != nil else { return }
        isCrossfading = true
        let outgoing = player
        let incoming = idlePlayer
        let fade = crossfadeSeconds
        let startVolume = manualVolume ?? loudnessFactor
        incoming.volume = 0
        // The dur-30 warm-up already put this track's item on the idle
        // player and let it buffer. Use it when it matches; only build
        // a fresh item when the queue moved on (user skipped).
        // (du/152, Claude) A prebuffered item with status == .failed is
        // not usable: fading into it swaps in an item that never loaded,
        // and a failed-at-load item posts no FailedToPlayToEndTime, so
        // neither observer fires and the UI freezes. Treat it as no
        // prebuffer.
        let usePrebuffered = prebufferedVid == vid && incoming.currentItem != nil && incoming.currentItem?.status != .failed
        if !usePrebuffered {
            if let direct {
                let asset = AVURLAsset(url: direct.url, options: ["AVURLAssetHTTPHeaderFieldsKey": direct.headers])
                let freshItem = AVPlayerItem(asset: asset)
                incoming.replaceCurrentItem(with: freshItem)
                AudioTap.attach(to: freshItem, on: incoming)
            } else if let proxy {
                let freshItem = AVPlayerItem(url: proxy)
                incoming.replaceCurrentItem(with: freshItem)
                AudioTap.attach(to: freshItem, on: incoming)
            }
            prebufferedVid = nil
        }
        crossfadeTask = Task { @MainActor in
            // A fresh item has no buffer yet. Wait for it to be ready
            // and likely to keep up (up to 4s) before playing, so it
            // does not start on a sliver, play 1s, then go mute for
            // 2-3s. A pre-buffered item is already there, so this
            // returns at once.
            if !usePrebuffered {
                let deadline = Date().addingTimeInterval(4)
                while Date() < deadline {
                    if let item = incoming.currentItem,
                       item.status == .readyToPlay,
                       item.isPlaybackLikelyToKeepUp {
                        break
                    }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    if Task.isCancelled { return }
                }
            }
            if Task.isCancelled { return }
            // (dt/150) Do NOT fade to silence on an unready incoming item.
            // If the next track still cannot keep up after the wait, abort
            // the fade: restore the outgoing volume and let the track end
            // naturally. advanceAfterEnd then loads the next track from
            // its prefetched/proxy URL. Fading anyway is what produced
            // the "faint sound fading down, then ~30s of silence".
            if !usePrebuffered,
               !(incoming.currentItem?.status == .readyToPlay && incoming.currentItem?.isPlaybackLikelyToKeepUp == true) {
                isCrossfading = false
                outgoing.volume = Float(startVolume)
                incoming.pause()
                // (du/152, Claude) If the outgoing item already reached
                // its end while we waited, the end event was swallowed
                // by the advanceAfterEnd guard above — advance now
                // instead of sitting on the finished track.
                let outDur = outgoing.currentItem?.duration.seconds ?? 0
                let outPos = outgoing.currentTime().seconds
                if outDur.isFinite, outDur > 5, outPos >= outDur - 1.5 {
                    self.advanceAfterEnd(endedTrackId: self.current?.id)
                }
                return
            }
            incoming.play()
            let steps = 20
            for i in 1...steps {
                try? await Task.sleep(nanoseconds: UInt64(fade * 1_000_000_000 / Double(steps)))
                if Task.isCancelled { break }
                let k = Double(i) / Double(steps)
                outgoing.volume = startVolume * Float(1 - k)
                incoming.volume = startVolume * Float(k)
            }
            if Task.isCancelled { return }
            self.finishCrossfade(outgoing: outgoing, incoming: incoming, nextTrack: nextTrack, startVolume: startVolume)
        }
    }

    private func finishCrossfade(outgoing: AVPlayer, incoming: AVPlayer, nextTrack: Track, startVolume: Float) {
        crossfadeTask = nil
        guard isCrossfading else { return }
        // REPEAT-ONE (1.17de): the fade was triggered before repeat-one
        // was turned on, so it must not complete the advance. Abandon it:
        // restore the outgoing player's volume, stop the incoming, and
        // return WITHOUT advancing -- the outgoing track then ends
        // naturally and advanceAfterEnd's repeat-one branch replays it.
        // (The fade's volume ramp already ran, so without the restore
        // the replay would come back quiet.)
        if repeatMode == .one {
            isCrossfading = false
            outgoing.volume = Float(startVolume)
            incoming.pause()
            player.volume = Float(startVolume)
            return
        }
        isCrossfading = false
        prebufferedVid = nil
        if let finished = current {
            API.shared.markPlayed(finished, msPlayed: Int((catalogueDuration > 5 ? catalogueDuration : duration) * 1000), learnedDurationMs: currentLearnedDurationMs)
            reportCompletion(source: "natural_end")
        }
        index += 1
        outgoing.pause()
        outgoing.volume = Float(startVolume)
        activeIsA.toggle()
        installTimeObserver()
        player.volume = Float(startVolume)
        // The next track is already playing on the new active player; only
        // the state around it needs updating, not a fresh load.
        // A learned duration is only a fallback for a missing
        // catalogue. When the server has a value and the learned one
        // disagrees by more than 5s, the learned one is stale (a longer
        // file was saved for the song) -- drop it, trust the server.
        if let vid = nextTrack.videoId, let learned = learnedDuration(for: vid),
           let ms = nextTrack.durationMs, ms > 5000,
           abs(learned - Double(ms) / 1000) > 5 {
            var dict = (UserDefaults.standard.dictionary(forKey: Self.learnedDurationsKey) as? [String: Double]) ?? [:]
            dict.removeValue(forKey: vid)
            UserDefaults.standard.set(dict, forKey: Self.learnedDurationsKey)
            catalogueDuration = Double(ms) / 1000
        } else if let vid = nextTrack.videoId, let learned = learnedDuration(for: vid) {
            catalogueDuration = learned
        } else {
            catalogueDuration = Double(nextTrack.durationMs ?? 0) / 1000
        }
        duration = catalogueDuration
        // (du/151) The incoming has been playing since the fade began,
        // so its playhead is ~fade seconds in. Resetting position to 0
        // made the bar say 0:00 while the song was already seconds in
        // (the "starts mid-song" report). Take the real playhead.
        let incomingTime = incoming.currentTime().seconds
        position = incomingTime.isFinite && incomingTime > 0
            ? min(incomingTime, catalogueDuration) : 0
        resetStallClock()
        advancingFor = nil
        prefetchedFor = nil
        isPlaying = true
        isLoading = false
        applyLoudness(for: nextTrack)
        loadArtwork(for: nextTrack)
        // Animated art is loaded once, in setCurrentItem, tied to the
        // item actually playing. Calling it here too bumped motionToken
        // twice per track, so the first Task always failed its token
        // guard and the Fluid fallback never ran.
        publishNowPlaying(reloadWidget: true)
        saveLastPlayed()
        warmPreviousTrack()
        if index + 1 < queue.count, let nid = queue[index + 1].videoId {
            ServerWarm.prepare(videoId: nid, download: true)
            // Warm up the next track's direct URL now, not only at
            // dur-30: if the user skips before then, the next song
            // starts at once instead of paying a cold resolve gap.
            if prefetchedURLs[nid] == nil {
                Task {
                    if let resolved = await OnDeviceResolver.resolve(videoId: nid, quality: self.isDataSaver ? "low" : "high") {
                        self.prefetchedURLs[nid] = (resolved.url, resolved.headers)
                    }
                }
            }
        }
    }

    /// Warm the PREVIOUS track the same way the next one is warmed
    /// (URL + server file + direct URL), so tapping Previous starts at
    /// once instead of paying a cold resolve. Called on every track
    /// load and after every crossfade. No audio pre-buffer: the one idle
    /// player belongs to the next track / crossfade.
    private func warmPreviousTrack() {
        guard index > 0,
              let pid = queue[index - 1].videoId,
              !DownloadStore.shared.isDownloaded(pid) else { return }
        // The proxy URL, stored at once: a URL costs no data, so this
        // is not gated by data saver, and loadCurrent starts from it
        // with no on-device resolve gap.
        if prefetchedURLs[pid] == nil,
           let proxy = API.audioURL(videoId: pid, quality: isDataSaver ? "low" : "high") {
            prefetchedURLs[pid] = (proxy, [:])
        }
        // Warm the server file now, so the proxy is hot when Previous
        // is tapped instead of cold-resolving then.
        ServerWarm.prepare(videoId: pid, download: true)
        // Resolve the direct URL in the background (a URL only, no
        // audio bytes), so a tap can start from it at once.
        Task {
            if let resolved = await OnDeviceResolver.resolve(videoId: pid, quality: self.isDataSaver ? "low" : "high") {
                guard self.index > 0, self.queue[self.index - 1].videoId == pid else { return }
                self.prefetchedURLs[pid] = (resolved.url, resolved.headers)
            }
        }
    }

    /// Load the current track. `preferProxy` skips the on-device
    /// YouTube resolve and plays the server proxy URL straight away --
    /// the server already has the audio cached from the last play, so
    /// a reopened app resumes immediately instead of waiting on a
    /// slow 3G resolve.
    private func loadCurrent(autoplay: Bool, preferProxy: Bool = false) {
        cancelCrossfade()
        // DESYNC FIX: stop the old audio the moment a new track is chosen.
        // The async resolve Task below guards on `timeControlStatus !=
        // .playing` (so a late resolve never overrides a proxy that already
        // started). While the old song is still playing that guard is
        // false, so the new track's setCurrentItem never ran -- the UI
        // showed the new song while the old audio kept playing. Pausing
        // both players up front makes the guard pass and the old song stop.
        player.pause()
        idlePlayer.pause()
        // LOCKSCREEN ART: drop the previous track's cover and animation
        // now, so the lock screen never shows the wrong song's sleeve
        // under the new title while the new cover loads on 3G. The new
        // cover replaces it when loadArtwork finishes.
        lastArtwork = nil
        if #available(iOS 26.0, *) { clearStaleAnimatedArtwork() }
        guard let track = current else { return }
        // Day 1 build 2: prefer a remembered winning upload. When an
        // alternate copy won for this track before, go straight to it
        // instead of re-trying the dead primary and failing first.
        guard let videoId = winningUploads[track.id] ?? track.videoId else {
            // A track with no audio id can never play: move on instead of
            // sitting silent on it, exactly like the web's next() does.
            Task { @MainActor in self.advancePastUnplayable() }
            return
        }
        // A downloaded track plays from disk: no CDN, no resolve, no
        // network. (1.17ds) The stream cache counts too: a song
        // streamed recently plays from its cached file. Lookup is by
        // track first (a download/stream cached under an older video id
        // still counts when the catalogue swapped the id), then by
        // video id.
        let localFile = DownloadStore.shared.localURL(for: track)
            ?? StreamCache.shared.localURL(for: track)
        let serverURL = localFile == nil ? API.audioURL(videoId: videoId, quality: isDataSaver ? "low" : "high") : nil
        guard localFile != nil || serverURL != nil else {
            // No playable URL can be built for this track at all: move on
            // instead of sitting silent on it (same as the no-videoId
            // guard above). API.audioURL only returns nil if the URL
            // itself cannot be built, so this is defensive -- but a bare
            // return here used to leave the player at isLoading with no
            // item and no audio.
            Task { @MainActor in self.advancePastUnplayable() }
            return
        }
        if retryTrackId != track.id {
            retryTrackId = track.id
            retryCount = 0
            pendingResumeAt = nil
            pendingSeek = nil
            // A new track starts its own stall history: retries
            // queued for the old track must never fire into this
            // one, and the old track's attempts do not count here.
            midSongRetryCount = 0
            midSongStallPosition = 0
            midSongRetrying = false
            midSongBackoffPending = false
            midSongStallTask?.cancel()
            midSongStallTask = nil
        }
        lastError = nil
        advancingFor = nil
        completionReportedFor = nil
        isLoading = true
        // A reload of the current track (failure retry, resume after a
        // failure) keeps the known duration and position displayed while
        // the fresh URL loads -- resetting them to 0:00 here was the
        // pause/resume bug. Only a genuine new track resets them.
        // (Launch restores set pendingRestorePosition; failure retries
        // set pendingResumeAt; a new track sets neither --
        // pendingResumeAt is nilled in the retryTrackId block above for
        // a new track id.)
        let keepPosition = position
        let keepDuration = duration
        let keepCatalogueDuration = catalogueDuration
        position = 0
        resetStallClock()
        if let vid = track.videoId, let learned = learnedDuration(for: vid) {
            // A learned duration that disagrees with the server's track
            // duration by more than 5s is stale (e.g. Nokia learned 2:14,
            // server says 242s) and would cap the display via min(). The
            // server value is the authority: drop the stale entry.
            if let ms = track.durationMs, ms > 5000, abs(learned - Double(ms) / 1000) > 5 {
                var dict = (UserDefaults.standard.dictionary(forKey: Self.learnedDurationsKey) as? [String: Double]) ?? [:]
                dict.removeValue(forKey: vid)
                UserDefaults.standard.set(dict, forKey: Self.learnedDurationsKey)
                duration = Double(ms) / 1000
            } else {
                duration = learned
            }
        } else {
            duration = Double(track.durationMs ?? 0) / 1000
        }
        catalogueDuration = duration
        if pendingRestorePosition != nil || pendingResumeAt != nil {
            position = keepPosition
            duration = keepDuration
            catalogueDuration = keepCatalogueDuration
        }
        loudnessFactor = 1
        fadeTask?.cancel(); fadeTask = nil
        player.volume = 1
        // The item needs a URL. A downloaded file plays at once. Otherwise
        // resolve on the phone first (SimpMusic-style: the link belongs to
        // the phone, so Google accepts it) and fall back to the server
        // proxy when the on-device resolve fails.
        // (1.17ds) Stream cache: fetch the proxy file in the
        // background while this track plays, so the next play is local.
        // Fire and forget -- playback never waits on it, and a failed
        // fetch just means the next play streams again.
        // Day 1: when phone-first is on, the phone is the resolver
        // and the server proxy is only a fallback -- downloading the
        // proxy file in the background burns server bandwidth and can
        // stall behind the bot wave. Only pre-cache via the proxy
        // when the proxy is the primary route.
        if !PlaybackRoute.phoneFirst, localFile == nil, let serverURL {
            Task { await StreamCache.shared.store(track: track, sourceURL: serverURL) }
        }
        if let localFile {
            setCurrentItem(url: localFile, track: track, autoplay: autoplay)
        } else {
            let quality = isDataSaver ? "low" : "high"
            let fallback = serverURL
            let trackId = track.id
            // Reopen from the cached playable URL: the proxy URL saved
            // to disk when this track started (saveLastPlayed), so a
            // force-close/reopen plays it at once with no re-resolve
            // and no on-device resolve task is even started. A dead
            // cached URL (stale token) fails fast; the watchdog below
            // falls back to the proxy instead of stalling.
            // Day 1: a saved direct URL with <60 min left is dead
            // on arrival (the Flo Milli symptom). A proxy URL has no
            // expire param and is always reusable.
            if let cachedURL = cachedPlayURL, cachedPlayVideoId == videoId,
               Self.urlHasFreshExpiry(cachedURL) {
                cachedPlayURL = nil
                cachedPlayVideoId = nil
                setCurrentItem(url: cachedURL, track: track, autoplay: autoplay)
                if let fallback = serverURL {
                    Task { @MainActor in
                        let deadline = Date().addingTimeInterval(6)
                        while Date() < deadline {
                            if self.current?.id != trackId { return }
                            if let item = self.player.currentItem, item.status == .failed { break }
                            if self.player.timeControlStatus == .playing { return }
                            try? await Task.sleep(nanoseconds: 500_000_000)
                        }
                        guard autoplay,
                              self.current?.id == trackId,
                              self.player.timeControlStatus != .playing else { return }
                        self.setCurrentItem(url: fallback, track: track, autoplay: autoplay)
                    }
                }
            } else if preferProxy, let proxy = serverURL {
                setCurrentItem(url: proxy, track: track, autoplay: autoplay)
            } else if let cached = prefetchedURLs[videoId], Self.urlHasFreshExpiry(cached.url) {
                // A URL resolved ahead of time (dur-30 prefetch) starts at
                // once -- no on-device resolve gap between tracks.
                prefetchedURLs.removeValue(forKey: videoId)
                setCurrentItem(url: cached.url, track: track, autoplay: autoplay, headers: cached.headers)
            } else {
                // PROXY-FIRST (1.17de): the server proxy URL is ready at
                // once (first byte ~2s even cold) while the on-device
                // resolve takes 30-90s on 3G (session 15s + player 30s,
                // x2 attempts). Waiting on the resolve first is what made
                // every cold track sit silent. Play the proxy NOW; the
                // resolve runs in the background and fills prefetchedURLs,
                // so a retry (or Previous) can start from the direct URL
                // at once. A late resolve never overrides a proxy that is
                // already playing (the guard below).
                if PlaybackRoute.phoneFirst {
                    startPhoneFirst(videoId: videoId, track: track, quality: quality,
                                    autoplay: autoplay, proxy: serverURL)
                } else {
                if let proxy = serverURL {
                    setCurrentItem(url: proxy, track: track, autoplay: autoplay)
                }
                Task { @MainActor in
                    if let direct = await OnDeviceResolver.resolve(videoId: videoId, quality: quality) {
                        guard self.current?.id == trackId else { return }
                        self.prefetchedURLs[videoId] = (direct.url, direct.headers)
                        // The proxy item failed outright (or there is no
                        // item at all) and the direct URL is now in hand:
                        // swap it in instead of waiting for the failure
                        // path to re-resolve from scratch.
                        if (self.player.currentItem == nil || self.player.currentItem?.status == .failed),
                           self.player.timeControlStatus != .playing, !self.userStopped {
                            self.setCurrentItem(url: direct.url, track: track, autoplay: autoplay, headers: direct.headers)
                        }
                    }
                }
                }
                // STUCK-TRACK WATCHDOG (1.17de): if this track has not
                // started playing 20s after loadCurrent, the item is
                // wedged (a dead URL that never becomes ready or
                // failed). The old watchdog guarded on isLoading, and
                // handleFailure sets isLoading = false -- so one failure
                // disabled the timeout and the player sat silent forever.
                // This one fires on "nothing playing" only: still this
                // track, not playing, not stopped by the user, position
                // still ~0. It swaps in the direct URL when the resolve
                // landed, else installs a fresh proxy item (a wedged item
                // never recovers on its own). If that also stalls, the
                // tick's stall detector routes through handleFailure,
                // which now advances the queue instead of stopping on
                // the same song.
                if let fallbackURL = fallback {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 20_000_000_000)
                        guard self.current?.id == trackId,
                              self.player.timeControlStatus != .playing,
                              !self.userStopped,
                              self.position <= 0.5 else { return }
                        if let direct = self.prefetchedURLs[videoId] {
                            self.prefetchedURLs.removeValue(forKey: videoId)
                            self.setCurrentItem(url: direct.url, track: track, autoplay: autoplay, headers: direct.headers)
                        } else {
                            self.setCurrentItem(url: fallbackURL, track: track, autoplay: autoplay)
                        }
                    }
                }
            }
        }
        applyLoudness(for: track)
        installTimeObserver()
        // The lock screen is filled in before the first byte arrives, so it is
        // never holding the previous song's sleeve under the new title.
        // Do NOT clear the animated artwork here: the new animated artwork
        // replaces it when it is ready, and clearing it first leaves the
        // lock screen with no animation for this track.
        publishNowPlaying(reloadWidget: true)
        loadArtwork(for: track)
        // Day 1 motion speed: the animated-art fetch used to start
        // only after the song was playing (the PLAY FIRST task below),
        // so on an 11s resolve the video download began ~12s in and
        // the server convert + download often outran a 2-3 min track
        // ("the video doesn't get fetched before the track ends").
        // Start it the moment the track loads, in parallel with the
        // audio resolve: the /motion-art lookup also triggers the
        // server's mp4 pre-warm, so the convert is already running
        // while the audio loads. The fetch is token-guarded, so a
        // track change abandons it.
        loadAnimatedArtwork(for: track)
        // PLAY FIRST. Everything below used to start in the same instant
        // as the song itself, on a one-core server that is also resolving
        // this track: three prepare() downloads, two warm-ups, a radio
        // top-up, lyrics and the animated-art download all competed with
        // the first byte. They now wait until this song is really playing
        // (or 45 s pass), then run -- and only ONE track ahead is
        // prepared, because a second cold download is a second yt-dlp.
        let startedId = track.id
        let startedVideoId = track.videoId
        let startedIndex = index
        Task { @MainActor [weak self] in
            guard let self else { return }
            var waited = 0.0
            while waited < 45 {
                if self.current?.id != startedId { return }
                if !autoplay { if waited >= 3 { break } }
                else if self.player.timeControlStatus == .playing, self.position > 1.0 { break }
                try? await Task.sleep(nanoseconds: 500_000_000)
                waited += 0.5
            }
            guard self.current?.id == startedId else { return }
            if autoplay, self.player.timeControlStatus != .playing { return }
            // (Day 1) loadAnimatedArtwork now starts in loadCurrent, so
            // the motion fetch is already running by the time this task
            // fires. Calling it again here would bump motionToken and
            // restart the fetch from scratch.
            ShareCenter.shared.prefetchLyrics(track: track)
            if startedIndex + 1 < self.queue.count,
               let nextId = self.queue[startedIndex + 1].videoId,
               !DownloadStore.shared.isDownloaded(nextId) {
                ServerWarm.prepare(videoId: nextId, download: true)
            }
            self.warmNextTrack()
            self.warmPreviousTrack()
            // Day 1 motion speed: fetch the NEXT track's motion
            // payload now. The /motion-art call triggers the server's
            // mp4 pre-warm, so the next track's video is already
            // converting (or done) before it starts playing -- instead
            // of starting from zero when the song changes. This only
            // fetches the payload (a light call); the video itself is
            // downloaded by loadAnimatedArtwork when the track loads.
            if startedIndex + 1 < self.queue.count {
                self.prewarmMotion(for: self.queue[startedIndex + 1])
            }
            if self.index + 1 >= self.queue.count, let seed = startedVideoId {
                self.topUpRadio(seed: seed)
            }
        }
        if !autoplay {
            // Load it paused: don't play, and don't buffer it --
            // loadNext() does the buffering when the track starts.
            // userStopped here is load-bearing: it stops the 350ms
            // re-arm below from resurrecting isLoading, and stops the
            // interruption handler from auto-playing a restored-but-
            // paused song.
            userStopped = true
            isPlaying = false
            isLoading = false
        }
        // A cold track is a server-side yt-dlp resolve, so surface the wait
        // instead of pretending playback started.
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard let self else { return }
            if !self.userStopped, self.player.timeControlStatus != .playing { self.isLoading = true }
        }
        saveLastPlayed()
        // The Home Screen menu names the song that is playing now.
        Task { @MainActor in ShortcutCenter.update() }
        // Radio queue: each song starts its own algorithm. When the track
        // that just started is not the one the queue was seeded from,
        // replace what is coming next with fresh recommendations from
        // THIS song. Playlists, albums and artist radio are untouched.
        if isRadioQueue, let track = current, track.id != radioSeedId,
           let videoId = track.videoId {
            radioSeedId = track.id
            reseedRadio(from: videoId)
        }
    }

    /// PHONE FIRST (1.17dr, SimpMusic's method). Resolve the stream URL on
    /// this phone and play it; the server proxy is only the fallback.
    /// - the proxy is NOT started alongside (that is what had the VPS
    ///   resolving every track from YouTube, which YouTube then blocks),
    ///   except as a safety net when the phone has produced nothing in 10 s;
    /// - a direct item that fails or never starts within 14 s drops to the
    ///   proxy, and the reason (HTTP status) is written to Settings >
    ///   Playback route, so the next phone report can be read exactly.
    private func startPhoneFirst(videoId: String, track: Track, quality: String,
                                 autoplay: Bool, proxy: URL?) {
        PlaybackDiag.bump("phone-first-start")
        final class Flag { var installed = false }
        let flag = Flag()
        if let proxy {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard let self, self.current?.id == track.id, !flag.installed, !self.userStopped else { return }
                flag.installed = true
                PlaybackDiag.note("phone slow (10 s): proxy started as safety net")
                self.setCurrentItem(url: proxy, track: track, autoplay: autoplay)
            }
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let direct = await OnDeviceResolver.resolve(videoId: videoId, quality: quality)
            guard self.current?.id == track.id else { return }
            if let direct {
                if flag.installed, self.player.timeControlStatus == .playing {
                    // The proxy already plays: keep it, remember the direct URL.
                    self.prefetchedURLs[videoId] = (direct.url, direct.headers)
                    return
                }
                flag.installed = true
                self.setCurrentItem(url: direct.url, track: track, autoplay: autoplay, headers: direct.headers)
                self.watchDirect(track: track, autoplay: autoplay, proxy: proxy)
            } else if let proxy, !flag.installed {
                flag.installed = true
                PlaybackDiag.bump("resolve-failed-use-proxy")
                self.setCurrentItem(url: proxy, track: track, autoplay: autoplay)
            } else if proxy == nil, !YouTubeAuth.shared.isSignedIn {
                // Nothing can play at all (no direct URL, no proxy):
                // suggest the YouTube sign-in. Only when signed out --
                // a signed-in account that still fails gets the proxy
                // path, not a prompt.
                self.youTubeSignInSuggested = true
            }
        }
    }

    /// Watches a direct (phone-resolved) item. Playing within 14 s: counted
    /// as a success. Failed or silent: record why, then use the proxy.
    private func watchDirect(track: Track, autoplay: Bool, proxy: URL?) {
        guard autoplay else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let deadline = Date().addingTimeInterval(14)
            while Date() < deadline {
                if self.current?.id != track.id { return }
                if self.player.timeControlStatus == .playing, self.position > 0.5 {
                    PlaybackDiag.bump("direct-ok")
                    PlaybackDiag.note("direct URL is playing")
                    return
                }
                if let item = self.player.currentItem, item.status == .failed { break }
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
            guard self.current?.id == track.id, !self.userStopped,
                  self.player.timeControlStatus != .playing else { return }
            let item = self.player.currentItem
            let code = item?.errorLog()?.events.last?.errorStatusCode ?? 0
            PlaybackDiag.bump("direct-fail")
            PlaybackDiag.note("direct URL did not play: HTTP \(code) \(item?.error?.localizedDescription ?? "no player error")")
            if let proxy { self.setCurrentItem(url: proxy, track: track, autoplay: autoplay) }
        }
    }

    /// Warm the next track on the idle player at track start
    /// (1.17de), so beginCrossfade finds a pre-buffered item.
    /// Extracted from loadCurrent so reseedRadio can re-warm after
    /// it replaces the tail: the warm-up runs before the reseed,
    /// so without this the warmed item was for a track that is no
    /// longer next (the user's "warm-up doesn't work").
    private func warmNextTrack() {
        // Buffer the next track NOW, when this song starts -- not 30s
        // before it ends. The user asked why it waited until before the
        // end: the next track should start buffering the moment the
        // current one starts playing, and keep doing that for every
        // track, so it has the whole song to buffer instead of 30s.
        // The dur-30 warm-up stays as a fallback for a queue that was
        // topped up late.
        if index + 1 < queue.count,
           let nid = queue[index + 1].videoId,
           !DownloadStore.shared.isDownloaded(nid) {
            // The next track's warm URL, stored at once. A URL costs no
            // data, so this is not gated by data saver; the audio
            // buffering below still is. Without this, the next track only
            // got a URL after the slow on-device resolve finished, which
            // on 3G often never landed before the song ended.
            if prefetchedURLs[nid] == nil,
               let proxy = API.audioURL(videoId: nid, quality: isDataSaver ? "low" : "high") {
                prefetchedURLs[nid] = (proxy, [:])
            }
            // (dt/150) The direct-URL resolve is a URL only — no audio
            // bytes — so it runs even with Data saver ON. Without it the
            // next track had no direct URL by track end whenever Data
            // saver was on, and the crossfade fell back to a cold proxy
            // that took ~30s to start. Only the audio pre-buffer below
            // stays gated on Low Data / data saver.
            Task {
                if let resolved = await OnDeviceResolver.resolve(videoId: nid, quality: self.isDataSaver ? "low" : "high") {
                    self.prefetchedURLs[nid] = (resolved.url, resolved.headers)
                    // (1.17do) Do NOT swap the idle item to the
                    // direct URL: the proxy item is already
                    // buffering, and replacing it discards those
                    // bytes and downloads the track a second time
                    // from Google. The direct URL stays in
                    // prefetchedURLs for loadCurrent /
                    // beginCrossfade to use if the proxy item fails;
                    // beginCrossfade reuses the buffered proxy item.
                }
            }
            // WARM-UP AT TRACK START (1.17de): put the next track's
            // item on the idle player NOW, from the proxy URL, instead of
            // waiting for the on-device resolve (which on 3G often never
            // landed before the song ended). The proxy URL is ready at
            // once, so beginCrossfade finds a pre-buffered item
            // (prebufferedVid == vid) and starts it with no 4s wait.
            // (dt/150 fix) NOT gated on Data saver: crossfade needs the
            // next track buffered to work at all, and Spotify is instant
            // with Data saver on for the same reason. Data saver still
            // saves data — the stream is the low-quality (96k) one when
            // it is on — but the next track is always ready. Only the
            // immediate next track is buffered, and it is about to play
            // anyway, so the data is not wasted.
            if prebufferedVid != nid, !isCrossfading,
               let proxyURL = API.audioURL(videoId: nid, quality: isDataSaver ? "low" : "high") {
                idlePlayer.volume = 0
                let warmItem = AVPlayerItem(url: proxyURL)
                idlePlayer.replaceCurrentItem(with: warmItem)
                AudioTap.attach(to: warmItem, on: idlePlayer)
                prebufferedVid = nid
            }
        }
    }

    /// Fetch fresh radio/flow from the track that just started and make
    /// it the upcoming queue. The track playing now and anything already
    /// played are kept out.
    private func reseedRadio(from videoId: String) {
        guard claimExtending() else { return }
        Task { [weak self] in
            defer { self?.releaseExtending() }
            guard let self else { return }
            let played = Set(self.queue.prefix(self.index + 1).map { $0.id })
            var fresh: [Track] = []
            if self.flowMixOn,
               let flow = await self.retryOnce({
                   try await API.shared.flow(seedVideoId: videoId,
                                             userId: Session.shared.userId)
               }),
               !flow.isEmpty {
                self.isAutomixing = true
                fresh = flow
            } else if let radio = await self.retryOnce({
                try await API.shared.radio(seedVideoId: videoId,
                                           userId: Session.shared.userId)
            }) {
                fresh = radio
            } else if let artist = self.current?.artist,
                      let radio = await self.retryOnce({
                          try await API.shared.artistRadio(
                              artist: artist, userId: Session.shared.userId)
                      }) {
                // Last resort: a fresh fetch for the track playing
                // now, instead of keeping the stale queue in place.
                fresh = radio
            }
            guard !fresh.isEmpty else { return }
            let currentId = self.current?.id
            // (1.17dn) The existing upcoming queue is kept EXACTLY
            // as it is -- every track, in order, not just the user's
            // own picks. Adding a song must only insert that song; the
            // old reseed wiped every non-pick upcoming track and
            // replaced it with fresh radio, so the Up Next list the user
            // was looking at changed under them (and an in-flight reseed
            // landing right after an add read as the add changing the
            // queue). Fresh recommendations are appended only to fill
            // the upcoming list up to 30, deduped against what is
            // already there, so the queue stays endless and still
            // follows the current song as the old tail plays out.
            self.userQueuedIds.formIntersection(self.queue.map { $0.id })
            let kept = Array(self.queue.dropFirst(self.index + 1))
            let keptIds = Set(kept.map { $0.id })
            func key(_ track: Track) -> String {
                let raw = "\(track.title) \(track.artist)".lowercased()
                return raw.filter { $0.isLetter || $0.isNumber }
            }
            let keptKeys = Set(kept.map(key))
            let upcoming = fresh.filter { $0.id != currentId && !played.contains($0.id) && !keptIds.contains($0.id) && !keptKeys.contains(key($0)) }
            guard !upcoming.isEmpty || !kept.isEmpty else { return }
            // Keep everything up to and including the track playing now,
            // then the existing upcoming list untouched, then fresh
            // radio only to fill up to 30 upcoming.
            // (du/151) ARTIST CAP: radio used to fill 27-30/30 with one
            // seed artist. Cap each artist to 3 in the upcoming list
            // (counting the kept upcoming too), so the queue actually
            // diversifies instead of repeating one artist.
            let want = max(0, 30 - kept.count)
            var artistCounts: [String: Int] = [:]
            for t in kept { artistCounts[t.artist.lowercased(), default: 0] += 1 }
            var picked: [Track] = []
            for t in upcoming {
                if picked.count >= want { break }
                let a = t.artist.lowercased()
                if artistCounts[a, default: 0] >= 3 { continue }
                artistCounts[a, default: 0] += 1
                picked.append(t)
            }
            self.queue = Array(self.queue.prefix(self.index + 1)) + kept + picked
            // The warm-up ran before this reseed, for a next track that
            // may no longer be next: re-warm for the actual next track.
            self.warmNextTrack()
        }
    }

    /// Sets the AVPlayerItem for the current track and starts it when asked.
    /// Called synchronously for a downloaded file, and from the resolve Task
    /// for a remote URL (on-device direct link, else the server proxy).
    private func setCurrentItem(url: URL, track: Track, autoplay: Bool, headers: [String: String]? = nil) {
        // A track is playing now: the sign-in suggestion is spent.
        youTubeSignInSuggested = false
        let item: AVPlayerItem
        if let headers {
            // The URL was resolved on the phone by the ANDROID_VR client.
            // googlevideo checks the User-Agent / Origin / Referer against
            // that client; a bare URL makes AVPlayer send Apple's default
            // UA and Google can 403 the stream. Inject them on the asset.
            let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
            item = AVPlayerItem(asset: asset)
        } else {
            item = AVPlayerItem(url: url)
        }
        // The web starts the next song as soon as it can play; waiting for
        // 10s of buffer first is the silence gap between tracks.
        item.preferredForwardBufferDuration = 10
        // Pitch-preserving speed, and the visualizer tap on every item.
        item.audioTimePitchAlgorithm = .timeDomain
        // Audio effects (Sing / reverb / crossfeed) plus the visualizer
        // levels run through ONE combined MTAudioProcessingTap on the
        // item's audio mix (AudioTap). One tap only: an item has a single
        // audioMix, so the old two installers overwrote each other and
        // the effects tap never ran. Installed ALWAYS, even with no
        // effect on -- the visualizer needs it on every track.
        AudioTap.attach(to: item, on: player)
        player.defaultRate = Float(playbackRate)
        player.volume = 1
        player.replaceCurrentItem(with: item)
        // REPEAT-ONE FIX (1.17de): skippedTrackId is sticky -- next() /
        // previous() set it and only advanceAfterEnd's repeat-one branch
        // cleared it (while also returning without replaying), so once
        // the user skipped even once in a session, EVERY later track end
        // with repeat-one on hit that guard and the track sat stuck at
        // its end (Limerence 5:29/5:29, pause icon, no audio). Clear it
        // here, the moment the new item IS the player's currentItem: any
        // stale end notification from the old item is already filtered by
        // the end observer's identity check (item === player.currentItem),
        // so the flag is no longer needed -- and clearing it here keeps it
        // scoped to exactly the window it guards (between the skip and
        // the new item installing). Do NOT clear it in loadCurrent: the
        // old item is still current while the new one resolves, and a
        // stale end then would replay the old track.
        skippedTrackId = nil
        // Resume where the last session left off, now that the item is
        // in the player and its duration is known.
        if let pending = pendingRestorePosition {
            pendingRestorePosition = nil
            let d = item.duration.seconds
            if pending > 1, d.isFinite, pending < d - 2 {
                player.seek(to: CMTime(seconds: pending, preferredTimescale: 600))
                position = pending
            }
        }
        observe(item)
        if autoplay {
            userStopped = false
            resumeAfterInterruption = false
            activateSession()
            player.play()
            // Do not claim playing until AVPlayer actually is -- but
            // do not clear the old state either: the instant the new
            // item is installed timeControlStatus is not .playing yet
            // (buffering), and forcing isPlaying=false here, together
            // with the .readyToPlay handler clearing isLoading, left
            // both flags false while the song was still loading, so
            // the play button fell back to the triangle. Keep
            // isLoading true until the player really is playing; the
            // time observer flips isPlaying on then.
            if player.timeControlStatus == .playing { isPlaying = true }
            isLoading = player.timeControlStatus != .playing
        }
    }

    // MARK: - Last played (the mini player keeps the song that was there
    // before the app closed, like the web bar does on reload)
    private static let savedQueueKey = "themis.savedQueue"
    private static let savedUserQueuedKey = "themis.savedUserQueued"
    private static let savedIndexKey = "themis.savedIndex"
    private static let savedPositionKey = "themis.savedPosition"
    /// The playable proxy URL for the last track, saved with the queue:
    /// the in-memory prefetchedURLs is lost on a force-close, so without
    /// this the reopened app re-resolves the song (4-6s on 3G). The proxy
    /// URL carries the session token, so it plays at once with no resolve
    /// and no token lookup at launch.
    private static let savedPlayURLKey = "themis.savedPlayURL"
    private static let savedPlayVideoIdKey = "themis.savedPlayVideoId"
    /// Day 1: googlevideo URLs carry an `expire` unix timestamp and
    /// die hours after they are minted. A saved URL is only reusable
    /// when 60+ minutes remain; a proxy URL (no expire param) is
    /// always reusable. Returns false for a stale direct URL.
    nonisolated static func urlHasFreshExpiry(_ url: URL, minMinutes: Double = 60) -> Bool {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let raw = comps.queryItems?.first(where: { $0.name == "expire" })?.value,
              let exp = Double(raw) else { return true }
        return Date(timeIntervalSince1970: exp).timeIntervalSinceNow > minMinutes * 60
    }

    /// A cached playable URL waiting to be used by the next loadCurrent.
    /// Set only by restoreLastPlayed, consumed (cleared) by the first
    /// loadCurrent whose video id matches it.
    private var cachedPlayURL: URL?
    private var cachedPlayVideoId: String?
    /// A position saved from the last session, waiting for the item to
    /// load before it can be sought to. Applied in setCurrentItem.
    private var pendingRestorePosition: Double?
    /// Day 1: a seek issued while the item is still loading is lost
    /// (AVPlayer drops it; the UI jumps but the playhead stays at
    /// 0:00). Hold it here and apply it when the item becomes
    /// readyToPlay (see observe's readyToPlay handler). Cleared on a
    /// track change, so a stale seek never lands in the wrong song.
    private var pendingSeek: Double?

    private func saveLastPlayed() {
        guard !queue.isEmpty, let data = try? JSONEncoder().encode(queue) else { return }
        let d = UserDefaults.standard
        d.set(data, forKey: Self.savedQueueKey)
        d.set(Array(userQueuedIds), forKey: Self.savedUserQueuedKey)
        d.set(index, forKey: Self.savedIndexKey)
        d.set(position, forKey: Self.savedPositionKey)
        // The playable URL for this track, so a reopened app resumes
        // from it instead of re-resolving. The tick calls this every
        // 2s and the track-change/background paths call it too, so the
        // URL is always the one for the song now playing. Only when the
        // session token exists: audioURL without a token builds a
        // token-less URL the server 401s, and that would be worse than
        // re-resolving.
        if let vid = current?.videoId, API.sessionToken() != nil,
           let url = API.audioURL(videoId: vid, quality: isDataSaver ? "low" : "high") {
            d.set(url.absoluteString, forKey: Self.savedPlayURLKey)
            d.set(vid, forKey: Self.savedPlayVideoIdKey)
        }
    }

    /// Restore the last-played track on launch (1.17dc). The queue +
    /// position were saved on background/exit; loadCurrent's cached-URL
    /// path makes the track start instantly with no re-resolve.
    /// autoplay defaults to false: the app opening on its own must NOT
    /// start playing -- the song is loaded and paused, ready to play
    /// instantly when the user presses play. Only an explicit user
    /// action (the lockscreen resume widget) passes autoplay: true.
    private func restoreLastPlayed(autoplay: Bool = false) {
        guard API.sessionToken() != nil,
              let data = UserDefaults.standard.data(forKey: Self.savedQueueKey),
              let saved = try? JSONDecoder().decode([Track].self, from: data),
              !saved.isEmpty else { return }
        queue = saved
        // Picks queued in the last session are picks still: restore
        // them (intersected with the restored queue) so the first
        // reseed after relaunch keeps them instead of wiping them.
        userQueuedIds = Set(UserDefaults.standard.stringArray(forKey: Self.savedUserQueuedKey) ?? []).intersection(saved.map { $0.id })
        index = min(UserDefaults.standard.integer(forKey: Self.savedIndexKey), saved.count - 1)
        let savedPosition = UserDefaults.standard.double(forKey: Self.savedPositionKey)
        // Show the song with its duration at once: the mini player and
        // the full player read these before any stream item exists, so
        // set them from the saved track now instead of waiting for
        // loadCurrent (which bails without a session token and would
        // leave 0:00 and an empty progress bar).
        if queue.indices.contains(index) {
            let track = queue[index]
            if let ms = track.durationMs, ms > 5000 {
                duration = Double(ms) / 1000
            } else if let vid = track.videoId, let learned = learnedDuration(for: vid) {
                duration = learned
            }
            if duration > 1 {
                catalogueDuration = duration
            }
        }
        position = savedPosition
        // Do not seek here: duration is still 0 (the item has not
        // loaded), so the old guard never fired and playback always
        // restarted from 0:00. Stash it; setCurrentItem seeks once the
        // item is in the player and the duration is real.
        if savedPosition > 1 {
            pendingRestorePosition = savedPosition
        }
        // Resume from the cached playable URL: the proxy URL saved to
        // disk when this track started, so the reopened app plays it at
        // once with no re-resolve. Only when it belongs to this exact
        // track; anything else falls through to the proxy fast path.
        if let vid = queue[index].videoId,
           UserDefaults.standard.string(forKey: Self.savedPlayVideoIdKey) == vid,
           let urlString = UserDefaults.standard.string(forKey: Self.savedPlayURLKey),
           let url = URL(string: urlString),
           Self.urlHasFreshExpiry(url) {
            cachedPlayURL = url
            cachedPlayVideoId = vid
        }
        // Day 1: when phone-first is on, the phone resolves the audio
        // itself -- warming the server's cache is a wasted download
        // behind the bot wave. Only warm when the proxy is primary.
        if !PlaybackRoute.phoneFirst, let vid = queue[index].videoId {
            ServerWarm.prepare(videoId: vid, download: true)
        }
        // Paused unless the caller explicitly asked to play (widget
        // resume): the cached URL still makes play instant when the
        // user presses play.
        loadCurrent(autoplay: autoplay, preferProxy: true)
        publishNowPlaying(reloadWidget: true)
    }

    func setVolume(_ value: Double) {
        manualVolume = Float(max(0, min(1, value)))
        loudnessFactor = manualVolume ?? 1
        player.volume = loudnessFactor
    }

    var volume: Double { Double(player.volume) }

    func moveQueue(from source: IndexSet, to destination: Int) {
        var items = queue
        let moving = source.map { items[$0] }
        for i in source.sorted(by: >) { items.remove(at: i) }
        let dest = max(0, min(destination, items.count))
        items.insert(contentsOf: moving, at: dest)
        queue = items
        if let cur = current, let found = queue.firstIndex(where: { $0.id == cur.id }) { index = found }
        saveLastPlayed()
        publishNowPlaying()
    }

    func removeFromQueue(at offsets: IndexSet) {
        let cur = current
        for i in offsets.sorted(by: >) where queue.indices.contains(i) { queue.remove(at: i) }
        userQueuedIds.formIntersection(queue.map { $0.id })
        if let cur, let found = queue.firstIndex(where: { $0.id == cur.id }) { index = found }
        else if !queue.isEmpty { index = min(index, queue.count - 1) }
        saveLastPlayed()
        publishNowPlaying()
    }

    // MARK: - Sleep timer

    var sleepRemaining: TimeInterval? {
        guard let sleepUntil else { return nil }
        return max(0, sleepUntil.timeIntervalSinceNow)
    }

    func sleep(minutes: Int) {
        cancelSleep()
        sleepAtTrackEnd = false
        sleepUntil = Date().addingTimeInterval(TimeInterval(minutes * 60))
        startSleepCountdown()
    }

    func sleepAtEndOfTrack() {
        cancelSleep()
        sleepUntil = nil
        sleepAtTrackEnd = true
        publishNowPlaying()
    }

    func cancelSleep() {
        sleepTask?.cancel()
        sleepTask = nil
        sleepUntil = nil
        sleepAtTrackEnd = false
    }

    private func startSleepCountdown() {
        sleepTask?.cancel()
        sleepTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                if let until = self.sleepUntil, until.timeIntervalSinceNow <= 0 {
                    self.fadeOutAndPause()
                    return
                }
            }
        }
    }

    /// Bumped on every sleep-timer fade start, so a fading Task that
    /// finishes late can only clear fadeTask when it is still the
    /// current fade. Without this the tick's volume restore (which
    /// requires fadeTask == nil) stayed disabled forever after one
    /// sleep-timer fade, and a track left at volume 0 by an
    /// interrupted fade never came back -- "stays mute".
    private var fadeGeneration = 0

    private func fadeOutAndPause() {
        let startVolume = player.volume
        fadeTask?.cancel()
        fadeGeneration += 1
        let generation = fadeGeneration
        fadeTask = Task { [weak self] in
            defer {
                // The fade is over (finished, cancelled or stopped
                // early): clear the flag, but only when this Task is
                // still the current fade -- a newer fade must not be
                // wiped by an older Task finishing late.
                if self?.fadeGeneration == generation { self?.fadeTask = nil }
            }
            for step in 1...8 {
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard let self, !Task.isCancelled else { self?.player.volume = startVolume; return }
                guard !self.userStopped else { self.player.volume = startVolume; return }
                self.player.volume = startVolume * Float(1 - Double(step) / 8)
            }
            guard let self else { return }
            self.userStopped = true
            self.player.pause()
            self.isPlaying = false
            self.player.volume = startVolume
            self.cancelSleep()
            self.publishNowPlaying(reloadWidget: true)
        }
    }

    /// Move past a track that can never play (no video id, no playable
    /// URL). Repeat-one is lifted just for this advance: replaying a
    /// track with no audio would seek + play on nothing and sit silent
    /// at 0:00 forever. The repeat branches in advanceAfterEnd are read
    /// synchronously, so restoring the mode right after the call is safe.
    private func advancePastUnplayable() {
        let savedRepeat = repeatMode
        if savedRepeat == .one { repeatMode = .off }
        advanceAfterEnd()
        repeatMode = savedRepeat
    }

    /// - Parameter endedTrackId: the track that actually ended, captured
    ///   by the end observer before its Task hop. Nil when the caller does
    ///   not know (a track with no audio id in loadCurrent).
    private func advanceAfterEnd(endedTrackId: String? = nil) {
        // (du/151) SINGLE-OWNER ADVANCE. The end observer and
        // finishCrossfade both advance the index; both firing for one
        // track end skipped a song. Two guards, in order:
        // (a) The track that ended is no longer current — a crossfade
        //     or a manual skip already moved on — so this end event is
        //     stale. Applies to every path, not just repeat-one.
        if let ended = endedTrackId, ended != current?.id { return }
        // (b) A crossfade is in progress: it owns this advance.
        //     finishCrossfade commits it when the fade completes.
        //     (du/152, Claude) But the guard used to SWALLOW a real end:
        //     if the outgoing hits its end while beginCrossfade is still
        //     waiting up to 4s for the incoming item, DidPlayToEndTime
        //     fires, returns here, then the fade aborts (incoming never
        //     ready) and nothing re-fires advanceAfterEnd — the track
        //     sits at 2:13/2:13 forever. Only ignore the end if the
        //     incoming track is genuinely playing (the fade is
        //     succeeding). Otherwise cancel the fade, clear the flag,
        //     restore the volume, and fall through to the normal advance.
        if isCrossfading {
            let incomingLive = idlePlayer.rate > 0 && idlePlayer.currentItem?.status == .readyToPlay
            if incomingLive { return }
            crossfadeTask?.cancel()
            isCrossfading = false
            idlePlayer.pause()
            player.volume = Float(manualVolume ?? loudnessFactor)
        }
        // The recommender only learns from events: a finished play is a
        // complete (+1), sent the moment the track ends.
        if let t = current {
            API.shared.markPlayed(t, msPlayed: Int((catalogueDuration > 5 ? catalogueDuration : duration) * 1000), learnedDurationMs: currentLearnedDurationMs)
            reportCompletion(source: "natural_end")
        }
        // One advance per track end (web: _advancedFor). The clock and the
        // end notification both call this; without the guard the queue can
        // skip two tracks at once and land on a cold resolve.
        if let id = current?.id, advancingFor == id { return }
        advancingFor = current?.id
        if sleepAtTrackEnd {
            pause()
            cancelSleep()
            return
        }
        if repeatMode == .one {
            // An explicit Next/Previous away from the track that just
            // ended beats repeat-one. The end notification can fire
            // after the user already moved on -- the old item is still
            // the player's current item while the next one resolves on
            // slow 3G, so the identity checks pass and the old song
            // replays. `skippedTrackId` is set synchronously by
            // next()/previous(), so no async race can beat it.
            // A manual Next/Previous beats repeat-one. The end
            // notification can fire after the user already moved on, and
            // the observer captures current?.id AFTER next() changed the
            // index, so the ended id is the NEW track's, not the one that
            // ended -- comparing ids missed and the old song replayed,
            // fighting loadCurrent until the player stuck. Any pending
            // manual skip means "do not replay", whatever id arrived.
            if skippedTrackId != nil {
                skippedTrackId = nil
                return
            }
            // Only replay when the track that ended is still the one
            // playing. If the user tapped Next after the end fired, the
            // queue has already moved on: replaying here would restart
            // the new song (or the old one) and Next would look broken
            // until repeat was turned off. Returning is correct — the
            // manual Next already loaded the next track.
            guard endedTrackId == nil || endedTrackId == current?.id else { return }
            // Keep repeating: the one-advance guard above (advancingFor) is
            // only cleared by loadCurrent, and repeat-one never loads a new
            // track, so without this the second end of the same song was
            // swallowed and the song stopped after a single repeat.
            // Seek is async: play() called right after seek() can be
            // absorbed, leaving the player paused at 0 so the repeat dies
            // after a play or two. Play only once the seek has landed.
            advancingFor = nil
            position = 0
            resetStallClock()
            lastAdvancePosition = 0
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor in
                    self?.player.play()
                    self?.isPlaying = true
                    self?.publishNowPlaying(reloadWidget: true)
                }
            }
            publishNowPlaying(reloadWidget: true); return
        }
        if repeatMode == .all, index + 1 >= queue.count, !queue.isEmpty {
            index = 0; loadCurrent(autoplay: true); return
        }
        if index + 1 < queue.count {
            index += 1
            loadCurrent(autoplay: true)
            return
        }
        guard let seed = current?.videoId else {
            isPlaying = false
            position = duration
            publishNowPlaying(reloadWidget: true)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            await self.extendQueue(from: seed)
            if self.index + 1 < self.queue.count {
                self.index += 1
                self.loadCurrent(autoplay: true)
            } else {
                self.isPlaying = false
                self.position = self.duration
                self.publishNowPlaying(reloadWidget: true)
            }
        }
    }

    // MARK: - Loudness

    /// The server measures each track's integrated loudness and returns the
    /// gain that brings it to the same level as everything else. It attenuates
    /// only (never above unity), so nothing clips; a track that has not been
    /// measured yet simply plays at its own level.
    private func applyLoudness(for track: Track) {
        guard normaliseOn else { return }
        loudnessToken += 1
        let token = loudnessToken
        guard let videoId = track.videoId else { return }
        Task { [weak self] in
            var factor: Double?
            for _ in 0..<3 {
                factor = await API.shared.loudness(videoId: videoId)
                if factor != nil { break }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
            guard let self, token == self.loudnessToken, let factor else { return }
            // (dt/150) The old cap [0.25, 1.0] could only turn tracks
            // DOWN, never UP — so the server's +9 dB boost for quiet
            // tracks never reached the speaker and THEMIS stayed
            // quieter than Spotify. Allow the boost: the server already
            // caps the gain at +9 dB (factor ~2.82), so 3.0 covers its
            // full range without adding clipping risk.
            self.loudnessFactor = Float(max(0.25, min(3.0, factor)))
            if self.manualVolume == nil { self.player.volume = self.loudnessFactor }
        }
    }

    // MARK: - Item health

    private func observe(_ item: AVPlayerItem) {
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, item === self.player.currentItem else { return }
                switch item.status {
                case .readyToPlay:
                    // Ready is not playing: on 3G the item is ready
                    // while AVPlayer is still waitingToPlayAtSpecifiedRate
                    // (buffering). Clearing isLoading here opened the
                    // triangle gap -- keep it until timeControlStatus is
                    // actually .playing. A user pause mid-load must not
                    // be undone by this handler.
                    if !self.userStopped {
                        self.isLoading = self.player.timeControlStatus != .playing
                    }
                    // A track whose catalogue/learned duration is missing
                    // (a download built from the index, or a track the
                    // server never tagged) shows 0:00 until the item
                    // itself reports its length. Fill it in from the
                    // loaded item, once, so the progress bar and the mini
                    // player are right even offline. Only when unknown:
                    // the catalogue value stays the authority otherwise,
                    // because a stream file can be longer than the song.
                    if self.duration <= 1 {
                        let d = item.duration.seconds
                        if d.isFinite, d > 1 {
                            self.duration = d
                            self.catalogueDuration = d
                        }
                    }
                    if let resumeAt = self.pendingResumeAt {
                        self.pendingResumeAt = nil
                        if resumeAt > 1 {
                            self.seek(resumeAt)
                        }
                    }
                    // Day 1: a seek held while the item was loading
                    // lands now that it is ready. The item is
                    // readyToPlay here, so seek() applies it at once
                    // instead of re-holding it.
                    if let held = self.pendingSeek {
                        self.pendingSeek = nil
                        self.seek(held)
                    }
                case .failed:
                    self.handleFailure(item.error)
                default:
                    break
                }
            }
        }
    }

    /// One retry in place, then stop — for a track that never really
    /// started. A stale session token in a queue that was built hours
    /// ago fails exactly once, and rebuilding the URL picks up the
    /// fresh token. After that the player stops with a message — it
    /// never advances to the next track on its own. Advancing on a
    /// failure is what made a stalled song jump away while the user
    /// was listening; a stall is the network, not the song, so the
    /// user taps play (same song, re-resolves) or next.
    ///
    /// A track that was REALLY PLAYING and died mid-song never
    /// reaches this logic: it routes to retryMidSongStall (below),
    /// which holds the position and retries in place until the
    /// audio is back.
    private func handleFailure(_ error: Error?) {
        // (du/152, Claude) Stop sending track-end failures to the
        // mid-song path. A failure within 1.5s of the item's OWN
        // duration is a finished track, not a stall: advance instead
        // of retryMidSongStall (which would hold the position and
        // retry a track that already ended). Uses the item's duration,
        // not the catalogue's, so it can't cut a song short.
        let _dur = player.currentItem?.duration.seconds ?? 0
        if _dur.isFinite, _dur > 5, position >= _dur - 1.5 {
            advanceAfterEnd(endedTrackId: current?.id)
            return
        }
        // MID-SONG STALL (1.17dh): the track was playing and died
        // partway through. Hold the position and retry it — do not
        // spend the single in-place retry and fail fast to next(),
        // which at the end of a queue ends in pause() on the dead
        // track (the silent 1:11 the user reported). This runs
        // before the offline check on purpose: a flapping
        // reachability reading must not kill a song that was
        // playing, and the retry loop is bounded (6 attempts), so
        // a truly dead connection costs little.
        if position > 5, !userStopped {
            retryMidSongStall()
            return
        }
        // Offline: retrying a dead connection only burns battery and
        // spins the queue through tracks that will all fail the same
        // way. Stop here; the Downloads playlist is the offline answer.
        if Connectivity.shared.isOffline {
            isPlaying = false
            isLoading = false
            lastError = "You're offline — play your downloads"
            return
        }
        isLoading = false
        let failedId = current?.id
        guard let failedId else { return }
        // (du/152, Claude) Don't retry deterministic failures. A
        // bot-check / 403 / 429 resolve failure will fail the same way
        // for the whole wave — retrying it 3x (0.5/1.0/1.5s sleeps +
        // unbounded resolves) is seconds of dead air on a finished
        // track. Force the retry count past the cap so it falls straight
        // through to the fail-fast skip below (next track). The
        // on-device resolver was already tried during loadCurrent
        // (startPhoneFirst / background resolve); retrying it here
        // would not change the outcome for a deterministic block.
        let _msg = (error?.localizedDescription ?? "").lowercased()
        let _isBlock = _msg.contains("sign in") || _msg.contains("bot") || _msg.contains("confirm you're not") || _msg.contains("403") || _msg.contains("429")
        if _isBlock {
            retryCount = 99
        }
        // Day 0: a deterministic resolve failure is a failure, not a
        // taste signal. Log the stage + error for diagnosis.
        if let vid = current?.videoId {
            logResolveFailure(videoId: vid, stage: _isBlock ? "resolve-blocked" : "resolve-failed",
                              error: error?.localizedDescription ?? "unknown")
        }
        // (1.17dj) A track that starts then dies a few seconds in is
        // NOT unplayable -- it is a stream that broke. The old code
        // retried once, then advanced (next()), so two tracks that
        // both die early bounced back and forth forever (the flip
        // the user recorded: Do Sum <-> Heaven, each restarting at
        // 0:00). Retry the SAME track up to 3 times, alternating the
        // proxy and the direct URL like retryMidSongStall does, and
        // only advance once both paths have failed. A genuinely dead
        // track still advances (bounded), and the consecutiveFailures
        // circuit breaker still stops the queue after ~4 dead tracks.
        if retryCount < 1 {
            retryCount += 1
            lastError = nil
            // Resume where it stopped, not from the start.
            pendingResumeAt = max(0, position - 1)
            isLoading = true
            let attempt = retryCount
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(500 * attempt) * 1_000_000)
                guard let self, self.current?.id == failedId else { return }
                // Day 1: a 403 means the URL itself is dead (expired
                // googlevideo link). Drop any prefetched URL for this
                // video so the retry resolves fresh instead of
                // replaying the same dead link.
                if let videoId = self.current?.videoId,
                   (self.player.currentItem?.error as? NSError)?.code == 403
                    || (error as? NSError)?.code == 403 {
                    self.prefetchedURLs.removeValue(forKey: videoId)
                }
                // (du/152, Claude) Try the on-device resolver FIRST:
                // it is the only working path in a bot wave. The old
                // code tried it only on even attempts, so the first
                // retry hit the dead server proxy.
                if let videoId = self.current?.videoId,
                   let direct = await OnDeviceResolver.resolve(videoId: videoId, quality: self.isDataSaver ? "low" : "high") {
                    guard self.current?.id == failedId else { return }
                    self.resetStallClock()
                    if let track = self.current {
                        self.setCurrentItem(url: direct.url, track: track, autoplay: true, headers: direct.headers)
                    }
                } else {
                    self.loadCurrent(autoplay: true)
                }
            }
            return
        }
        // Day 1 build 2: before skipping, try the track's alternate
        // uploads (same song, different video). The server's alternate
        // fallback is wave-gated, so the phone tries them here. Async,
        // so the skip below is deferred into the same task: if an
        // alternate plays, there is no skip at all.
        let failedTrack = current
        let failedError = error
        Task { [weak self] in
            guard let self else { return }
            if let track = failedTrack, await self.tryAlternateUploads(for: track) {
                return
            }
            await MainActor.run {
                guard self.current?.id == failedId else { return }
                self.failFastSkip(failedId: failedId, error: failedError)
            }
        }
        return
    }

    /// The old fail-fast skip, extracted from handleFailure so the
    /// alternate-upload attempt can run first (Day 1 build 2).
    private func failFastSkip(failedId: String, error: Error?) {
        // (1.17de) Move on to the next track instead of sitting silent
        // on this one -- a dead track never starts on its own, and the
        // old "stop on the same song" left the user staring at a silent
        // player. The consecutive-failures guard stops the queue after
        // ~4 dead tracks in a row (a dead network fails every track the
        // same way; spinning through the whole queue would burn it). A
        // repeat-one queue must not replay the dead track, so it is
        // lifted just for this advance and restored after. The tick
        // resets consecutiveFailures the moment a track really plays
        // (position > 5), so one genuinely broken song can still be
        // skipped past later.
        isPlaying = false
        isLoading = false
        consecutiveFailures += 1
        // (du/152, Claude) Don't halt the queue at 4 consecutive skips
        // unless offline. In a bot wave, four skips in a row is normal
        // (every track fails the same way) and halting is just another
        // stall with a message. Keep skipping to find a playable track;
        // the queue is finite and extendQueue stops it. (The tick
        // already resets consecutiveFailures the moment a track really
        // plays, position > 5.)
        if consecutiveFailures >= 4, Connectivity.shared.isOffline {
            lastError = "Connection is slow — tap play to try again"
            publishNowPlaying(reloadWidget: true)
            return
        }
        // (du/151) SHOW WHY: the old code cleared lastError here, so a
        // skipped track vanished silently. Name the reason instead — the
        // Now Playing view already shows lastError — so the user sees
        // why this song was skipped instead of wondering where it went.
        // Set AFTER next(): loadCurrent clears lastError, so setting it
        // before next() would be wiped before the user ever sees it.
        let failedTitle = current?.title ?? "This track"
        let why: String
        if let e = error {
            let msg = e.localizedDescription.lowercased()
            if msg.contains("sign in") || msg.contains("bot") || msg.contains("confirm you're not") {
                why = "YouTube is blocking \(failedTitle) right now — skipped to the next song"
            } else if msg.contains("unavailable") || msg.contains("removed") || msg.contains("private") {
                why = "\(failedTitle) isn't available — skipped to the next song"
            } else {
                why = "Couldn't play \(failedTitle) — skipped to the next song"
            }
        } else {
            why = "Couldn't play \(failedTitle) — skipped to the next song"
        }
        let savedRepeat = repeatMode
        if savedRepeat == .one { repeatMode = .off }
        // Day 0: the player is giving up on this track and advancing.
        // Tag it auto_after_failure so a dead track never counts as a
        // user skip. (Runs BEFORE next(), which loads the new track
        // and clears the current one.)
        reportCompletion(source: "auto_after_failure")
        next()
        repeatMode = savedRepeat
        lastError = why
        publishNowPlaying(reloadWidget: true)
    }

    /// Hold the position and retry a song that died mid-play until
    /// the audio is back (1.17dh). The position is never reset and
    /// the queue never advances from here: the song was playing, so
    /// the failure is the stream, not the song. Retries alternate
    /// the proxy and the direct URL — the proxy URL carries the
    /// stored session token, and rebuilding it from the same cookie
    /// can hand back the same dead token, so a stale-token death
    /// needs the token-free direct URL to escape it. Each attempt
    /// resumes 1s before the dropout point. After 6 attempts the
    /// player stops ON the song, holding the dropout position with
    /// a message; tapping play reloads it (see resume()).
    ///
    /// The 20s stuck-track watchdog cannot fight this: it only
    /// fires while position is still ~0, and a mid-song hold keeps
    /// the dropout position. Cold-start stalls keep the old
    /// handleFailure path, which still advances past a genuinely
    /// unplayable track.
    private func retryMidSongStall() {
        guard !userStopped, let track = current, let videoId = track.videoId else { return }
        guard position > 5 else { return }
        // One retry already queued: the detector fires every 12s of
        // frozen clock while a retry is in flight, so without this
        // the same stall would queue attempt after attempt.
        guard !midSongBackoffPending else { return }
        if midSongRetryCount >= midSongMaxRetries {
            midSongRetrying = false
            isPlaying = false
            isLoading = false
            lastError = "Couldn't keep playing — tap play to try again"
            publishNowPlaying(reloadWidget: true)
            return
        }
        midSongRetryCount += 1
        midSongRetrying = true
        midSongBackoffPending = true
        midSongStallPosition = position
        // HOLD: the position stays exactly where the audio died.
        // The playhead is frozen there anyway; nothing here resets
        // it, and the retry resumes 1s before it.
        pendingResumeAt = max(0, position - 1)
        isPlaying = false
        isLoading = true
        publishNowPlaying(reloadWidget: true)
        let attempt = midSongRetryCount
        let trackId = track.id
        // Backoff grows with the attempt so a flapping source is not
        // hammered: 2s, 5s, then 10s. The detector's patience is 12s,
        // so the next attempt is always queued before it fires again.
        let backoff: UInt64 = UInt64([2, 5, 10, 10, 10, 10][min(attempt - 1, 5)]) * 1_000_000_000
        midSongStallTask?.cancel()
        midSongStallTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: backoff)
            guard let self, !Task.isCancelled else { return }
            self.midSongBackoffPending = false
            guard !self.userStopped, self.current?.id == trackId else { return }
            // Even attempts take the direct URL: the proxy just died
            // with a URL built from the stored session token, and
            // rebuilding it from the same cookie can hand back the
            // same dead token. The direct resolve needs no server
            // token at all. Odd attempts rebuild the proxy (the
            // token may have refreshed via an API call since, and
            // the proxy is the reliable path for this phone).
            if attempt % 2 == 0 {
                Task { [weak self] in
                    guard let self else { return }
                    if let direct = await OnDeviceResolver.resolve(videoId: videoId, quality: self.isDataSaver ? "low" : "high") {
                        guard !self.userStopped, self.current?.id == trackId,
                              self.midSongRetryCount == attempt, self.midSongRetrying else { return }
                        self.resetStallClock()
                        self.setCurrentItem(url: direct.url, track: track, autoplay: true, headers: direct.headers)
                    } else {
                        // No direct URL: fall back to a fresh proxy
                        // item instead of leaving the song held.
                        guard !self.userStopped, self.current?.id == trackId else { return }
                        self.loadCurrent(autoplay: true)
                    }
                }
            } else {
                self.loadCurrent(autoplay: true)
            }
        }
    }

    // MARK: - Clock

    private func installTimeObserver() {
        if let timeObserver, let owner = timeObserverPlayer {
            owner.removeTimeObserver(timeObserver)
        }
        timeObserverPlayer = player
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                self.checkWidgetCommands()
                let seconds = time.seconds
                // RULE 1 (1.17dh): the duration only moves when audio
                // is CONFIRMED playing. Adopting the playhead
                // unconditionally let the bar count while the player
                // was stalled or failed but still claiming to play.
                // While unconfirmed the position HOLDS at the last
                // confirmed value — exactly where the sound stopped.
                // (1.17dp) The clock must never run past the displayed
                // total: the catalogue length is the song's length, and
                // the file/stream can be longer (a longer upload, a
                // trailing tail). Coping Mechanism showed 3:44 against
                // a 2:49 total because this line adopted the raw
                // playhead with no cap -- the rule was already stated
                // on catalogueDuration and never enforced here. The
                // track still advances on the audio's real end (the
                // end observer / crossfade), so a longer file's tail
                // plays out with the bar full instead of an impossible
                // time; the catalogue is never trusted to cut a song
                // short.
                if seconds.isFinite, self.isConfirmedPlaying {
                    let cap = self.duration > 0 ? self.duration : seconds
                    self.position = max(0, min(seconds, cap))
                }
                // A retry that worked: the song is really playing
                // again past the stall point, so this track's stall
                // history resets and the detector stops watching it
                // as a retry in flight.
                if self.midSongRetrying, self.isConfirmedPlaying,
                   self.position > self.midSongStallPosition + 10 {
                    self.midSongRetryCount = 0
                    self.midSongRetrying = false
                }
                // The track is really playing: clear the failure streak, so
                // one genuinely broken song can still be skipped later.
                if self.position > 5 { self.consecutiveFailures = 0 }
                // (du/153) SAFETY NET, repaired. The du/152 version could
                // never fire: it required isPlaying, but the tick sets
                // isPlaying=false the moment the player stops — and it
                // compared the capped position against the ITEM's duration,
                // which can be longer than the catalogue (so position never
                // reaches it). This version: if the player has actually
                // (du/154) The playhead sits at/near the DISPLAYED end and
                // hasn't moved for ~2s, and the user did not pause — the
                // track is done, advance. The "hasn't moved" guard is what
                // protects a long tail playing past the catalogue duration
                // (a tail advances the position, so lastAdvanceAt stays
                // fresh; a stuck track freezes it). No rate check: a stuck
                // track keeps the player "playing" (rate > 0) with a frozen
                // position, and requiring rate == 0 blocked the net in
                // exactly the case it exists for. Only fires when
                // DidPlayToEndTime hasn't already advanced (advancingFor).
                do {
                    let _end = self.duration
                    if _end > 5, self.position >= _end - 2, !self.userStopped,
                       self.advancingFor != self.current?.id {
                        let _now = Date()
                        if self.lastAdvanceAt.timeIntervalSince(_now) < -2.0 {
                            self.lastAdvanceAt = _now
                            self.advanceAfterEnd(endedTrackId: self.current?.id)
                        }
                    }
                }
                // A new track that plays silent while its time still counts
                // is a volume left at 0 by an interrupted fade (crossfade or
                // sleep timer). If the user did not mute it and no fade is
                // running, put the volume back instead of playing mute.
                if self.isPlaying, !self.muted, !self.isCrossfading, self.fadeTask == nil,
                   self.player.volume == 0 {
                    self.player.volume = Float(self.manualVolume ?? self.loudnessFactor)
                }
                // Stall detector: a first-play stream that cannot keep
                // up goes silent while the clock runs. If the player is
                // waiting for data, or the clock has not moved at all,
                // for 10s while it claims to be playing, retry the track.
                // Runs while the player is meant to be playing — the
                // isPlaying flag alone would stop it the moment the
                // tick flips the flag off on a stall, and a retry in
                // flight must stay watched until it really plays.
                if (self.isPlaying || self.midSongRetrying), !self.userStopped {
                    let waiting = self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                    if waiting {
                        if self.stalledSince == nil { self.stalledSince = Date() }
                    } else {
                        self.stalledSince = nil
                    }
                    if abs(self.position - self.lastAdvancePosition) > 0.5 {
                        self.lastAdvancePosition = self.position
                        self.lastAdvanceAt = Date()
                    }
                    // A cold song is a server-side download that can take
                    // most of a minute before the first byte; retrying at
                    // 10s only restarts that wait. Be patient until the song
                    // has actually started, strict once it is playing.
                    let patience: TimeInterval = self.position < 1 ? 60 : 12
                    let stalled = (self.stalledSince.map { Date().timeIntervalSince($0) > patience } ?? false)
                        || Date().timeIntervalSince(self.lastAdvanceAt) > patience
                    if stalled, self.position < (self.catalogueDuration > 5 ? self.catalogueDuration - 2 : .greatestFiniteMagnitude) {
                        self.stalledSince = nil
                        self.lastAdvanceAt = Date()
                        self.lastAdvancePosition = self.position
                        // A stall partway through a song that was
                        // playing is a hold-and-retry, not a dead
                        // track: the mid-song path holds the position
                        // and retries in place. A stall before the
                        // song ever started keeps the old path, which
                        // advances past a genuinely unplayable track.
                        if self.position > 5 {
                            self.retryMidSongStall()
                        } else {
                            self.handleFailure(nil)
                        }
                    }
                }
                let itemDuration = self.player.currentItem?.duration.seconds ?? 0
                if itemDuration.isFinite, itemDuration > 0 {
                    // The catalogue (server) is the authority: the DB was
                    // fixed and the verify job keeps it right. A stream
                    // can be longer than the song (Limerence: file 11:36,
                    // song 5:48) and must never override it. Only when
                    // there is no catalogue do we trust the file alone.
                    self.duration = self.catalogueDuration > 5
                        ? min(itemDuration, self.catalogueDuration) : itemDuration
                    // Learn the length only when there is no catalogue, or
                    // the file and the catalogue agree: a longer/different
                    // file is not the song's length and must not be saved.
                    if itemDuration > 5, self.isPlaying, self.position > 3,
                       let vid = self.current?.videoId,
                       (self.catalogueDuration <= 5
                        || abs(itemDuration - self.catalogueDuration) <= 5) {
                        self.saveLearnedDuration(itemDuration, for: vid)
                    }
                }
                let endAt = self.catalogueDuration > 5 ? self.catalogueDuration : itemDuration
                // No advance here. The catalogue duration is wrong for
                // many tracks, so advancing when position reached it cut
                // songs off mid-play and "skipped" to the next track.
                // Only AVPlayerItemDidPlayToEndTime moves on, when the
                // audio actually finishes. (endAt stays: the prefetch
                // below uses it to warm the next track 30s before the end.)
                // Web crossfade: the next track starts on the second element
                // fade-seconds before this one ends, and the two volumes swap.
                // The total is the effective duration the player knows, not
                // the catalogue value alone: most catalogue rows have no
                // duration, so gating on catalogueDuration meant the
                // crossfade never fired for those songs at all.
                // (1.17dn) The crossfade fires on the AUDIO's own
                // duration, not the capped display duration: a
                // wrong-short catalogue/learned duration cut songs
                // off mid-play (the track "changed on its own").
                // The audio is the ground truth for when it ends --
                // the end observer already uses this principle. The
                // display keeps the catalogue length.
                let audioEnd = (itemDuration.isFinite && itemDuration > 0) ? itemDuration : self.duration
                if !self.isCrossfading, self.crossfadeSeconds > 0, audioEnd > 5,
                   audioEnd > self.crossfadeSeconds + 5,
                   self.position >= audioEnd - self.crossfadeSeconds, self.isPlaying,
                   self.repeatMode != .one,
                   self.index + 1 < self.queue.count {
                    self.beginCrossfade()
                }
                // Web prefetches the next file at dur-30 and tops the queue
                // up before it runs out, so the next song is already on the
                // server instead of starting a cold resolve at the last second.
                // (dt/150) The dur-30 warm-up runs even with Data
                // saver ON — the URL resolve costs no data, and the audio
                // pre-buffer is NOT gated either: crossfade needs the next
                // track buffered, and the stream is low-quality (96k) when
                // Data saver is on, so it still saves data. Without this,
                // a Data-saver-on session never had the next track ready
                // and the crossfade fell back to a cold proxy (~30s gap).
                if self.prefetchedFor != self.current?.id, endAt > 45, self.position >= endAt - 30 {
                    self.prefetchedFor = self.current?.id
                    if self.index + 1 < self.queue.count {
                        if let nid = self.queue[self.index + 1].videoId {
                            ServerWarm.prepare(videoId: nid, download: true)
                            // Resolve the direct URL now, in the background,
                            // so the next track starts at once instead of
                            // paying an on-device resolve gap.
                            Task {
                                if let resolved = await OnDeviceResolver.resolve(videoId: nid, quality: self.isDataSaver ? "low" : "high") {
                                    self.prefetchedURLs[nid] = (resolved.url, resolved.headers)
                                    // Pre-buffer the next track on the idle
                                    // player NOW (24s before the crossfade),
                                    // so it has a real buffer by fade time
                                    // instead of starting on a sliver and
                                    // going mute for 2-3s. The player loads
                                    // the item once it is set, even paused.
                                    // Only when the idle player is actually
                                    // idle (not mid-crossfade) and the queue
                                    // has not moved on. (dt/150 fix) NOT
                                    // gated on Data saver: crossfade needs
                                    // the next track buffered, and the
                                    // stream is low-quality (96k) when Data
                                    // saver is on, so it still saves data.
                                    // (du/151) SINGLE WARM-UP: the track-start
                                    // warm-up already put this track's proxy item
                                    // on the idle player and let it buffer. Replacing
                                    // it here with a direct-URL item discards those
                                    // buffered bytes and downloads the track a
                                    // second time (the double-buffer data bug).
                                    // Only pre-buffer when nothing is buffered
                                    // yet for this track; the direct URL is
                                    // already stored in prefetchedURLs above for
                                    // loadCurrent / beginCrossfade to use.
                                    if !self.isCrossfading,
                                       self.prebufferedVid != nid,
                                       self.index + 1 < self.queue.count,
                                       self.queue[self.index + 1].videoId == nid {
                                        let asset = AVURLAsset(url: resolved.url, options: ["AVURLAssetHTTPHeaderFieldsKey": resolved.headers])
                                        self.idlePlayer.volume = 0
                                        let warmItem = AVPlayerItem(asset: asset)
                                        self.idlePlayer.replaceCurrentItem(with: warmItem)
                                        AudioTap.attach(to: warmItem, on: self.idlePlayer)
                                        self.prebufferedVid = nid
                                    }
                                }
                            }
                        }
                    } else if let seed = self.current?.videoId {
                        self.topUpRadio(seed: seed)
                    }
                }
                // The play state follows CONFIRMED playback, not the
                // bare timeControlStatus: a stalled or failed item can
                // report .playing while nothing comes out, and the
                // button must not show pause for silence. The latch
                // on the else branch matters: once the player has
                // genuinely stopped (end of queue, fail-fast stop)
                // the tick must not resurrect isLoading — only a
                // stall out of a playing state flips it.
                if self.isConfirmedPlaying {
                    self.isPlaying = true
                    self.isLoading = false
                } else if self.isPlaying, !self.userStopped {
                    self.isPlaying = false
                    self.isLoading = true
                }
                self.tickCounter += 1
                if self.tickCounter % 8 == 0 { self.publishNowPlaying(reloadWidget: true); self.saveLastPlayed() }
            }
        }
    }

    // MARK: - Now playing

    private func publishNowPlaying(reloadWidget: Bool = false) {
        Task { @MainActor in self.syncLikeCommand() }
        guard let track = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            NowPlayingStore.clear()
            if lastWidgetTrackId != nil {
                lastWidgetTrackId = nil
                WidgetCenter.shared.reloadAllTimelines()
            }
            return
        }
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        info[MPMediaItemPropertyTitle] = track.title
        info[MPMediaItemPropertyArtist] = track.artist
        if let album = track.album, !album.isEmpty {
            info[MPMediaItemPropertyAlbumTitle] = album
        }
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        // (1.17ds) The retry republish must use the LIVE player time,
        // not the cached position var (which the tick updates ~every
        // 2 s): a pause or scrub while a transcode finished would
        // otherwise jump the scrubber back.
        let liveElapsed = player.currentTime().seconds
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = (liveElapsed.isFinite && liveElapsed >= 0) ? liveElapsed : position
        // Lock screen rate must follow the real player, not the isPlaying
        // flag, or it says Playing while stalled / silent. Same
        // confirmed-playing condition as the in-app progress bar.
        info[MPNowPlayingInfoPropertyPlaybackRate] = isConfirmedPlaying ? 1.0 : 0.0
        info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = index
        info[MPNowPlayingInfoPropertyPlaybackQueueCount] = queue.count
        // Without these the system can treat the session as something other
        // than the app's own audio, and tapping it in Control Center does not
        // bring the app forward.
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        info[MPNowPlayingInfoPropertyIsLiveStream] = false
        // AssetURL must be the track's own audio file, never the server root.
        if let assetURL = (player.currentItem?.asset as? AVURLAsset)?.url {
            info[MPNowPlayingInfoPropertyAssetURL] = assetURL
        } else {
            info.removeValue(forKey: MPNowPlayingInfoPropertyAssetURL)
        }
        if let item = lastArtworkItem {
            // Built once per image in lastArtwork's didSet, reused here
            // on every publish (the tick publishes every 2s) instead of
            // rebuilt each time.
            info[MPMediaItemPropertyArtwork] = item
        } else {
            // Day 1: no art for this track yet. Removing the key does
            // NOT clear the lock screen -- iOS keeps the previous
            // track's sleeve cached under the new title ("Devon has
            // fakemink art"). Set the blank artwork instead: a new
            // artwork object forces the refresh, and the real cover
            // replaces it when loadArtwork finishes.
            info[MPMediaItemPropertyArtwork] = Self.blankArtwork
            if #available(iOS 26.0, *) {
                info.removeValue(forKey: MPNowPlayingInfoProperty1x1AnimatedArtwork)
                info.removeValue(forKey: MPNowPlayingInfoProperty3x4AnimatedArtwork)
            }
        }
        if #available(iOS 26.0, *) {
            // Animated artwork, re-applied on every publish like the
            // static artwork above (see applyAnimatedArtwork).
            applyAnimatedArtwork(to: &info)
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        if #available(iOS 13.0, *) {
            MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
        }
        NowPlayingStore.publish(title: track.title, artist: track.artist,
                                album: track.album, isPlaying: isPlaying,
                                position: position, duration: duration,
                                videoId: track.videoId)
        // The widget cannot read the App Group (the free signing profile
        // has no App Groups), so report the now-playing state to the
        // server; the widget fetches it from there instead.
        reportNowPlayingToServer(track: track, isPlaying: isPlaying,
                                 position: position, duration: duration)
        if reloadWidget, (track.id != lastWidgetTrackId || isPlaying != lastWidgetIsPlaying) {
            lastWidgetTrackId = track.id
            lastWidgetIsPlaying = isPlaying
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    /// Fire-and-forget: tell the server what is playing so the home
    /// screen widget (which cannot read the App Group) can show it.
    /// Keyed by the device's identifierForVendor, which is the same
    /// value the widget extension sees, so no sign-in is needed.
    private func reportNowPlayingToServer(track: Track, isPlaying: Bool,
                                          position: Double, duration: Double) {
        guard let deviceId = UIDevice.current.identifierForVendor?.uuidString else { return }
        // Art goes up once per track. Position-only heartbeats keep the
        // widget's progress live for ~0.3 KB instead of ~239 KB.
        let sendArt = track.id != lastReportedArtworkTrackId
        if sendArt { lastReportedArtworkTrackId = track.id }
        // Serve the widget art through the THEMIS server, not
        // YouTube's CDN: the widget extension reaches the server
        // reliably (the now-playing fetch works) but the raw CDN
        // cover evidently does not load there. /artwork serves the
        // cached cover fast. Fall back to the CDN URL if there is no
        // video id to ask the server for.
        let art: String?
        if let vid = track.videoId, !vid.isEmpty {
            art = "https://162-35-186-116.sslip.io/artwork?video_id=\(vid)&size=320"
        } else {
            art = track.artURL(size: 320)?.absoluteString
        }
        // Embed the cover itself so the widget never has to download
        // an image: the extension evidently cannot pull one reliably,
        // even from the THEMIS server. Small JPEG (q0.7) keeps the
        // payload light. Capture lastArtwork before the detached task
        // (it cannot touch self); else fetch the art URL once here in
        // the app, where networking works.
        let embeddedArt = lastArtwork
        Task.detached(priority: .background) {
            guard let url = URL(string: "https://162-35-186-116.sslip.io/nowplaying") else { return }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.timeoutInterval = 8
            var artB64: String?
            // Only on a track change. The else-if branch is deleted,
            // not kept: it re-downloaded the cover through
            // URLSession.shared (bypassing ImageStore) on every 2s
            // tick while lastArtwork was nil. If the art is not in
            // hand yet, the heartbeat carries the artwork URL and the
            // next track-change post carries the bytes.
            if sendArt, let img = embeddedArt, let data = img.jpegData(compressionQuality: 0.7) {
                artB64 = data.base64EncodedString()
            }
            let body: [String: Any] = [
                "device_id": deviceId,
                "title": track.title,
                "artist": track.artist,
                "album": track.album as Any,
                "is_playing": isPlaying,
                "position": position,
                "duration": duration,
                "artwork": art as Any,
                "artwork_b64": artB64 as Any,
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            _ = try? await URLSession.shared.data(for: req)
        }
    }

    func loadArtwork(for track: Track) {
        artworkToken += 1
        let token = artworkToken
        Task { [weak self] in
            var image: UIImage?
            for url in [track.artURL(size: lowDataOn ? 320 : 1280),
                        track.thumbnailHD.flatMap(URL.init(string:)),
                        track.thumbnail.flatMap(URL.init(string:))] {
                if let u = url, let found = await ImageStore.shared.image(for: u) { image = found; break }
            }
            guard let self, token == self.artworkToken else { return }
            guard let image else {
                // Nothing found for this track: do not leave the previous
                // track's cover on the lock screen. Set the blank
                // artwork (removing the key leaves the old sleeve
                // cached on the lock screen).
                self.lastArtwork = nil
                var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
                info[MPMediaItemPropertyArtwork] = Self.blankArtwork
                if #available(iOS 26.0, *) {
                    info.removeValue(forKey: MPNowPlayingInfoProperty1x1AnimatedArtwork)
                    info.removeValue(forKey: MPNowPlayingInfoProperty3x4AnimatedArtwork)
                    self.lastAnimatedSquare = nil
                    self.lastAnimatedTall = nil
                }
                MPNowPlayingInfoCenter.default().nowPlayingInfo = info
                return
            }
            self.lastArtwork = image
            var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
            // lastArtwork's didSet already built the item for this image.
            if let item = self.lastArtworkItem {
                info[MPMediaItemPropertyArtwork] = item
            }
            // A late cover load must not drop animation set meanwhile.
            if #available(iOS 26.0, *) {
                self.applyAnimatedArtwork(to: &info)
            }
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            NowPlayingStore.publishArtwork(image)
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    /// Re-apply (or remove) the current track's animated artwork keys in
    /// a now-playing dict about to be written. Every direct
    /// nowPlayingInfo write must go through this: a write that only
    /// carries the keys the getter returned silently drops the animation
    /// when the system does not hand the animated objects back (the tick
    /// publish did exactly that every 2s). Same artworkID every publish,
    /// so the system does not re-request the assets. No animated art for
    /// this track (or no static art to pair it with): the keys are
    /// removed, so a previous track's animation can never leak under
    /// the new title.
    @available(iOS 26.0, *)
    private func applyAnimatedArtwork(to info: inout [String: Any]) {
        // (du/151) Only set a key the system says it supports — the
        // documented pattern is to query supportedAnimatedArtworkKeys.
        // The system ignores an unsupported key, but gating here (the
        // single choke point every publish goes through) keeps the
        // now-playing info honest about what the device will use.
        let supported: Set<String>
        if #available(iOS 26.0, *) {
            supported = Set(MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys)
        } else {
            supported = []
        }
        if lastArtworkItem != nil,
           let square = lastAnimatedSquare as? MPMediaItemAnimatedArtwork,
           supported.contains(MPNowPlayingInfoProperty1x1AnimatedArtwork) {
            info[MPNowPlayingInfoProperty1x1AnimatedArtwork] = square
        } else {
            info.removeValue(forKey: MPNowPlayingInfoProperty1x1AnimatedArtwork)
        }
        if lastArtworkItem != nil,
           let tall = lastAnimatedTall as? MPMediaItemAnimatedArtwork,
           supported.contains(MPNowPlayingInfoProperty3x4AnimatedArtwork) {
            info[MPNowPlayingInfoProperty3x4AnimatedArtwork] = tall
        } else {
            info.removeValue(forKey: MPNowPlayingInfoProperty3x4AnimatedArtwork)
        }
    }

    /// iOS 26 lets a third-party app hand the system a short video to animate
    /// the lock-screen artwork, and the server already proxies Apple's own
    /// animated covers. The video has to be a local file, so it is exported
    /// once per release and reused from the cache.
    /// The lock screen keeps whatever animated artwork is in the now-playing
    /// info until it is replaced. A track with no motion cover, or one with
    /// only the square variant, used to inherit the previous song's animation
    /// under its own title — the "wrong song's art" on the lock screen.
    @available(iOS 26.0, *)
    private func clearStaleAnimatedArtwork() {
        lastAnimatedSquare = nil
        lastAnimatedTall = nil
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        info.removeValue(forKey: MPNowPlayingInfoProperty1x1AnimatedArtwork)
        info.removeValue(forKey: MPNowPlayingInfoProperty3x4AnimatedArtwork)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// Polls for the finished server mp4 (1.17dr): /motion-art.mp4
    /// answers 202 {"status":"converting"} immediately and converts in
    /// a background job (the motion-nice patch), so one request is not
    /// enough -- a first play can outrun a niced convert. The download
    /// call returns nil quickly on a 202 (only a 200 is a video), so
    /// each poll is cheap; try every 15s for up to ~2 minutes. The
    /// whole loop is token-guarded, so a track change abandons it.
    /// (Was: one retry after 15s -- a convert taking longer than
    /// ~30s total left the track with no motion until the next play.)
    private func downloadMotionMP4(for key: String, mp4: URL, token: Int, trackId: String) async -> URL? {
        for attempt in 0..<8 {
            if let url = await AnimatedArtworkCache.shared.download(for: key, mp4: mp4) { return url }
            guard token == motionToken, current?.id == trackId else { return nil }
            if attempt < 7 {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
            }
        }
        return nil
    }

    /// One shape's local video file: the server mp4 first, the phone's
    /// own HLS export as the fallback. Shared by the square and tall
    /// keys so they can be fetched concurrently (see below).
    /// (1.17dr) Never the HLS export on cellular: downloading and
    /// re-encoding a raw Apple HLS stream on a metered connection is
    /// exactly the data use the gates exist to stop. On cellular the
    /// server mp4 is the only source; without one the track shows its
    /// static cover. The export is kept as the Wi-Fi fallback: it is
    /// the only path when the server has no mp4, and its output now
    /// logs why it is rejected instead of failing silently.
    private func localMotionVideo(for key: String, mp4: URL?, hls: URL?, token: Int, trackId: String) async -> URL? {
        if let mp4, let url = await self.downloadMotionMP4(for: key, mp4: mp4, token: token, trackId: trackId) {
            return url
        }
        guard !Connectivity.shared.isExpensive else { return nil }
        if let hls {
            return await AnimatedArtworkCache.shared.video(for: key, hls: hls)
        }
        return nil
    }

    /// Generation suffix for the animated-art retry (1.17ds): each
    /// retry gets a fresh artworkID so the system re-invokes the
    /// handler instead of replaying a cached failure for the old ID.
    private var animatedRetryGeneration = 0

    /// (1.17ds) Background retry for a motion video that was not ready
    /// when the track started (first-hit server transcode). Re-tries
    /// the download; when it lands, swaps the real video in with a
    /// FRESH artworkID and re-publishes the FULL now-playing info
    /// through publishNowPlaying, so title/artist/scrubber state never
    /// flickers. Killed by the motion token the moment the track
    /// changes. At most two attempts (~4 min); the Fluid still set by
    /// the caller stays on screen until the swap.
    @available(iOS 26.0, *)
    private func retryAnimatedArtwork(for track: Track, key: String, payload: MotionPayload, preview: UIImage?, token: Int) {
        Task { [weak self] in
            guard let self else { return }
            for _ in 0..<2 {
                guard token == self.motionToken, self.current?.id == track.id else { return }
                async let squareLocal = self.localMotionVideo(for: key, mp4: payload.mp4, hls: payload.square?.hls, token: token, trackId: track.id)
                async let tallLocal = self.localMotionVideo(for: key + "|tall", mp4: payload.mp4_tall, hls: payload.tall?.hls, token: token, trackId: track.id)
                let localSquare = await squareLocal
                let localTall = await tallLocal
                // (du/151) No square -> tall fallback: the tall key is
                // only set when a real tall video exists (see
                // loadAnimatedArtwork).
                guard token == self.motionToken, self.current?.id == track.id else { return }
                if (localSquare != nil || localTall != nil), let preview {
                    self.animatedRetryGeneration += 1
                    let gen = self.animatedRetryGeneration
                    var finalTallPreview = preview.centerCropped(toAspect: 3.0 / 4.0)
                    if let tallPosterURL = payload.tall?.poster.flatMap({ API.artURL(src: $0.absoluteString, size: 1280) }),
                       let tallPoster = await ImageStore.shared.image(for: tallPosterURL) {
                        finalTallPreview = tallPoster
                    }
                    guard token == self.motionToken, self.current?.id == track.id else { return }
                    let squareArtwork = localSquare.map {
                        AnimatedArtDiag.make(id: key + "|r\(gen)", tall: false, preview: preview, url: $0)
                    }
                    let tallArtwork = localTall.map {
                        AnimatedArtDiag.make(id: key + "|tall|r\(gen)", tall: true, preview: finalTallPreview, url: $0)
                    }
                    self.lastAnimatedSquare = squareArtwork
                    self.lastAnimatedTall = tallArtwork
                    self.publishNowPlaying()
                    AnimatedArtDiag.note("Animated art swapped in after the transcode finished.")
                    return
                }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    /// (du/151) Diagnostic: build the animated artwork from the tiny
    /// known-good mp4s bundled in the app (diag-anim-square/tall.mp4),
    /// with a solid-blue preview matching the video's first frame. The
    /// file is already on disk, so the video handler returns it instantly
    /// — the 30s timeout and the 3-minute server convert are both out of
    /// the picture. If this animates, the server pipeline was the problem.
    @available(iOS 26.0, *)
    private func setDiagnosticAnimatedArtwork(for track: Track, token: Int) async {
        guard let squareURL = Bundle.main.url(forResource: "diag-anim-square", withExtension: "mp4"),
              let tallURL = Bundle.main.url(forResource: "diag-anim-tall", withExtension: "mp4") else {
            AnimatedArtDiag.note("Diagnostic videos missing from the app bundle.")
            clearStaleAnimatedArtwork()
            return
        }
        // Solid blue matching the video's first frame (0x3366cc).
        let preview = UIImage.solid(color: UIColor(red: 0x33 / 255, green: 0x66 / 255, blue: 0xCC / 255, alpha: 1), size: CGSize(width: 1080, height: 1080))
        let tallPreview = UIImage.solid(color: UIColor(red: 0x33 / 255, green: 0x66 / 255, blue: 0xCC / 255, alpha: 1), size: CGSize(width: 1080, height: 1440))
        guard token == self.motionToken, self.current?.id == track.id else { return }
        let key = "diag|\(track.id)"
        lastAnimatedSquare = AnimatedArtDiag.make(id: key, tall: false, preview: preview, url: squareURL, source: "diag")
        lastAnimatedTall = AnimatedArtDiag.make(id: key + "|tall", tall: true, preview: tallPreview, url: tallURL, source: "diag")
        // Keep the static cover in place too (the system falls back to it).
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        applyAnimatedArtwork(to: &info)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        AnimatedArtDiag.note("Diagnostic video set — tap the lock-screen artwork to open the full-screen presentation.")
    }

    /// Day 1 motion speed: fetch a track's motion payload only,
    /// to trigger the server's mp4 pre-warm for the NEXT track while
    /// the current one plays. No video is downloaded and nothing is
    /// applied -- loadAnimatedArtwork does that when the track loads.
    private func prewarmMotion(for track: Track) {
        guard #available(iOS 26.0, *), AnimatedArt.shared.enabled else { return }
        guard let apiURL = API.motionArtURL(artist: track.artist, album: track.album ?? "", title: track.title) else { return }
        Task { _ = await MotionPayload.fetch(apiURL) }
    }

    // Day 1 build 2: alternate uploads. The server's alternate fallback
    // is wave-gated (it cannot resolve ANY upload during a wave), so the
    // phone tries the alternates itself when the primary upload fails.
    // A winning upload is remembered per track (UserDefaults) so the next
    // play goes straight to the copy that works instead of re-trying the
    // dead primary.
    private var winningUploads: [String: String] {
        get { (UserDefaults.standard.dictionary(forKey: "themis.winningUploads") as? [String: String]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "themis.winningUploads") }
    }

    private func alternateUploads(for track: Track) async -> [String] {
        guard let url = URL(string: "\(API.base)/tracks/\(track.id)/uploads") else { return [] }
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let uploads = json["uploads"] as? [String] else { return [] }
        return uploads
    }

    /// Try the track's alternate uploads in order (max 3). Returns true
    /// when an alternate resolved and is now playing.
    /// Two sources, in order: (1) catalogue duplicates from the server
    /// (pure DB, no wave gate); (2) a live YouTube search for the same
    /// song, so a track with NO catalogue duplicates still gets other
    /// uploads instead of skipping. The YouTube search is the phone-side
    /// one (user's own login), and it only runs when the duplicates are
    /// empty or all failed -- it never slows down the common case.
    private func tryAlternateUploads(for track: Track) async -> Bool {
        let uploads = await alternateUploads(for: track)
        if await tryUploadIds(uploads.prefix(3), for: track) { return true }
        // No duplicates, or every duplicate failed: find other uploads
        // of the same song on YouTube and try those. VEVO first: the
        // official video is the most reliable copy (rarely taken down,
        // full quality), so a VEVO result outranks any other upload.
        guard current?.id == track.id else { return false }
        let query = [track.title, track.artist].filter { !$0.isEmpty }.joined(separator: " ")
        let yt = await OnDeviceResolver.search(query: query, limit: 8)
        let vevo = yt.filter { $0.artist.localizedCaseInsensitiveContains("vevo") }
        let rest = yt.filter { !$0.artist.localizedCaseInsensitiveContains("vevo") }
        let ytIds = (vevo + rest).compactMap { $0.videoId }.filter { $0 != track.videoId }
        return await tryUploadIds(ytIds.prefix(3), for: track)
    }

    /// Try a list of upload ids in order; play the first one that
    /// resolves and remember it as this track's winning upload.
    private func tryUploadIds(_ ids: some Collection<String>, for track: Track) async -> Bool {
        for (i, altId) in ids.enumerated() {
            guard current?.id == track.id else { return false }
            if i > 0 { try? await Task.sleep(nanoseconds: 500_000_000) }
            guard let direct = await OnDeviceResolver.resolve(videoId: altId, quality: isDataSaver ? "low" : "high") else { continue }
            guard current?.id == track.id else { return false }
            var wins = winningUploads
            wins[track.id] = altId
            winningUploads = wins
            resetStallClock()
            retryCount = 0
            consecutiveFailures = 0
            setCurrentItem(url: direct.url, track: track, autoplay: true, headers: direct.headers)
            return true
        }
        return false
    }

    private func loadAnimatedArtwork(for track: Track) {
        motionToken += 1
        let token = motionToken
        // Off, or on Data Saver, or on iOS system Low Data Mode: no
        // animated art at all, and the previous track's animation must
        // not stay on the lockscreen. Returning early without clearing
        // left the old keys in place, so the toggle looked like it did
        // nothing. Data Saver means the normal static cover only (the
        // system shows the still preview in Low Data Mode anyway).
        // systemLowData is NWPath.isConstrained -- the SYSTEM switch,
        // not the app's own lowDataOn toggle. Turning it on mid-session
        // is caught live by the .themisLowDataModeChanged observer in
        // init, which bumps motionToken and clears the keys; this guard
        // stops any new load from starting.
        // One check per blocker, so the diag can name the exact reason
        // motion did not start: a zero set count with no reason left the
        // user (and us) guessing which switch was on. Behaviour is
        // unchanged: off, or either Low Data switch, still means the
        // small static cover only, and the stale keys are still cleared.
        guard #available(iOS 26.0, *) else {
            AnimatedArtDiag.note("Animated art needs iOS 26.")
            return
        }
        guard AnimatedArt.shared.enabled else {
            AnimatedArtDiag.note("Moving covers is off (Settings → Animated artwork).")
            clearStaleAnimatedArtwork()
            return
        }
        // (1.17dm, 1.17do) Low Data blocks MOTION (the video), not the
        // static Fluid still: the still is rendered from the cover
        // already on the phone, so it costs no data and no motion.
        // (1.17do) Data saver blocks motion too: the in-app HLS
        // re-streams ~1 MB (p90 ~13 MB) per animated track, and Data
        // saver is the user's "save my data" switch.
        // (1.17dr) One combined gate (MotionGate): any of the three
        // switches blocks MOTION (the video), not the static Fluid
        // still -- the still is rendered from the cover already on
        // the phone, so it costs no data and no motion (the 1.17dm /
        // 1.17do rule, unchanged). Divert to the still instead of
        // returning with nothing; setFluidStill clears the stale
        // animation keys on every path, so the previous track's
        // animation never stays on the lockscreen. The diag records
        // the live state of every gate, so Settings names the exact
        // reason instead of showing zeros.
        let gate = motionGate
        AnimatedArtDiag.setGates(gate.summary)
        if gate.blocked, let reason = gate.reason {
            AnimatedArtDiag.note("\(reason) — motion stays off; showing the Fluid still instead.")
            Task { [weak self] in
                guard let self else { return }
                await self.setFluidStill(for: track, token: token)
            }
            return
        }
        // (1.17dj) Reduce Motion was a gate the diag never named:
        // the in-app player checks it (bigAnimated) but this path
        // did not, so a phone with Reduce Motion on showed zeros in
        // Settings with no explanation. Noted, not blocking: the
        // system itself shows a still on the lock screen when Reduce
        // Motion is on, so the keys are still set for it.
        if UIAccessibility.isReduceMotionEnabled {
            AnimatedArtDiag.note("Reduce Motion is on (Settings → Accessibility → Motion) — motion stays off while it is on.")
        }
        // (du/151) DIAGNOSTIC: use the tiny known-good mp4s bundled in
        // the app instead of the server video. Skips the server fetch
        // entirely, so a failure here is the setup, not the pipeline.
        if AnimatedArt.shared.diagnostic {
            Task { [weak self] in
                guard let self else { return }
                await self.setDiagnosticAnimatedArtwork(for: track, token: token)
            }
            return
        }
        guard let apiURL = API.motionArtURL(artist: track.artist, album: track.album ?? "", title: track.title) else {
            AnimatedArtDiag.note("Could not build the animated-art request.")
            clearStaleAnimatedArtwork()
            return
        }
        // The motion art is per album, so the ID is per album too:
        // iOS caches the video per ID, and a track-specific ID made it
        // re-process the same video for every song on one album. When
        // the album is empty the art is not shared, so fall back to
        // the track. The static sleeve is set per track separately,
        // so it still updates between songs on one album.
        let albumName = (track.album ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let key = albumName.isEmpty ? (track.videoId ?? track.id) : "\(track.artist)|\(albumName)"
        Task { [weak self] in
            // Retry a failed fetch: a cold server scrape (Apple lookup)
            // routinely takes longer than one fetch timeout, and a
            // failed fetch is NOT "no animated cover" -- it must not
            // fall back to generated motion. A definitive "no animated
            // cover" (available == false) is not retried.
            var payload: MotionPayload?
            for _ in 0..<3 {
                payload = await MotionPayload.fetch(apiURL)
                if payload != nil { break }
                guard let self, token == self.motionToken, self.current?.id == track.id else { return }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
            guard let payload else {
                // Still unreachable after retries. (1.17do) Restored
                // the 1.17dm rule: a failed fetch is NOT "no animated
                // cover", so it must not fall back to the Fluid still.
                // A real cover that loads later still wins.
                if let self, token == self.motionToken, self.current?.id == track.id {
                    AnimatedArtDiag.note("Could not reach the server for animated art.")
                    self.clearStaleAnimatedArtwork()
                }
                return
            }
            guard payload.available, let square = payload.square else {
                // A definitive "no animated cover" for this release:
                // the Fluid look comes back as ONE STILL image rendered
                // from the static cover (1.17dm) -- no video, no motion.
                // It is the lock-screen art (full-screen still) and the
                // in-app background for this track. A failed fetch is NOT
                // "no cover" and never lands here (see above).
                if let self, token == self.motionToken, self.current?.id == track.id {
                    AnimatedArtDiag.note("No animated cover for this release.")
                    await self.setFluidStill(for: track, token: token)
                }
                return
            }
            // The motion poster is the still the app shows, so it is the still
            // the lock screen must show too — set it first, before the video,
            // so a video that cannot be made (HEVC, no motion cover) no longer
            // leaves the previous track's sleeve under the new title.
            let posterURL = square.poster.flatMap {
                API.artURL(src: $0.absoluteString, size: 1280)
            }
            var preview = await ImageStore.shared.image(for: posterURL)
            if preview == nil { preview = await ImageStore.shared.image(for: track.artURL(size: lowDataOn ? 320 : 1280)) }
            if preview == nil { preview = await ImageStore.shared.image(for: track.thumbnailHD.flatMap(URL.init(string:))) }
            if preview == nil { preview = await ImageStore.shared.image(for: track.thumbnail.flatMap(URL.init(string:))) }
            guard let self, token == self.motionToken, self.current?.id == track.id else { return }
            if let preview { self.lastArtwork = preview }
            var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
            // The previous song's animation must not stay under this song's
            // title while this song's video is being fetched.
            info.removeValue(forKey: MPNowPlayingInfoProperty1x1AnimatedArtwork)
            info.removeValue(forKey: MPNowPlayingInfoProperty3x4AnimatedArtwork)
            lastAnimatedSquare = nil
            lastAnimatedTall = nil
            // lastArtwork's didSet already built the item for this preview.
            if let item = lastArtworkItem {
                info[MPMediaItemPropertyArtwork] = item
            }
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            if let preview { NowPlayingStore.publishArtwork(preview) }
            // The server's mp4 is the reliable path: the phone's own export of
            // the HLS stream fails silently, so a ready-made file wins. The
            // export stays as the fallback for servers that do not serve one.
            // This runs after the poster, so a failed video only loses the
            // animation, never the matching still.
            // Square (1:1) via the server mp4, tall (3:4) via the server
            // tall mp4. The lock screen's full-screen animation is the tall
            // variant; the app used to set only the square key, so the system
            // ignored it there and showed the still. Each key is only set
            // when the system says it supports it.
            async let squareLocal = self.localMotionVideo(for: key, mp4: payload.mp4, hls: square.hls, token: token, trackId: track.id)
            async let tallLocal = self.localMotionVideo(for: key + "|tall", mp4: payload.mp4_tall, hls: payload.tall?.hls, token: token, trackId: track.id)
            let localSquare = await squareLocal
            let localTall = await tallLocal
            // (du/151) NEVER reuse the square video for the tall (3:4)
            // key: Apple requires the asset's aspect ratio to match the
            // key, and a square video on the 3:4 key is ignored by the
            // system. A release with no tall variant simply has no tall
            // key; the square key alone is correct and still animates
            // where the system uses it.
            if localSquare == nil, localTall == nil {
                // (1.17ds) The video is not ready yet (first-hit
                // transcode), not absent: fall back to the Fluid
                // full-screen still so the lock screen never shrinks
                // to the small card, and keep retrying the real video
                // in the background. When it lands, swap it in with a
                // FRESH artworkID (the system caches a failure per ID
                // for the rest of the track) and re-publish the full
                // now-playing info so the scrubber never flickers.
                AnimatedArtDiag.note("Animated cover found, but its video could not be downloaded yet — showing the Fluid still and retrying.")
                await self.setFluidStill(for: track, token: token)
                self.retryAnimatedArtwork(for: track, key: key, payload: payload, preview: preview, token: token)
                return
            }
            guard token == self.motionToken, self.current?.id == track.id,
                  let preview else { return }
            // Apple: the preview image's aspect ratio must match the key's.
            // The tall (3:4) key was being given the square poster. Use the
            // tall poster, or a centre crop of the square one.
            var tallPreview = preview.centerCropped(toAspect: 3.0 / 4.0)
            if let tallPosterURL = payload.tall?.poster.flatMap({ API.artURL(src: $0.absoluteString, size: 1280) }),
               let tallPoster = await ImageStore.shared.image(for: tallPosterURL) {
                tallPreview = tallPoster
            }
            guard token == self.motionToken, self.current?.id == track.id else { return }
            var animatedInfo = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
            animatedInfo.removeValue(forKey: MPNowPlayingInfoProperty1x1AnimatedArtwork)
            animatedInfo.removeValue(forKey: MPNowPlayingInfoProperty3x4AnimatedArtwork)
            // Apple: the system ignores an animated key it does not
            // support, so both keys are set unconditionally. Gating on
            // supportedAnimatedArtworkKeys could only lose — if that
            // set is ever empty, no animation is set and nothing says so.
            // AnimatedArtDiag.make counts each set + each preview/video
            // handler call, so Settings can show what the system
            // actually asked for.
            // Build once and keep: publishNowPlaying re-applies these
            // same objects on every publish (see above), so make() is
            // still called once per set and the diag "set" count stays
            // accurate. Same artworkID across publishes, so the system
            // does not re-request the assets.
            let squareArtwork = localSquare.map {
                AnimatedArtDiag.make(id: key, tall: false, preview: preview, url: $0)
            }
            let tallArtwork = localTall.map {
                AnimatedArtDiag.make(id: key + "|tall", tall: true, preview: tallPreview, url: $0)
            }
            lastAnimatedSquare = squareArtwork
            lastAnimatedTall = tallArtwork
            // (du/151) Set the keys through applyAnimatedArtwork so the
            // supported-keys gate applies here too.
            applyAnimatedArtwork(to: &animatedInfo)
            MPNowPlayingInfoCenter.default().nowPlayingInfo = animatedInfo
            if localSquare != nil || localTall != nil {
                AnimatedArtDiag.note("Animated art set for \(albumName.isEmpty ? track.title : albumName).")
            }
        }
    }

    /// Fluid still for a track with no real animated cover (1.17dm,
    /// 1.17do): one SQUARE still rendered from the static cover, used
    /// as this track's art -- the lock-screen art and the in-app stage
    /// art (via lastArtwork). STATIC ONLY: no animated keys are set
    /// here, so the system shows the still and nothing moves. Called
    /// only on a definitive "no animated cover", never on a failed
    /// fetch (a failed fetch must not stand in for a real cover).
    @available(iOS 26.0, *)
    private func setFluidStill(for track: Track, token: Int) async {
        guard token == motionToken, current?.id == track.id else { return }
        var cover = await ImageStore.shared.image(for: track.artURL(size: lowDataOn ? 320 : 1280))
        if cover == nil { cover = await ImageStore.shared.image(for: track.thumbnailHD.flatMap(URL.init(string:))) }
        if cover == nil { cover = await ImageStore.shared.image(for: track.thumbnail.flatMap(URL.init(string:))) }
        guard let cover, token == motionToken, current?.id == track.id else {
            clearStaleAnimatedArtwork()
            return
        }
        guard let still = FluidArtwork.still(for: cover) else {
            clearStaleAnimatedArtwork()
            return
        }
        // The Fluid still IS this track's art now: lock screen (via
        // lastArtwork) and in-app stage art. (1.17do) Restored 1.17dm:
        // no in-app full-screen background; the still is the track's
        // art, not a backdrop. (1.17dp) The animated keys below now
        // carry the still itself (one-frame video), so the lock screen
        // shows it full-screen; nothing moves.
        clearStaleAnimatedArtwork()
        lastArtwork = still
        // (1.17dp) Full-screen Fluid still: the lock screen goes
        // full-screen only through the 3:4 animated-artwork key, so the
        // still is ALSO offered there as a one-frame video -- the same
        // still image, no motion. Stored in Application Support, never
        // purged (Dec 2 broke because Caches/fluid-art/ was cleared).
        // The in-app stage still shows the static still above; nothing
        // moves anywhere. A real animated cover always replaces these
        // keys when its load finishes (loadAnimatedArtwork clears them
        // first), and the 2s tick re-applies them like the real ones.
        if let tallStill = FluidArtwork.still(for: cover, aspect: 0.75) {
            async let squareVideo = FluidStillVideo.url(for: still, key: "fluid-square-\(track.id)")
            async let tallVideo = FluidStillVideo.url(for: tallStill, key: "fluid-tall-\(track.id)")
            let squareURL = await squareVideo
            let tallURL = await tallVideo
            guard token == motionToken, current?.id == track.id else { return }
            lastAnimatedSquare = squareURL.map {
                AnimatedArtDiag.make(id: "fluid-\(track.id)", tall: false, preview: still, url: $0, source: "fluid")
            }
            lastAnimatedTall = tallURL.map {
                AnimatedArtDiag.make(id: "fluid-\(track.id)|tall", tall: true, preview: tallStill, url: $0, source: "fluid")
            }
            if lastAnimatedTall != nil {
                AnimatedArtDiag.note("Fluid still full-screen on the lock screen (no animated cover).")
            }
        }
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        if let item = lastArtworkItem {
            info[MPMediaItemPropertyArtwork] = item
        }
        applyAnimatedArtwork(to: &info)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        NowPlayingStore.publishArtwork(still)
    }

    // MARK: - Remote commands

    private func registerRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.toggle() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(event.positionTime) }
            return .success
        }
        // The lockscreen like button: Apple Music shows a star there
        // that adds the song to favourites; for THEMIS it is a heart
        // that adds it to Liked Songs. Enabling likeCommand is what
        // makes the system draw the button at all.
        center.likeCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let track = self?.current else { return }
                await LibraryState.shared.toggleLike(track)
                self?.syncLikeCommand()
            }
            return .success
        }
    }

    /// Keep the lockscreen like (heart) button in sync with the current
    /// track: filled when liked, outline when not. Called on track
    /// change (publishNowPlaying), after a lockscreen like, and after
    /// any in-app like toggle. Main actor because LibraryState is.
    @MainActor
    func syncLikeCommand() {
        let center = MPRemoteCommandCenter.shared()
        if let track = current {
            center.likeCommand.isEnabled = true
            center.likeCommand.isActive = LibraryState.shared.isLiked(track)
        } else {
            center.likeCommand.isEnabled = false
            center.likeCommand.isActive = false
        }
    }
}

// MARK: - Animated artwork support

struct MotionAsset: Codable {
    let hls: URL?
    let poster: URL?
}

struct MotionPayload: Codable {
    let available: Bool
    let square: MotionAsset?
    let tall: MotionAsset?
    /// The server-converted mp4 for this release (see /motion-art.mp4), when
    /// the server serves one. Absent on older servers; the HLS export below
    /// is the fallback then.
    let mp4: URL?
    /// The same, for the tall (3:4) variant the lock screen's full-screen
    /// animation uses. Absent on older servers.
    let mp4_tall: URL?

    static func fetch(_ url: URL) async -> MotionPayload? {
        var request = URLRequest(url: url)
        // 30s: a cold server scrape (Apple lookup) routinely takes
        // longer than 12s, and a timed-out fetch used to mean the
        // track's real animated cover never played at all.
        request.timeoutInterval = 30
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true
        else { return nil }
        return try? JSONDecoder().decode(MotionPayload.self, from: data)
    }
}

/// Exports Apple's animated-cover HLS into a local mp4 once per release, since
/// the system only accepts a file URL for animated artwork.
final class AnimatedArtworkCache: @unchecked Sendable {
    static let shared = AnimatedArtworkCache()

    private let directory: URL
    private var inFlight: [String: Task<URL?, Never>] = [:]
    private let lock = NSLock()

    private init() {
        // Application Support, not Caches: iOS purges Caches when storage
        // is tight, and a purged video file leaves the lockscreen with a
        // URL to nothing -- it shows one frozen preview frame and never
        // animates. Application Support is not purged.
        directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("motion", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // (1.17ds) Re-downloadable media must not ride in iCloud
        // Backup: exclude the whole directory.
        var backupValues = URLResourceValues()
        backupValues.isExcludedFromBackup = true
        var mutableDirectory = directory
        try? mutableDirectory.setResourceValues(backupValues)
    }

    func video(for key: String, hls: URL) async -> URL? {
        let name = Self.filename(key)
        let destination = directory.appendingPathComponent(name)

        lock.lock()
        if let running = inFlight[key] {
            lock.unlock()
            return await running.value
        }
        lock.unlock()
        // A previous failed / partial export used to be cached forever.
        // Validate size AND playability before reusing it; a tiny file
        // is a bad export, and so is an error page / HEVC file that
        // happens to be >= 1024 bytes. Checked outside the lock: the
        // validation awaits, and a lock must never be held across one.
        if FileManager.default.fileExists(atPath: destination.path),
           let attrs = try? FileManager.default.attributesOfItem(atPath: destination.path),
           let size = attrs[.size] as? NSNumber, size.intValue >= 1024,
           await Self.playableVideo(destination) {
            return destination
        }
        lock.lock()
        if let running = inFlight[key] {
            lock.unlock()
            return await running.value
        }
        try? FileManager.default.removeItem(at: destination)
        let task = Task<URL?, Never> { [destination] in
            await Self.export(hls: hls, to: destination)
        }
        inFlight[key] = task
        lock.unlock()

        let result = await task.value
        lock.lock()
        inFlight[key] = nil
        lock.unlock()
        return result
    }

    /// Download a server-converted mp4 straight into the cache. No export
    /// step: the file is already what the lock screen wants.
    /// Lockscreen mp4s must survive a slow first-hit conversion + 3G
    /// transfer: URLSession.shared caps an idle request at 60s, and the
    /// Caddy log shows the phone aborting /motion-art.mp4 at 58-61s with
    /// 0 bytes while the server was still converting. A dedicated
    /// session with a 600s idle timeout gives a first-hit convert
    /// (up to ~300s) room to finish.
    private static let downloadSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 600
        config.timeoutIntervalForResource = 3600
        return URLSession(configuration: config)
    }()

    func download(for key: String, mp4: URL) async -> URL? {
        let name = Self.filename(key)
        let destination = directory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: destination.path),
           let attrs = try? FileManager.default.attributesOfItem(atPath: destination.path),
           let size = attrs[.size] as? NSNumber, size.intValue >= 1024,
           await Self.playableVideo(destination) {
            return destination
        }
        // A cached file that fails validation is dropped, not kept: the
        // old size-only check reused an error page / truncated / HEVC
        // file forever, and the system then silently showed the still.
        try? FileManager.default.removeItem(at: destination)
        do {
            let (tmpURL, response) = try await Self.downloadSession.download(from: mp4)
            // The response used to be ignored: a 401/502 body was moved
            // into place as the "video" when it happened to be >= 1024
            // bytes. Only a 200 is a video.
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: tmpURL, to: destination)
            if let attrs = try? FileManager.default.attributesOfItem(atPath: destination.path),
               let size = attrs[.size] as? NSNumber, size.intValue >= 1024,
               await Self.playableVideo(destination) {
                return destination
            }
            try? FileManager.default.removeItem(at: destination)
        } catch {
            // Falls back to the HLS export in the caller.
        }
        return nil
    }

    /// True when the file is a playable H.264 mp4 the lock screen can
    /// show: a video track, a positive duration, and an H.264 format
    /// description. Anything else -- an error page, a truncated
    /// download, an HEVC stream-copy the server cached as a last resort
    /// when its re-encode failed under load -- is not a video the lock
    /// screen can play, and must be re-downloaded, never reused.
    static func playableVideo(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.load(.tracks) else { return false }
        guard let duration = try? await asset.load(.duration), duration.seconds > 0 else { return false }
        for track in tracks where track.mediaType == .video {
            guard let descriptions = try? await track.load(.formatDescriptions) else { continue }
            for desc in descriptions where CMFormatDescriptionGetMediaSubType(desc) == kCMVideoCodecType_H264 {
                return true
            }
        }
        return false
    }

    /// Why playableVideo() rejected an exported mp4, in plain
    /// words (1.17dr). The export used to fail silently: nil came
    /// back, the app showed the static cover, and nothing said which
    /// check failed -- the file was missing, empty, or not an H.264
    /// mp4. The diag line is the only place this surfaces.
    private static func unplayableReason(_ url: URL) -> String {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return "file missing" }
        guard (try? url.checkResourceIsReachable()) == true else { return "file unreachable" }
        let ext = url.pathExtension.lowercased()
        guard ext == "mp4" || ext == "m4v" || ext == "mov" else { return "not a video file (.\(ext))" }
        guard let size = try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber, size.intValue > 0 else {
            return "empty file (0 bytes)"
        }
        return "failed playableVideo() (no H.264 video track or bad moov)"
    }

    private static func export(hls: URL, to destination: URL) async -> URL? {
        let asset = AVURLAsset(url: hls)
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            return nil
        }
        try? FileManager.default.removeItem(at: destination)
        export.outputURL = destination
        export.outputFileType = .mp4
        export.shouldOptimizeForNetworkUse = false
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            export.exportAsynchronously { continuation.resume() }
        }
        guard export.status == .completed else {
            if let error = export.error {
                print("[AnimatedArtworkCache] export failed: \(error)")
            }
            try? FileManager.default.removeItem(at: destination)
            return nil
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: destination.path),
           let size = attrs[.size] as? NSNumber, size.intValue < 1024 {
            try? FileManager.default.removeItem(at: destination)
            return nil
        }
        // An export that is not a playable H.264 mp4 must not be cached:
        // handing it to the lock screen shows the still, forever.
        // (1.17dr) Log why it was rejected -- before this the failure
        // was silent, so a bad export looked identical to "no motion".
        guard await playableVideo(destination) else {
            let reason = Self.unplayableReason(destination)
            print("[AnimatedArtworkCache] export rejected (\(reason)) -- deleted, will re-export next time.")
            Task { @MainActor in
                AnimatedArtDiag.note("HLS export rejected (\(reason)) -- deleted, will re-export next time.")
            }
            try? FileManager.default.removeItem(at: destination)
            return nil
        }
        return destination
    }

    private static func filename(_ key: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        // v2: files cached by earlier builds are abandoned, not reused.
        // The cache used to trust any file >= 1024 bytes, so one bad
        // download (an error page, a truncated file, an HEVC stream-copy
        // the server cached as a last resort) was served to the lock
        // screen forever. Fresh files are validated below.
        return "v2-" + String(hash, radix: 16) + ".mp4"
    }
}
