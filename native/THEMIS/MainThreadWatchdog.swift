import Foundation

/// Diagnostic only: logs when the main thread stops responding, so a
/// freeze the user reports can be tied to a moment in the log instead
/// of a guess. A background timer pings the main thread every 0.5s; if
/// the ping has not run for more than 2s, the main thread was blocked
/// that long. It never touches playback and never recovers anything --
/// it only logs (Console: "THEMIS MAIN THREAD STUCK"). Start once from
/// Player.init.
enum MainThreadWatchdog {
    private static var timer: DispatchSourceTimer?
    private static var lastPing = Date()
    private static var wasStalled = false
    private static let lock = NSLock()

    static func start() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(
            queue: DispatchQueue(label: "themis.mainThreadWatchdog", qos: .background))
        t.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(500))
        t.setEventHandler {
            let now = Date()
            var stalled: TimeInterval = 0
            var logStuck: TimeInterval?
            var logRecovered: TimeInterval?
            lock.withLock {
                stalled = now.timeIntervalSince(lastPing) - 0.5
                if stalled > 2, !wasStalled {
                    wasStalled = true
                    logStuck = stalled
                } else if stalled <= 2, wasStalled {
                    wasStalled = false
                    logRecovered = stalled
                }
            }
            if let s = logStuck {
                NSLog("[THEMIS] MAIN THREAD STUCK %.1fs", s)
            } else if logRecovered != nil {
                NSLog("[THEMIS] MAIN THREAD RESPONSIVE again")
            }
            DispatchQueue.main.async {
                lock.withLock { lastPing = Date() }
            }
        }
        t.resume()
        timer = t
    }
}
