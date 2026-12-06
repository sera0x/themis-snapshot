import Foundation
import SwiftUI
import WebKit
import CryptoKit
import Observation
import Security

/// Per-user YouTube login (1.17ds): the phone resolves for itself, and a
/// signed-in account is far less likely to hit YouTube's bot-checks than
/// an anonymous request. Optional, never forced; the server proxy stays
/// the fallback either way. The server never sees these cookies -- they
/// live in the app's Keychain and are only sent from the phone.
@MainActor
@Observable
final class YouTubeAuth {
    static let shared = YouTubeAuth()

    private static let service = "app.themis.player.youtube"
    private static let account = "youtube-auth"
    private static let wantedCookies = ["SID", "HSID", "SSID", "APISID", "SAPISID"]

    /// The auth cookies harvested from the login WebView, keyed by name.
    private(set) var cookies: [String: String] = [:]
    /// When the sign-in was saved.
    private(set) var signedInDate: Date?

    var isSignedIn: Bool { cookies["SAPISID"] != nil && !cookies.isEmpty }

    var signedInDateText: String? {
        guard let signedInDate else { return nil }
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f.string(from: signedInDate)
    }

    /// Cookies for youtubei requests: the auth cookies plus the static
    /// PREF/SOCS pair the anonymous path already sent.
    var cookieHeader: String? {
        guard isSignedIn else { return nil }
        let parts = cookies.map { "\($0.key)=\($0.value)" } + ["PREF=hl=en&tz=UTC", "SOCS=CAI"]
        return parts.joined(separator: "; ")
    }

    /// SAPISIDHASH Authorization header, the way YouTube's own web
    /// client authenticates: SHA1 of "<timestamp> <SAPISID>".
    var authorizationHeader: String? {
        guard let sapisid = cookies["SAPISID"] else { return nil }
        let ts = Int(Date().timeIntervalSince1970)
        let input = "\(ts) \(sapisid)"
        let digest = Insecure.SHA1.hash(data: Data(input.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "SAPISIDHASH \(ts)_\(hex)"
    }

    private init() { load() }

    // MARK: - Keychain

    private struct Stored: Codable {
        let cookies: [String: String]
        let date: Date
    }

    private func load() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account,
            kSecAttrAccessGroup as String: ThemisKeychain.accessGroup,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        cookies = stored.cookies
        signedInDate = stored.date
    }

    func save(cookies: [String: String]) {
        self.cookies = cookies
        self.signedInDate = Date()
        guard let data = try? JSONEncoder().encode(Stored(cookies: cookies, date: signedInDate ?? Date())) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account,
            kSecAttrAccessGroup as String: ThemisKeychain.accessGroup,
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        if SecItemUpdate(query as CFDictionary, attrs as CFDictionary) != errSecSuccess {
            var add = query
            add.merge(attrs) { _, new in new }
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    func signOut() {
        cookies = [:]
        signedInDate = nil
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account,
            kSecAttrAccessGroup as String: ThemisKeychain.accessGroup,
        ]
        SecItemDelete(query as CFDictionary)
        // Drop the WebView's YouTube/Google cookies too, so a later
        // sign-in starts clean.
        let store = WKWebsiteDataStore.default()
        store.httpCookieStore.getAllCookies { cookies in
            for cookie in cookies where cookie.domain.contains("youtube.com") || cookie.domain.contains("google.com") {
                store.httpCookieStore.delete(cookie)
            }
        }
    }

    // MARK: - Harvest

    /// Read the wanted cookies out of the login WebView's cookie store.
    /// Returns true when a SAPISID (a real sign-in) was found.
    func harvest() async -> Bool {
        let store = WKWebsiteDataStore.default()
        let all: [HTTPCookie] = await withCheckedContinuation { cont in
            store.httpCookieStore.getAllCookies { cont.resume(returning: $0) }
        }
        var found: [String: String] = [:]
        for cookie in all where Self.wantedCookies.contains(cookie.name) {
            if cookie.domain.contains("youtube.com") || cookie.domain.contains("google.com") {
                found[cookie.name] = cookie.value
            }
        }
        guard found["SAPISID"] != nil else { return false }
        save(cookies: found)
        return true
    }
}

/// The YouTube sign-in sheet: a WebView on Google's sign-in page.
/// Cookies are harvested when a page finishes and from the Done
/// button; a SAPISID means the sign-in worked.
struct YouTubeLoginView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var bridge = YouTubeLoginBridge()

    var body: some View {
        NavigationStack {
            YouTubeLoginWebView(bridge: bridge)
                .navigationTitle("Sign in with YouTube")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            Task {
                                if await YouTubeAuth.shared.harvest() { dismiss() }
                            }
                        }
                    }
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
        }
        .onChange(of: bridge.signedIn) { _, signedIn in
            if signedIn { dismiss() }
        }
    }
}

@Observable
final class YouTubeLoginBridge {
    var signedIn = false
}

private struct YouTubeLoginWebView: UIViewRepresentable {
    var bridge: YouTubeLoginBridge

    func makeUIView(context: Context) -> WKWebView {
        let webView = WKWebView()
        webView.navigationDelegate = context.coordinator
        let url = URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https://www.youtube.com/")!
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(bridge: bridge) }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var bridge: YouTubeLoginBridge
        init(bridge: YouTubeLoginBridge) { self.bridge = bridge }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor in
                if await YouTubeAuth.shared.harvest() {
                    bridge.signedIn = true
                }
            }
        }
    }
}
