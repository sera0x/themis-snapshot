import AppIntents
import Foundation
import WidgetKit

/// Interactive widget controls. The widget play button used to be a
/// Link (themis://toggle-play), which opened the app. These AppIntents
/// write a command into the shared Keychain and the app polls it and
/// acts. Polling alone cannot wake a suspended or killed app -- iOS
/// suspends THEMIS soon after it backgrounds while paused, so a tap
/// then wrote a command nobody read -- so the intents open the app
/// (openAppWhenRun) and the app drains the command on launch / on
/// becoming active. Each tap carries a fresh nonce so a stale command
/// is never executed twice, and a Unix timestamp so a command left
/// over from a previous session (tapped while the app was dead, then
/// the app opened later on its own) is ignored after ~60s instead of
/// firing on next launch and auto-playing. Format: "<name>:<nonce>:<ts>".
/// The intents live in Shared so both the app and the widget extension
/// compile them; they touch only the Keychain (never Player, which is
/// app-only and would not compile in the extension).
enum WidgetCommand {
    static func send(_ name: String) {
        let ts = Int(Date().timeIntervalSince1970)
        ThemisKeychain.saveCommand("\(name):\(UUID().uuidString):\(ts)")
        WidgetCenter.shared.reloadAllTimelines()
    }
}

struct TogglePlayIntent: AppIntent {
    static var title: LocalizedStringResource = "Toggle Play"
    static var openAppWhenRun: Bool = true
    func perform() async throws -> some IntentResult {
        WidgetCommand.send("toggle-play")
        return .result()
    }
}

struct NextTrackIntent: AppIntent {
    static var title: LocalizedStringResource = "Next Track"
    static var openAppWhenRun: Bool = true
    func perform() async throws -> some IntentResult {
        WidgetCommand.send("next")
        return .result()
    }
}

struct PreviousTrackIntent: AppIntent {
    static var title: LocalizedStringResource = "Previous Track"
    static var openAppWhenRun: Bool = true
    func perform() async throws -> some IntentResult {
        WidgetCommand.send("previous")
        return .result()
    }
}

/// Tap-to-resume lockscreen widget: always plays the last track, never
/// toggles. The app's resume() plays when paused, restores the last
/// played song when nothing is loaded, and is a no-op when already
/// playing -- so a tap on the logo just plays.
struct ResumeLastIntent: AppIntent {
    static var title: LocalizedStringResource = "Play Last Track"
    static var openAppWhenRun: Bool = true
    func perform() async throws -> some IntentResult {
        WidgetCommand.send("resume-last")
        return .result()
    }
}
