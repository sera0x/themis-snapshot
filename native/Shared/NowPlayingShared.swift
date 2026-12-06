import Foundation
import Security
import UIKit

/// The one contract between the app and its widgets. Both targets compile this
/// file: the player writes a small snapshot (and the current cover) into the
/// shared App Group, the widget timeline reads it.
/// The THEMIS server, shared by the app and the widget. The widget
/// target cannot see API.swift, so the base URL lives here.
enum ThemisServer {
    static let baseURL = URL(string: "https://162-35-186-116.sslip.io")!
}

/// The shared keychain channel between the app and the widget.
/// App Groups need a portal registration the free cert does not have;
/// a keychain access group needs none -- the profile already grants
/// 'A9HAF6NT6S.*'. The app writes the now-playing snapshot here on
/// every publish; the widget reads it in getTimeline. No network, no
/// DNS, no device id, no WidgetKit budget burn. The snapshot is
/// ~500 bytes. The cover is stored here too, as a separate small JPEG
/// (~320px, q0.7, ~20-30KB): the widget reads it locally instead of
/// fetching the server /artwork URL over 3G, which is why the artwork
/// kept coming back blank while Apple Music and Spotify showed theirs.
enum ThemisKeychain {
    /// The Keychain access group. The Team prefix is derived at runtime
    /// with a probe item, so a changed signing cert never silently breaks
    /// sharing (a hardcoded Team ID does). Falls back to the literal the
    /// current Chengdu cert uses when the probe cannot run.
    static let accessGroup: String = {
        let probe: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "themis.probe",
            kSecAttrAccount as String: "probe",
            kSecReturnAttributes as String: true,
        ]
        var result: CFTypeRef?
        var status = SecItemCopyMatching(probe as CFDictionary, &result)
        if status == errSecItemNotFound {
            var add = probe
            add.removeValue(forKey: kSecReturnAttributes as String)
            add[kSecValueData as String] = Data("probe".utf8)
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(add as CFDictionary, nil)
            status = SecItemCopyMatching(probe as CFDictionary, &result)
        }
        if status == errSecSuccess,
           let attrs = result as? [String: Any],
           let group = attrs[kSecAttrAccessGroup as String] as? String,
           let prefix = group.split(separator: ".").first {
            return "\(prefix).com.cd-rail.zhct"
        }
        return "A9HAF6NT6S.com.cd-rail.zhct"
    }()
    static let service = "app.themis.player.nowplaying"
    static let account = "nowplaying"
    static let artworkService = "app.themis.player.nowplaying.artwork"
    static let artworkAccount = "artwork"
    /// Widget commands (play/pause/next/previous) from an AppIntent.
    /// The widget extension and the app share only the Keychain, so
    /// an intent writes "<command>:<nonce>:<unix-timestamp>" here and
    /// the app polls it. The timestamp lets the app ignore a command
    /// left over from a previous session (see WidgetCommand.send).
    static let commandService = "app.themis.player.nowplaying.command"
    static let commandAccount = "command"

    /// Write a widget command. The nonce makes every tap distinct so
    /// the app never executes a stale command twice.
    static func saveCommand(_ command: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: commandService,
            kSecAttrAccount as String: commandAccount,
            kSecAttrAccessGroup as String: accessGroup,
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: Data(command.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        var status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = Data(command.utf8)
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            status = SecItemAdd(add as CFDictionary, nil)
        }
        if status != errSecSuccess {
            NSLog("THEMIS keychain save command failed: \(status)")
        }
    }

    static func loadCommand() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: commandService,
            kSecAttrAccount as String: commandAccount,
            kSecAttrAccessGroup as String: accessGroup,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func clearCommand() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: commandService,
            kSecAttrAccount as String: commandAccount,
            kSecAttrAccessGroup as String: accessGroup,
        ]
        SecItemDelete(query as CFDictionary)
    }

    static func save(_ data: Data) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessGroup as String: accessGroup,
        ]
        // AfterFirstUnlock: the widget must read this while the device
        // is locked (home screen / lock screen). The default
        // WhenUnlocked returns errSecInteractionNotAllowed (-25308)
        // there and the widget sees nothing.
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        var status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            status = SecItemAdd(add as CFDictionary, nil)
        }
        if status != errSecSuccess {
            NSLog("THEMIS keychain save snapshot failed: \(status) group=\(accessGroup)")
        }
    }

    static func load() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessGroup as String: accessGroup,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status != errSecSuccess {
            NSLog("THEMIS keychain load snapshot failed: \(status) group=\(accessGroup)")
            return nil
        }
        return result as? Data
    }

    static func clear() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessGroup as String: accessGroup,
        ]
        SecItemDelete(query as CFDictionary)
    }

    /// The cover JPEG for the widget, stored as its own keychain item
    /// so the snapshot JSON stays small. Same access group, so the
    /// widget extension reads it with no entitlement change.
    static func saveArtwork(_ data: Data) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: artworkService,
            kSecAttrAccount as String: artworkAccount,
            kSecAttrAccessGroup as String: accessGroup,
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        var status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            status = SecItemAdd(add as CFDictionary, nil)
        }
        if status != errSecSuccess {
            NSLog("THEMIS keychain save artwork failed: \(status) group=\(accessGroup)")
        }
    }

    static func loadArtwork() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: artworkService,
            kSecAttrAccount as String: artworkAccount,
            kSecAttrAccessGroup as String: accessGroup,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return nil }
        return result as? Data
    }

    static func clearArtwork() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: artworkService,
            kSecAttrAccount as String: artworkAccount,
            kSecAttrAccessGroup as String: accessGroup,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

