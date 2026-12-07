import Foundation

/// Resolves a YouTube audio URL *on the phone*, the way the working
/// open-source players do (LovelyMusic-iOS, SmartTubeIOS).
///
/// The server resolves from the VPS, so the googlevideo link it hands back
/// is tied to the VPS's IP (`ip=162.35.186.116`) and Google refuses it when
/// the phone (a different IP) tries to play it. Resolving on the phone
/// makes the link belong to the phone, so AVPlayer can actually play it.
///
/// The client that still returns direct, plain googlevideo URLs is
/// ANDROID_VR (Oculus Quest 3), version 1.65.10. ANDROID and WEB return 403
/// or ciphered URLs from the player endpoint — those were the two clients
/// this file used before, which is why the phone's resolve kept failing and
/// falling back to the server proxy. Two details matter and both are
/// required:
///   1. The body must include playbackContext.html5Preference =
///      HTML5_PREF_WANTS, or YouTube returns SABR-only URLs that AVPlayer
///      cannot play.
///   2. The googlevideo CDN validates the User-Agent, Origin and Referer on
///      the stream URL itself. The returned `headers` must be injected into
///      the AVURLAsset (AVURLAssetHTTPHeaderFieldsKey); handing AVPlayer a
///      bare URL makes it send Apple's default UA and Google can 403 it.
///
/// Falls back to VISIONOS (yt-dlp's current first-choice JS-less client,
/// also no PO token) if ANDROID_VR fails, then nil and the caller uses the
/// server proxy. Never returns a signatureCipher URL (no deciphering).
enum OnDeviceResolver {
    /// The headers the player must send when it fetches this URL.
    struct Resolved {
        let url: URL
        let headers: [String: String]
    }

    private static let vrVersion = "1.65.10"
    private static let vrUA = "com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip"
    private static let safariUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.5 Safari/605.1.15"
    private static let visionVersion = "1.02"
    private static let visionUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"

    // 1.17dr: the resolve used to wait for a full YouTube watch page (a
    // megabyte on 3G, 15 s timeout) BEFORE the small player request, then
    // try the two clients one after the other. Now: no watch page on the
    // fast path, both clients race, results are cached until their own
    // expiry, and callers share one request per track (seven call sites
    // in Player ask for the same videoId).
    private static let state = NSLock()
    private static var cache: [String: (resolved: Resolved, expires: Date)] = [:]
    private static var inflight: [String: Task<Resolved?, Never>] = [:]
    private static var visitorData: String? = UserDefaults.standard.string(forKey: "odr.visitorData")

    static func resolve(videoId: String, quality: String) async -> Resolved? {
        let key = videoId + "|" + quality
        let task: Task<Resolved?, Never> = state.withLock {
            if let hit = cache[key], hit.expires > Date() {
                let value: Resolved? = hit.resolved
                return Task<Resolved?, Never> { value }
            }
            if let running = inflight[key] { return running }
            let started = Task<Resolved?, Never> { await resolveUncached(videoId: videoId, quality: quality) }
            inflight[key] = started
            return started
        }
        let result = await task.value
        state.withLock {
            inflight[key] = nil
            if let r = result { cache[key] = (r, expiry(of: r.url)) }
        }
        return result
    }

    // MARK: - YouTube search (Day 1, 2026-12-07)

