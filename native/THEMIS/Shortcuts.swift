import UIKit

/// Home Screen quick actions (long-press the THEMIS icon), Apple Music
/// style: the song that is playing can be liked straight from the Home
/// Screen, plus Play, Search and Liked Songs.
enum ShortcutCenter {
    enum Kind: String {
        case play = "com.themis.play"
        case like = "com.themis.like"
        case search = "com.themis.search"
        case liked = "com.themis.liked"
    }

    /// Rebuild the Home Screen menu for the track that is playing now.
    /// Called when the current track changes and when its liked state
    /// flips, so the Like action always names the right song and the
    /// right state (Add / Remove).
    @MainActor
    static func update() {
        var items: [UIApplicationShortcutItem] = [
            UIApplicationShortcutItem(type: Kind.play.rawValue,
                localizedTitle: "Play",
                localizedSubtitle: nil,
                icon: UIApplicationShortcutIcon(systemImageName: "play.fill"),
                userInfo: nil),
        ]
        if let track = Player.shared.current, let videoId = track.videoId {
            let liked = LibraryState.shared.isLiked(track)
            items.append(UIApplicationShortcutItem(
                type: Kind.like.rawValue,
                localizedTitle: liked ? "Remove from Liked Songs" : "Add to Liked Songs",
                localizedSubtitle: "\(track.title) \u{2022} \(track.artist)",
                icon: UIApplicationShortcutIcon(systemImageName: liked ? "heart.slash.fill" : "heart.fill"),
                userInfo: ["videoId": videoId as NSString]))
        }
        items.append(UIApplicationShortcutItem(type: Kind.search.rawValue,
            localizedTitle: "Search",
            localizedSubtitle: nil,
            icon: UIApplicationShortcutIcon(systemImageName: "magnifyingglass"),
            userInfo: nil))
        items.append(UIApplicationShortcutItem(type: Kind.liked.rawValue,
            localizedTitle: "Liked Songs",
            localizedSubtitle: nil,
            icon: UIApplicationShortcutIcon(systemImageName: "heart.fill"),
            userInfo: nil))
        UIApplication.shared.shortcutItems = items
    }

    /// Run the action the user picked on the Home Screen.
    @MainActor
    static func handle(_ item: UIApplicationShortcutItem) {
        guard let kind = Kind(rawValue: item.type) else { return }
        switch kind {
        case .play:
            Player.shared.resume()
        case .like:
            Task {
                // Cold launch: the last-played track may still be
                // restoring. Wait briefly for it, then like it.
                for _ in 0..<20 where Player.shared.current == nil {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                if let track = Player.shared.current {
                    await LibraryState.shared.toggleLike(track)
                    update()
                }
            }
        case .search:
            Navigation.shared.tab = .search
        case .liked:
            Navigation.shared.tab = .library
        }
    }
}

/// Receives the Home Screen quick action, whether the app was already
/// running or the tap cold-launched it.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        if let item = launchOptions?[.shortcutItem] as? UIApplicationShortcutItem {
            Task { @MainActor in ShortcutCenter.handle(item) }
            return false
        }
        return true
    }

    func application(_ application: UIApplication,
                     performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        Task { @MainActor in ShortcutCenter.handle(shortcutItem) }
        completionHandler(true)
    }

    /// iOS woke the app because a background download finished (or
    /// needs attention). Hand the event to the store: recreating the
    /// session with the same identifier is what makes iOS replay the
    /// pending delegate callbacks, so the finished file gets marked
    /// downloaded instead of lost.
    func application(_ application: UIApplication,
                     handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        if identifier == DownloadStore.backgroundIdentifier {
            Task { @MainActor in
                DownloadStore.shared.handleBackgroundEvents(completionHandler: completionHandler)
            }
        } else {
            completionHandler()
        }
    }
}