enum ThemisGroup {
    static let identifier = "group.app.themis.player"
    static let snapshotKey = "themis.nowplaying"
    static let artworkName = "nowplaying.jpg"

    static var defaults: UserDefaults? {
        // If the App Group is not in the signing profile (e.g. re-signed
        // with a different bundle ID), suiteName returns nil and the widget
        // snapshot silently did nothing. Fall back to standard defaults.
        UserDefaults(suiteName: identifier) ?? .standard
    }

    static var container: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }

    static var artworkURL: URL? {
        container?.appendingPathComponent(artworkName)
    }
}

struct NowPlayingSnapshot: Codable, Equatable {
    var title: String
    var artist: String
    var album: String?
    var isPlaying: Bool
    var position: Double
    var duration: Double
    var updatedAt: Date
    var videoId: String?

    init(title: String, artist: String, album: String?, isPlaying: Bool,
         position: Double, duration: Double, updatedAt: Date, videoId: String? = nil) {
        self.title = title
        self.artist = artist
        self.album = album
        self.isPlaying = isPlaying
        self.position = position
        self.duration = duration
        self.updatedAt = updatedAt
        self.videoId = videoId
    }

    /// The keychain is the first channel now (no App Groups on the free
    /// cert); the App Group defaults are the fallback for older builds.
    static func load() -> NowPlayingSnapshot? {
        if let data = ThemisKeychain.load(),
           let snap = try? JSONDecoder().decode(NowPlayingSnapshot.self, from: data) {
            return snap
        }
        guard let data = ThemisGroup.defaults?.data(forKey: ThemisGroup.snapshotKey) else { return nil }
        return try? JSONDecoder().decode(NowPlayingSnapshot.self, from: data)
    }

    static func save(_ snapshot: NowPlayingSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        ThemisKeychain.save(data)
        ThemisGroup.defaults?.set(data, forKey: ThemisGroup.snapshotKey)
    }

    static func clear() {
        ThemisKeychain.clear()
        ThemisGroup.defaults?.removeObject(forKey: ThemisGroup.snapshotKey)
        if let art = ThemisGroup.artworkURL {
            try? FileManager.default.removeItem(at: art)
        }
    }

    /// What to show on the widget's scrub line. Playback only advances between
    /// timeline reloads, so the elapsed time since the snapshot is added while
    /// the track is playing.
    var estimatedPosition: Double {
        guard isPlaying else { return position }
        return min(duration, position + max(0, Date().timeIntervalSince(updatedAt)))
    }

    var fraction: Double {
        guard duration > 1 else { return 0 }
        return min(1, max(0, estimatedPosition / duration))
    }
}

extension UIImage {
    /// Scale down so the longest side is `maxSide`, keeping aspect.
    /// The widget only shows 104pt art; a 320px JPEG keeps the keychain
    /// item small (~20-30KB) and the decode instant.
    func resized(to maxSide: CGFloat) -> UIImage {
        let longest = max(size.width, size.height)
        guard longest > maxSide, longest > 0 else { return self }
        let scale = maxSide / longest
        let newSize = CGSize(width: size.width * scale, height: size.height * scale)
        UIGraphicsBeginImageContextWithOptions(newSize, false, 1)
        defer { UIGraphicsEndImageContext() }
        draw(in: CGRect(origin: .zero, size: newSize))
        return UIGraphicsGetImageFromCurrentImageContext() ?? self
    }
}

/// Writes the snapshot and the cover file. Kept separate from the player so the
/// widget target can compile without AVFoundation.
enum NowPlayingStore {
    static func publish(title: String, artist: String, album: String?,
                        isPlaying: Bool, position: Double, duration: Double,
                        videoId: String? = nil) {
        let snapshot = NowPlayingSnapshot(title: title, artist: artist, album: album,
                                          isPlaying: isPlaying, position: position,
                                          duration: duration, updatedAt: Date(), videoId: videoId)
        NowPlayingSnapshot.save(snapshot)
    }

    static func publishArtwork(_ image: UIImage) {
        // Keychain FIRST. It needs no App Group, so it must never sit
        // behind the App Group container check (artworkURL is nil on the
        // free cert, which used to return before this write ran).
        let small = image.resized(to: 320)
        if let smallData = small.jpegData(compressionQuality: 0.7) {
            ThemisKeychain.saveArtwork(smallData)
        }
        // Optional App Group copy, only when a container exists.
        if let url = ThemisGroup.artworkURL,
           let data = image.jpegData(compressionQuality: 0.82) {
            try? data.write(to: url, options: .atomic)
        }
    }

    static func clear() {
        ThemisKeychain.clearArtwork()
        NowPlayingSnapshot.clear()
    }
}