    /// Search YouTube directly from the phone (youtubei v1/search), using
    /// the user's own YouTube login when signed in -- the same auth the
    /// player resolve already sends. The server's YouTube Music search is
    /// dead (its headers file is missing, and restoring it would mean
    /// YouTube cookies on the server, which the user ruled out), and the
    /// local catalogue is only ~16k tracks, so a song outside it never
    /// appears in search. This runs alongside the local search and the
    /// app merges the two: local results first, YouTube results after.
    /// Returns [] on any failure (wave, signed out, parse) so the local
    /// search is never slowed or broken by it.
    static func search(query: String, limit: Int = 10) async -> [Track] {
        let vd = state.withLock { visitorData }
        var clientDict: [String: Any] = [
            "clientName": "WEB", "clientVersion": "2.20240101.00.00",
            "hl": "en", "gl": "US",
        ]
        if let vd { clientDict["visitorData"] = vd }
        let body: [String: Any] = [
            "context": ["client": clientDict],
            "query": query,
        ]
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/search?prettyPrint=false"),
              let data = try? JSONSerialization.data(withJSONObject: body) else { return [] }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("2", forHTTPHeaderField: "X-Youtube-Client-Name")
        request.setValue("2.20240101.00.00", forHTTPHeaderField: "X-Youtube-Client-Version")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue(safariUA, forHTTPHeaderField: "User-Agent")
        if let vd { request.setValue(vd, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        let auth = await MainActor.run {
            (YouTubeAuth.shared.cookieHeader,
             YouTubeAuth.shared.authorizationHeader,
             YouTubeAuth.shared.isSignedIn)
        }
        if let cookie = auth.0 {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        } else {
            request.setValue("PREF=hl=en&tz=UTC; SOCS=CAI", forHTTPHeaderField: "Cookie")
        }
        if let authorization = auth.1 {
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
        }
        if auth.2 {
            request.setValue("0", forHTTPHeaderField: "X-Goog-AuthUser")
        }
        request.httpBody = data
        request.timeoutInterval = 12
        guard let (payload, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else { return [] }
        return parseSearchResults(json, limit: limit)
    }

    /// Walk the search response for videoRenderer dicts (they sit deep
    /// inside sectionListRenderer/itemSectionRenderer). Each becomes a
    /// Track: id "yt:<videoId>" so it never collides with a catalogue id.
    private static func parseSearchResults(_ json: [String: Any], limit: Int) -> [Track] {
        var out: [Track] = []
        var seen: Set<String> = []
        func runsText(_ node: [String: Any]?, key: String) -> String {
            guard let runs = node?[key] as? [String: Any],
                  let arr = runs["runs"] as? [[String: Any]] else { return "" }
            return arr.compactMap { $0["text"] as? String }.joined()
        }
        func walk(_ node: Any) {
            guard out.count < limit else { return }
            if let dict = node as? [String: Any] {
                if let vr = dict["videoRenderer"] as? [String: Any],
                   let videoId = vr["videoId"] as? String, !videoId.isEmpty,
                   !seen.contains(videoId) {
                    seen.insert(videoId)
                    let title = runsText(vr, key: "title")
                    let artist = runsText(vr, key: "longBylineText")
                    var thumb: String? = nil
                    if let t = vr["thumbnail"] as? [String: Any],
                       let thumbs = t["thumbnails"] as? [[String: Any]],
                       let last = thumbs.last?["url"] as? String {
                        thumb = last
                    }
                    var durationMs: Int? = nil
                    if let len = vr["lengthText"] as? [String: Any],
                       let simple = len["simpleText"] as? String {
                        let parts = simple.split(separator: ":").compactMap { Int($0) }
                        if parts.count == 2 {
                            durationMs = (parts[0] * 60 + parts[1]) * 1000
                        } else if parts.count == 3 {
                            durationMs = ((parts[0] * 60 + parts[1]) * 60 + parts[2]) * 1000
                        }
                    }
                    if !title.isEmpty {
                        out.append(Track(id: "yt:" + videoId, videoId: videoId,
                                         title: title, artist: artist.isEmpty ? "YouTube" : artist,
                                         durationMs: durationMs, thumbnail: thumb))
                    }
                }
                for v in dict.values { walk(v) }
            } else if let arr = node as? [Any] {
                for v in arr { walk(v) }
            }
        }
        walk(json)
        return out
    }

    /// googlevideo links carry their own `expire` (epoch seconds).
    private static func expiry(of url: URL) -> Date {
        if let e = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "expire" })?.value,
           let t = TimeInterval(e) {
            return Date(timeIntervalSince1970: t - 600)
        }
        return Date().addingTimeInterval(3600)
    }

    private static func resolveUncached(videoId: String, quality: String) async -> Resolved? {
        let wantItag = quality == "low" ? 139 : 140
        let started = Date()
        var result = await race(videoId: videoId, wantItag: wantItag)
        if result == nil, visitorData == nil {
            // Both clients failed and we have no visitor id yet: only now
            // pay for the heavy watch page, once, and try again.
            await fetchVisitorData()
            if visitorData != nil { result = await race(videoId: videoId, wantItag: wantItag) }
        }
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        if result != nil {
            PlaybackDiag.bump("resolve-ok")
            PlaybackDiag.note("resolved \(videoId) in \(ms) ms")
        } else {
            PlaybackDiag.bump("resolve-fail")
            PlaybackDiag.note("resolve failed for \(videoId) after \(ms) ms")
        }
        return result
    }

    /// Both clients at once; the first good answer wins.
    private static func race(videoId: String, wantItag: Int) async -> Resolved? {
        await withTaskGroup(of: Resolved?.self) { group in
            group.addTask { await attempt(videoId: videoId, wantItag: wantItag, vr: true) }
            group.addTask { await attempt(videoId: videoId, wantItag: wantItag, vr: false) }
            for await r in group {
                if let r { group.cancelAll(); return r }
            }
            return nil
        }
    }

    // MARK: - visitor data (fallback only)

    private static func fetchVisitorData() async {
        guard let url = URL(string: "https://www.youtube.com/watch?v=aqz-KE-bpKQ&bpctr=9999999999&has_verified=1") else { return }
        var request = URLRequest(url: url)
        request.setValue(safariUA, forHTTPHeaderField: "User-Agent")
        request.setValue("PREF=hl=en&tz=UTC; SOCS=CAI", forHTTPHeaderField: "Cookie")
        request.timeoutInterval = 20
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return }
        let body = String(data: data, encoding: .utf8) ?? ""
        if let vd = extract(body, after: "\"visitorData\":\"", until: "\"") { remember(vd) }
    }

    private static func remember(_ vd: String) {
        guard !vd.isEmpty else { return }
        state.withLock { visitorData = vd }
        UserDefaults.standard.set(vd, forKey: "odr.visitorData")
    }

    private static func extract(_ text: String, after marker: String, until terminator: Character) -> String? {
        guard let start = text.range(of: marker)?.upperBound else { return nil }
        let rest = text[start...]
        guard let end = rest.firstIndex(of: terminator) else { return nil }
        let value = String(rest[..<end])
        return value.isEmpty ? nil : value
    }

    // MARK: - Player request

    private static func attempt(videoId: String, wantItag: Int, vr: Bool) async -> Resolved? {
        let tag = vr ? "VR" : "VISION"
        let client: [String: Any]
        let userAgent: String
        let clientName: String
        let clientVersion: String
        if vr {
            client = [
                "clientName": "ANDROID_VR", "clientVersion": vrVersion,
                "deviceMake": "Oculus", "deviceModel": "Quest 3",
                "osName": "Android", "osVersion": "12L", "androidSdkVersion": 32,
                "hl": "en", "gl": "US",
            ]
            userAgent = vrUA
            clientName = "28"
            clientVersion = vrVersion
        } else {
            client = [
                "clientName": "VISIONOS", "clientVersion": visionVersion,
                "deviceMake": "Apple", "deviceModel": "Vision Pro",
                "osName": "iOS", "osVersion": "26.0",
                "hl": "en", "gl": "US",
            ]
            userAgent = visionUA
            clientName = "101"
            clientVersion = visionVersion
        }
        let vd = state.withLock { visitorData }
        var clientDict = client
        if let vd { clientDict["visitorData"] = vd }
        let body: [String: Any] = [
            "videoId": videoId,
            "context": ["client": clientDict],
            "playbackContext": ["contentPlaybackContext": [
                "html5Preference": "HTML5_PREF_WANTS",
            ]],
            "racyCheckOk": true,
            "contentCheckOk": true,
        ]
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false"),
              let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(clientName, forHTTPHeaderField: "X-Youtube-Client-Name")
        request.setValue(clientVersion, forHTTPHeaderField: "X-Youtube-Client-Version")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let vd { request.setValue(vd, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        // (1.17ds) Per-user YouTube login: when signed in, send the
        // account's cookies + SAPISIDHASH instead of the anonymous
        // static cookie, so YouTube treats the request as the user's
        // own instead of a datacenter bot. Anonymous when signed out.
        let auth = await MainActor.run {
            (YouTubeAuth.shared.cookieHeader,
             YouTubeAuth.shared.authorizationHeader,
             YouTubeAuth.shared.isSignedIn)
        }
        if let cookie = auth.0 {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        } else {
            request.setValue("PREF=hl=en&tz=UTC; SOCS=CAI", forHTTPHeaderField: "Cookie")
        }
        if let authorization = auth.1 {
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
        }
        if auth.2 {
            request.setValue("0", forHTTPHeaderField: "X-Goog-AuthUser")
        }
        request.httpBody = data
        request.timeoutInterval = 20

        let payload: Data
        let response: URLResponse
        do {
            (payload, response) = try await URLSession.shared.data(for: request)
        } catch {
            if (error as? URLError)?.code != .cancelled {
                PlaybackDiag.noteResolve(tag, "request failed: \((error as NSError).code) \(error.localizedDescription)")
            }
            return nil
        }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            PlaybackDiag.noteResolve(tag, "HTTP \(http.statusCode)")
            return nil
        }
        guard let json = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
            PlaybackDiag.noteResolve(tag, "unreadable answer")
            return nil
        }
        // Keep the visitor id YouTube hands back: later requests reuse it
        // (and it survives a relaunch) with no watch-page fetch.
        if let ctx = json["responseContext"] as? [String: Any],
           let fresh = ctx["visitorData"] as? String, fresh != vd { remember(fresh) }
        if let playability = json["playabilityStatus"] as? [String: Any],
           let status = playability["status"] as? String, status != "OK" {
            let reason = (playability["reason"] as? String) ?? ""
            PlaybackDiag.noteResolve(tag, "\(status) \(reason)")
            return nil
        }
        guard let streaming = json["streamingData"] as? [String: Any],
              let formats = streaming["adaptiveFormats"] as? [[String: Any]] else {
            PlaybackDiag.noteResolve(tag, "no streamingData")
            return nil
        }
        // AAC only: AVPlayer cannot play Opus-in-WebM.
        let audio = formats.filter { ($0["mimeType"] as? String ?? "").contains("audio/mp4") }
        let pick = audio.first { ($0["itag"] as? Int) == wantItag }
            ?? audio.first { ($0["itag"] as? Int) == 140 }
            ?? audio.first { ($0["itag"] as? Int) == 139 }
            ?? audio.first { ($0["itag"] as? Int) == 141 }
            ?? audio.first
        guard let chosen = pick else {
            PlaybackDiag.noteResolve(tag, "no AAC format")
            return nil
        }
        guard let link = chosen["url"] as? String, let streamURL = URL(string: link) else {
            PlaybackDiag.noteResolve(tag, "ciphered (no plain url)")
            return nil
        }
        PlaybackDiag.noteResolve(tag, "ok itag \(chosen["itag"] as? Int ?? 0)" + (auth.2 ? " auth" : ""))
        // The CDN checks these against the client that asked for the URL.
        let headers = [
            "User-Agent": userAgent,
            "Origin": "https://www.youtube.com",
            "Referer": "https://www.youtube.com/",
        ]
        return Resolved(url: streamURL, headers: headers)
    }
}
