import Foundation

enum APIError: Error, LocalizedError {
    case unauthorized
    case status(Int)
    case message(String)
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .unauthorized: return "Not signed in"
        case .status(let code): return "Server returned \(code)"
        case .message(let text): return text
        case .transport(let message): return message
        }
    }
}

struct AuthConfig: Decodable {
    let google: Bool
    let email: Bool
}

struct EmailVerifyResult: Decodable {
    let ok: Bool
    let newAccount: Bool

    enum CodingKeys: String, CodingKey {
        case ok
        case newAccount = "new_account"
    }
}

/// Thin client over the existing FastAPI backend. The recommendation engine,
/// the yt-dlp resolver and the database all stay where they are; this app is
/// a native face on the same JSON API the web player uses.
final class API: @unchecked Sendable {
    static let shared = API()

    static let base = URL(string: "https://162-35-186-116.sslip.io")!

    private let session: URLSession

    private init() {
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = .shared
        config.httpShouldSetCookies = true
        config.httpCookieAcceptPolicy = .always
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: config)
    }

    // MARK: - Session

    /// The signed session token. AVPlayer has no cookie jar of its own, so the
    /// media URL carries the same token the web build keeps in a cookie.
    nonisolated static func sessionToken() -> String? {
        let cookies = HTTPCookieStorage.shared.cookies ?? []
        // The server quotes the cookie when the token's base64 payload
        // ends with "=" padding, and iOS keeps the quotes -- a quoted
        // token 401s /audio. Strip them here (the server also strips
        // them now, but a clean token is the right thing to send).
        return cookies.first { $0.name == "themis_session" && !$0.value.isEmpty }?
            .value.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
    }

    nonisolated static func clearSession() {
        for cookie in HTTPCookieStorage.shared.cookies ?? [] where cookie.name == "themis_session" {
            HTTPCookieStorage.shared.deleteCookie(cookie)
        }
    }

    // MARK: - URLs

    /// Upgrade a YouTube thumbnail URL to the highest resolution.
    /// Genre covers come back as mqdefault (320x180); maxres is 1280x720.
    /// Returns the original URL unchanged when it is not a YouTube thumb.
    static func hiResThumb(_ urlString: String?) -> URL? {
        guard let urlString else { return nil }
        let hi = urlString
            .replacingOccurrences(of: "mqdefault.jpg", with: "maxresdefault.jpg")
            .replacingOccurrences(of: "hqdefault.jpg", with: "maxresdefault.jpg")
        return URL(string: hi)
    }

    nonisolated static func artURL(videoId: String, size: Int) -> URL? {
        // Web loads the cover straight from the CDN -- no server round
        // trip, no PIL processing on the 1-CPU VPS. The frame crops it
        // to square on display, so the server's /artwork trim is not
        // needed on the hot path.
        //
        // hqdefault is only 480x360, so a full-screen player or the
        // lockscreen upscales a 360px square and it looks soft next to
        // Apple Music's art. maxresdefault is 1280x720 (720px square
        // after the crop) -- much sharper. Small rows keep the lighter
        // file. A video with no maxres 404s and the caller's fallback
        // chain (thumbnailHD / thumbnail) covers it.
        if size >= 640 {
            return URL(string: "https://i.ytimg.com/vi/\(videoId)/maxresdefault.jpg")
        }
        return URL(string: "https://i.ytimg.com/vi/\(videoId)/hqdefault.jpg")
    }

    /// What AVPlayer should load. `kind=m4a` because AVFoundation decodes AAC
    /// but not Opus-in-WebM, and yt-dlp's Opus rendition is the default for a
    /// browser user agent.
    nonisolated static func audioURL(videoId: String, quality: String = "high") -> URL? {
        var components = URLComponents(url: base.appendingPathComponent("audio"),
                                       resolvingAgainstBaseURL: false)
        var items = [
            URLQueryItem(name: "video_id", value: videoId),
            URLQueryItem(name: "kind", value: "m4a"),
            URLQueryItem(name: "quality", value: quality),
            // No direct=1: the phone gets the Google address fine but its
            // AVPlayer never plays from it (carrier path to googlevideo
            // stalls), so the song sits at 0:00. The VPS proxy returns
            // real audio bytes and is the reliable path for this phone.
        ]
        if let token = sessionToken() {
            items.append(URLQueryItem(name: "t", value: token))
        }
        components?.queryItems = items
        return components?.url
    }

    /// A square crop of any allowed artwork source. Used for Apple's animated
    /// cover poster, which is far sharper than a video thumbnail.
    nonisolated static func artURL(src: String, size: Int) -> URL? {
        var components = URLComponents(url: base.appendingPathComponent("artwork"),
                                       resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "src", value: src),
            URLQueryItem(name: "size", value: String(max(64, min(size, 1280)))),
        ]
        return components?.url
    }

    nonisolated static func motionArtURL(artist: String, album: String, title: String = "") -> URL? {
        var components = URLComponents(url: base.appendingPathComponent("motion-art"),
                                       resolvingAgainstBaseURL: false)
        var items = [
            URLQueryItem(name: "artist", value: artist),
            URLQueryItem(name: "album", value: album),
        ]
        // The server resolves the album from the title when the track
        // has none (downloads, radio rows, null-album DB rows), so the
        // track's real animated cover is found either way.
        if !title.isEmpty {
            items.append(URLQueryItem(name: "title", value: title))
        }
        components?.queryItems = items
        return components?.url
    }

    /// What sign-in methods this server actually offers.
    func authConfig() async throws -> AuthConfig {
        try await get("auth/config")
    }

    /// The URL to open for Google sign-in. `native=1` makes the callback return
    /// to `themis://auth?t=…` instead of setting a browser-only cookie.
    nonisolated static func googleAuthURL() -> URL? {
        var components = URLComponents(url: base.appendingPathComponent("auth/google"),
                                       resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "native", value: "1")]
        return components?.url
    }

    /// Pop a session that arrived as a URL token (Google sign-in) into the
    /// shared cookie jar, so every later request and AVPlayer see it.
    static func adoptSession(token: String) {
        guard let host = base.host else { return }
        let props: [HTTPCookiePropertyKey: Any] = [
            .name: "themis_session",
            .value: token,
            .domain: host,
            .path: "/",
            .secure: "TRUE",
            .expires: Date().addingTimeInterval(60 * 60 * 24 * 30),
        ]
        guard let cookie = HTTPCookie(properties: props) else { return }
        HTTPCookieStorage.shared.setCookie(cookie)
    }

    // MARK: - Calls

    func login(username: String, password: String) async throws {
        let _: EmptyReply = try await post("auth/password", body: ["username": username, "password": password])
        try requireSession()
    }

    func startEmailCode(email: String, purpose: String = "login") async throws {
        let _: EmptyReply = try await post("auth/email/start", body: ["email": email, "purpose": purpose])
    }

    func verifyEmailCode(email: String, code: String,
                         purpose: String = "login", name: String? = nil,
                         password: String? = nil) async throws -> EmailVerifyResult {
        var body: [String: Any] = ["email": email, "code": code, "purpose": purpose]
        if let name, !name.isEmpty { body["name"] = name }
        if let password, !password.isEmpty { body["password"] = password }
        let result: EmailVerifyResult = try await post("auth/email/verify", body: body)
        try requireSession()
        return result
    }

    private func requireSession() throws {
        // The cookie arrives on the sign-in response; URLSession only keeps it
        // when the server offers a path/expiry, so verify it landed.
        if Self.sessionToken() == nil {
            throw APIError.transport("Signed in, but the session was not saved. Try again.")
        }
    }

    /// Rename the account. Returns the stored name (server trims and caps it).
    func updateDisplayName(_ name: String) async throws -> String {
        struct Reply: Decodable { let display_name: String }
        let reply: Reply = try await patch("account", body: ["display_name": name])
        return reply.display_name
    }

    /// Playlists already in the linked YouTube Music account.
    func ytmusicPlaylists() async throws -> YtPlaylistPayload {
        try await get("ytmusic/library/playlists", query: [
            URLQueryItem(name: "limit", value: "50"),
        ])
    }

    /// Pull one of those playlists into the local library; no link needed.
    func importYtPlaylist(id: String) async throws -> YtImportPayload {
        try await post("ytmusic/playlist/import", body: ["url": id])
    }

    /// Import a playlist from a pasted Spotify / Apple Music / Deezer / YouTube
    /// Music link. The server reads the link and matches each song, then the
    /// app polls `importStatus` for progress.
    func importLink(url: String) async throws -> ImportJob {
        try await post("import/link", body: ["url": url])
    }

    func importStatus(jobId: String) async throws -> ImportJob {
        try await get("import/link/\(jobId)")
    }

    /// Find public Deezer playlists or albums by name. Importing is a search
    /// and a tap; there is no link to hunt down and no account to link.
    func deezerSearch(_ text: String, kind: String) async throws -> [DeezerResult] {
        let payload: DeezerSearchPayload = try await get("import/deezer/search", query: [
            URLQueryItem(name: "q", value: text),
            URLQueryItem(name: "kind", value: kind),
        ])
        return payload.results
    }

    /// Start importing one Deezer result picked from that search.
    func importDeezer(kind: String, id: String, name: String?) async throws -> ImportJob {
        var body: [String: Any] = ["kind": kind, "id": id]
        if let name, !name.isEmpty { body["name"] = name }
        return try await post("import/deezer", body: body)
    }

    /// Which services can transfer music in, and how each one is authorized.
    func importServices() async throws -> [ImportService] {
        let payload: ImportServicesPayload = try await get("import/services")
        return payload.services
    }

    // MARK: - Taste match, collaboration, generated playlists

    /// The listener's reusable share code for comparing taste with a friend.
    func tasteLink() async throws -> TasteLinkPayload {
        try await post("taste/link", body: [:])
    }

    func tasteMatch(code: String) async throws -> TasteMatch {
        try await get("taste/\(code)")
    }

    /// Turn sharing on for a playlist and get its invite code.
    func collabInvite(playlistId: String) async throws -> CollabInvite {
        try await post("playlists/\(playlistId)/collab", body: [:])
    }

    func collabPreview(code: String) async throws -> CollabPreview {
        try await get("collab/\(code)")
    }

    func joinCollab(code: String) async throws -> PlaylistSummary {
        try await post("collab/join", body: ["code": code])
    }

    /// Ask the server to build a playlist from one artist's catalogue.
    func playlistFromArtist(_ artist: String, name: String? = nil) async throws -> PlaylistSummary {
        var body: [String: Any] = ["artist": artist, "limit": 20]
        if let name, !name.isEmpty { body["name"] = name }
        return try await post("playlists/from-artist", body: body)
    }

    func setCoverPreset(playlistId: String, preset: String) async throws -> PlaylistSummary {
        try await post("playlists/\(playlistId)/cover", body: ["preset": preset])
    }

    func uploadCover(playlistId: String, image: Data) async throws -> PlaylistSummary {
        let encoded = image.base64EncodedString()
        return try await post("playlists/\(playlistId)/cover", body: ["image": encoded])
    }

    /// Upload a profile picture. Returns {"picture": "/avatar/<user>.jpg?v=..."}.
    func uploadAvatar(image: Data) async throws -> [String: String] {
        let encoded = image.base64EncodedString()
        return try await post("profile/avatar", body: ["image": encoded])
    }

    func clearCover(playlistId: String) async throws -> PlaylistSummary {
        try await post("playlists/\(playlistId)/cover", body: [String: Any]())
    }

    /// Resolve the server's relative cover path (and leave presets/remote
    /// thumbnails alone).
    nonisolated static func mediaURL(_ path: String?) -> URL? {
        guard let path, !path.isEmpty, !path.hasPrefix("preset:") else { return nil }
        if path.hasPrefix("http://") || path.hasPrefix("https://") {
            return URL(string: path)
        }
        return URL(string: path, relativeTo: base)?.absoluteURL
    }

    // MARK: - Likes and playlists

    struct LikesPayload: Decodable {
        let items: [Track]
    }

    /// The video ids currently in Liked Songs.
    func likedVideoIds() async throws -> Set<String> {
        let payload: LikesPayload = try await get("likes")
        return Set(payload.items.compactMap { $0.videoId })
    }

    /// The heart: adds when absent, removes when present. Returns the new state.
    func toggleLike(_ track: Track) async throws -> Bool {
        // The server answers {"liked": true|false, "count": …}.
        struct Reply: Decodable { let liked: Bool? }
        var body: [String: Any] = ["video_id": track.videoId ?? ""]
        body["title"] = track.title
        body["artist"] = track.artist
        if let album = track.album, !album.isEmpty { body["album"] = album }
        if let ms = track.durationMs { body["duration_ms"] = ms }
        let reply: Reply = try await post("likes", body: body)
        return reply.liked ?? true
    }

    /// Like (or unlike) a whole album / playlist in one request.
    func setLiked(_ tracks: [Track], liked: Bool) async throws {
        struct Reply: Decodable { let liked: Bool? }
        let items: [[String: Any]] = tracks.compactMap { t in
            guard let vid = t.videoId, !vid.isEmpty else { return nil }
            var item: [String: Any] = ["video_id": vid, "title": t.title, "artist": t.artist]
            if let album = t.album, !album.isEmpty { item["album"] = album }
            if let ms = t.durationMs { item["duration_ms"] = ms }
            return item
        }
        let _: Reply = try await post("likes/batch", body: ["tracks": items, "like": liked])
    }

    func createPlaylist(name: String) async throws -> PlaylistSummary {
        try await post("playlists", body: ["name": name])
    }

    /// Save a genre as a playlist (POST /genre/playlist). Creates or
    /// refreshes the user's kind="genre" playlist with 30 fresh station
    /// tracks; the server re-pulls it daily so new songs arrive.
    func genrePlaylist(genre: String) async throws -> PlaylistSummary {
        try await post("genre/playlist", body: ["genre": genre])
    }

    func addToPlaylist(id: String, track: Track) async throws {
        var body: [String: Any] = ["video_id": track.videoId ?? ""]
        body["title"] = track.title
        body["artist"] = track.artist
        if let album = track.album, !album.isEmpty { body["album"] = album }
        if let ms = track.durationMs { body["duration_ms"] = ms }
        let _: [String: AnyDecodable] = try await post("playlists/\(id)/tracks", body: body)
    }

    func logout() {
        Self.clearSession()
    }

    func me() async throws -> Me {
        try await get("me")
    }

    /// A genre's own page: the server's /genre/station returns the
    /// genre's most-played tracks plus YouTube Music's genre results.
    /// Tapping a genre card opens this station instead of a text search
    /// for the genre word (which matched any song with the word in it).
    func genreStation(genre: String, limit: Int = 30) async throws -> [Track] {
        struct Response: Decodable {
            let available: Bool
            let items: [Track]?
        }
        let payload: Response = try await get("genre/station", query: [
            URLQueryItem(name: "genre", value: genre),
            URLQueryItem(name: "limit", value: String(limit)),
        ])
        return payload.items ?? []
    }

    func genres() async throws -> [GenreBrowseItem] {
        // The web's search empty state is a genre grid from GET /genres:
        // each item is a family with its track count and a cover.
        let payload: GenreBrowsePayload = try await get("genres")
        return payload.items ?? []
    }

    func home(userId: String) async throws -> [Shelf] {
        let payload: HomePayload = try await get("personal/home", query: [
            URLQueryItem(name: "user_id", value: userId),
            URLQueryItem(name: "k", value: "20"),
        ])
        return payload.shelves.filter { !$0.items.isEmpty || !($0.artists ?? []).isEmpty }
    }

    /// Endless Home: the next page of "More from <artist>" shelves from
    /// GET /personal/home/more. `offset` counts seeds (followed artists,
    /// then artists of liked songs), not shelves; each page serves seeds
    /// [offset, offset+k). `hasMore` says whether another page exists.
    func homeMore(userId: String, offset: Int, k: Int = 3) async throws -> HomeMorePayload {
        try await get("personal/home/more", query: [
            URLQueryItem(name: "user_id", value: userId),
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(name: "k", value: String(k)),
        ])
    }

    // MARK: - Stage 4: Spotify placements

    func smart() async throws -> [SmartList] {
        struct Response: Decodable { let lists: [SmartList] }
        let response: Response = try await get("smart")
        return response.lists
    }

    func smartPlaylist(key: String) async throws -> SmartPayload {
        try await get("smart/\(key)")
    }

    /// POST /follows/toggle, the web artist page's Follow button. Returns
    /// whether the artist is followed now.
    func toggleFollow(name: String) async throws -> Bool {
        struct Reply: Decodable { let following: Bool }
        var request = URLRequest(url: Self.base.appendingPathComponent("follows/toggle"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["name": name])
        let (data, response) = try await perform(request)
        try Self.validate(data: data, response: response)
        return try JSONDecoder().decode(Reply.self, from: data).following
    }

    func follows() async throws -> [FollowSummary] {
        struct Response: Decodable { let follows: [FollowSummary] }
        let response: Response = try await get("follows")
        return response.follows
    }

    /// The onboarding grid: the account's most-listened artists, from
    /// GET /explore/artists — the same endpoint the web login wall and the
    /// web onboarding grid use (subscriptions + history, charts as fallback).
    func exploreArtists(limit: Int = 30) async throws -> [ExploreArtist] {
        let payload: ExploreArtistsPayload = try await get("explore/artists", query: [
            URLQueryItem(name: "limit", value: String(limit)),
        ])
        return payload.items.filter { !$0.name.isEmpty }
    }

    /// POST /auth/onboarding: the picked seed artists. The server marks the
    /// account onboarded, stores the names, and follows each artist.
    func submitOnboarding(artists: [String]) async throws {
        struct Reply: Decodable { let ok: Bool? }
        let _: Reply = try await post("auth/onboarding", body: ["artists": artists])
    }

    func wrapped(days: Int = 365) async throws -> WrappedPayload {
        try await get("wrapped", query: [URLQueryItem(name: "days", value: String(days))])
    }

    func history() async throws -> [HistoryDay] {
        struct Response: Decodable { let days: [HistoryDay] }
        let response: Response = try await get("history")
        return response.days
    }

    func homeStats() async throws -> FeedStats {
        let response: FeedStatsPayload = try await get("feed", query: [
            URLQueryItem(name: "section", value: "home"),
            URLQueryItem(name: "k", value: "1"),
        ])
        return response.stats ?? FeedStats()
    }

    func resetRecommendations() async throws {
        let _: EmptyReply = try await post("algorithm/reset", body: [:])
    }

    func lastfmStatus() async throws -> LastfmStatus {
        try await get("lastfm/status")
    }

    func importSpotifyHistory(entries: [[String: Any]]) async throws {
        guard let data = try? JSONSerialization.data(withJSONObject: entries) else { return }
        var request = URLRequest(url: Self.base.appendingPathComponent("import/spotify"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = data
        _ = try await perform(request)
    }

    func feed(userId: String, section: String, k: Int = 30) async throws -> [Track] {
        let payload: FeedPayload = try await get("feed", query: [
            URLQueryItem(name: "user_id", value: userId),
            URLQueryItem(name: "section", value: section),
            URLQueryItem(name: "k", value: String(k)),
        ])
        return payload.items.filter { $0.isPlayable }
    }

    func suggest(_ query: String) async throws -> SuggestPayload {
        try await get("suggest", query: [URLQueryItem(name: "q", value: query)])
    }

    func search(_ query: String, similar: Bool = true) async throws -> SearchPayload {
        // Day 1 YouTube search: the local catalogue is ~16k tracks, so a
        // song outside it never appears. Run the phone-side YouTube search
        // (user's own login, no server cookies) alongside the local one
        // and append its results after the local ones. Either side failing
        // still returns the other; the YouTube call has its own 12s cap
        // and never blocks the local results.
        async let local: SearchPayload = get("search", query: [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "k", value: "30"),
            URLQueryItem(name: "similar", value: similar ? "12" : "0"),
        ])
        async let yt = OnDeviceResolver.search(query: query, limit: 10)
        let payload = try await local
        let ytResults = await yt
        guard !ytResults.isEmpty else { return payload }
        let haveIds = Set(payload.results.compactMap { $0.videoId })
        let fresh = ytResults.filter { t in
            guard let vid = t.videoId else { return false }
            return !haveIds.contains(vid)
        }
        guard !fresh.isEmpty else { return payload }
        return SearchPayload(results: payload.results + fresh,
                             similar: payload.similar, seed: payload.seed,
                             artistTracks: payload.artistTracks,
                             artistMatch: payload.artistMatch,
                             versions: payload.versions)
    }

    /// "Because of this" for one track, fetched separately after the
    /// search list is drawn. (dt/150) The inline similar expansion is
    /// what made cold searches take ~3s; fetching it here keeps the
    /// main search at ~0.66s.
    func similar(trackId: String, k: Int = 12) async throws -> [Track] {
        struct SimilarPayload: Codable { let items: [Track] }
        let payload: SimilarPayload = try await get("similar", query: [
            URLQueryItem(name: "track_id", value: trackId),
            URLQueryItem(name: "k", value: String(k)),
        ])
        return payload.items
    }

    func library() async throws -> LibraryPayload {
        try await get("library")
    }

    func playlist(id: String) async throws -> PlaylistPayload {
        try await get("playlists/\(id)")
    }

    /// Flow radio: same-feel tracks for a seed, from /personal/flow.
    /// The server blends the audio fingerprint with the listener's own
    /// session transitions, co-listening and content. Same Track shape
    /// as radio, so FeedPayload decodes it.
    func flow(seedVideoId: String, userId: String, exclude: [String] = []) async throws -> [Track] {
        let payload: FeedPayload = try await get("personal/flow", query: [
            URLQueryItem(name: "seed", value: seedVideoId),
            URLQueryItem(name: "user_id", value: userId),
            URLQueryItem(name: "k", value: "30"),
            URLQueryItem(name: "exclude", value: exclude.joined(separator: ",")),
        ])
        return payload.items.filter { $0.isPlayable }
    }

    /// Endless artist radio: the artist's own songs (unplayed first),
    /// similar artists and same-feel fingerprint tracks, in flow order.
    /// `exclude` is the ids already in the queue, so the radio never
    /// repeats a song that is already lined up.
    func artistRadio(artist: String, userId: String, exclude: [String] = []) async throws -> [Track] {
        let payload: FeedPayload = try await get("personal/artist_radio", query: [
            URLQueryItem(name: "artist", value: artist),
            URLQueryItem(name: "user_id", value: userId),
            URLQueryItem(name: "exclude", value: exclude.joined(separator: ",")),
            URLQueryItem(name: "k", value: "30"),
        ])
        return payload.items.filter { $0.isPlayable }
    }

    func radio(seedVideoId: String, userId: String) async throws -> [Track] {
        let payload: FeedPayload = try await get("feed", query: [
            URLQueryItem(name: "user_id", value: userId),
            URLQueryItem(name: "section", value: "radio"),
            URLQueryItem(name: "seed", value: seedVideoId),
        ])
        return payload.items.filter { $0.isPlayable }
    }

    /// Server-measured per-track gain so a quiet master does not arrive at a
    /// much lower level than the track before it.
    func loudness(videoId: String) async -> Double? {
        struct Payload: Decodable {
            let ready: Bool?
            let factor: Double?
        }
        guard let payload: Payload = try? await get("loudness", query: [
            URLQueryItem(name: "video_id", value: videoId),
        ]) else { return nil }
        guard payload.ready == true, let factor = payload.factor, factor.isFinite else { return nil }
        return factor
    }

    /// Ask the server to resolve a track before anyone taps it. This is resolve
    /// only by default, exactly like the web's `warmSlot(t, false)`: the web
    /// dropped background downloads because on the one-core server a download
    /// of a track nobody asked for starves the stream that is playing.
    func prepare(videoId: String, download: Bool = false) {
        var components = URLComponents(url: Self.base.appendingPathComponent("audio/prepare"),
                                       resolvingAgainstBaseURL: false)
        var items = [
            URLQueryItem(name: "video_id", value: videoId),
            URLQueryItem(name: "kind", value: "m4a"),
        ]
        if download { items.append(URLQueryItem(name: "download", value: "1")) }
        components?.queryItems = items
        guard let url = components?.url else { return }
        session.dataTask(with: url) { [weak self] _, response, error in
            // A failed warm is forgotten so the next appearance retries it,
            // instead of leaving that track cold for the whole session.
            let ok = (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
            if error != nil || !ok { self?.forgetWarm(videoId) }
        }.resume()
    }

    private let warmLock = NSLock()
    private var warmed = Set<String>()

    private func forgetWarm(_ videoId: String) {
        warmLock.lock(); warmed.remove(videoId); warmLock.unlock()
    }

    /// Warm a track the user can see and may tap next (a row or card that has
    /// just appeared). Once per track per session; the web does the same for
    /// the first tracks of every painted list, which is why its first tap is
    /// instant and the app's was not.
    func warm(_ track: Track) {
        guard let id = track.videoId else { return }
        warmLock.lock()
        let isNew = warmed.insert(id).inserted
        if warmed.count > 400 { warmed.removeAll() }
        warmLock.unlock()
        guard isNew else { return }
        // DownloadStore is @MainActor, so the downloaded check hops there;
        // warm() itself stays callable from any thread.
        Task { @MainActor in
            if !DownloadStore.shared.isDownloaded(id) {
                self.prepare(videoId: id)
            }
        }
    }

    /// The web's artist page data: image plus the whole discography.
    func artist(_ name: String) async throws -> ArtistDetail {
        try await get("artist", query: [URLQueryItem(name: "name", value: name)])
    }

    /// Timed or plain lyrics for one track, through the authenticated session.
    /// The server needs title + artist to prove the match and duration to pick
    /// the right version: video_id alone always came back empty, which is why
    /// the lyrics panel said "No lyrics for this one" for every song.
    func lyrics(videoId: String, title: String, artist: String, durationMs: Int, translate: String? = nil, meanings: Bool = false) async throws -> LyricsPayload {
        var query = [
            URLQueryItem(name: "video_id", value: videoId),
            URLQueryItem(name: "title", value: title),
            URLQueryItem(name: "artist", value: artist),
            URLQueryItem(name: "duration_ms", value: String(durationMs)),
        ]
        if let translate { query.append(URLQueryItem(name: "translate", value: translate)) }
        if meanings { query.append(URLQueryItem(name: "meanings", value: "1")) }
        return try await get("lyrics", query: query)
    }

    func markPlayed(_ track: Track, msPlayed: Int, learnedDurationMs: Int? = nil) {
        markEvent(track, eventType: "play", msPlayed: msPlayed, learnedDurationMs: learnedDurationMs)
    }

    /// Day 0: the outcome of one play session, posted once. The server
    /// only ever saw "play" before, so completion_ratio stayed 0 and
    /// the home never learned what actually gets finished or skipped.
    /// full_listen = played to the end (or past ~85%); skip = advanced
    /// away early. The advance source is tagged so a failure-driven
    /// advance never counts as a user skip.
    func markFullListen(_ track: Track, msPlayed: Int, learnedDurationMs: Int? = nil) {
        markEvent(track, eventType: "full_listen", msPlayed: msPlayed, learnedDurationMs: learnedDurationMs)
    }

    func markSkipped(_ track: Track, msPlayed: Int, source: String, learnedDurationMs: Int? = nil) {
        markEvent(track, eventType: "skip", msPlayed: msPlayed, learnedDurationMs: learnedDurationMs,
                  metadata: ["advance_source": source])
    }

    /// Day 0: what the home showed, so the ranking can be measured
    /// against what was actually seen (not just what was played).
    func markImpression(_ track: Track, shelf: String, position: Int) {
        markEvent(track, eventType: "impression", msPlayed: 0,
                  metadata: ["shelf": shelf, "position": position])
    }

    private func markEvent(_ track: Track, eventType: String, msPlayed: Int,
                           learnedDurationMs: Int? = nil, metadata: [String: Any]? = nil) {
        guard let videoId = track.videoId else { return }
        // Send the title/artist/duration the app already knows, so the
        // server never mints a "Track <video id>" / "API Artist" stub for
        // a play it could have named. When the player measured the real
        // length from the file, send that instead of the catalogue value:
        // the server corrects the catalogue from it, so a wrong duration
        // never comes back on the next play.
        var body: [String: Any] = [
            "track_id": track.id,
            "video_id": videoId,
            "event_type": eventType,
            "ms_played": msPlayed,
            "title": track.title,
            "artist": track.artist,
            "duration_ms": learnedDurationMs ?? track.durationMs ?? 0,
        ]
        if let metadata { body["metadata"] = metadata }
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return }
        var request = URLRequest(url: Self.base.appendingPathComponent("events"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = data
        session.dataTask(with: request) { _, _, _ in }.resume()
    }

    // MARK: - Transport

    private struct EmptyReply: Decodable {}

    private func post(_ path: String, body: [String: Any]) async throws -> EmptyReply {
        var request = URLRequest(url: Self.base.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await perform(request)
        try Self.validate(data: data, response: response)
        return EmptyReply()
    }

    private func patch<T: Decodable>(_ path: String, body: [String: Any]) async throws -> T {
        var request = URLRequest(url: Self.base.appendingPathComponent(path))
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await perform(request)
        try Self.validate(data: data, response: response)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func post<T: Decodable>(_ path: String, body: [String: Any]) async throws -> T {
        var request = URLRequest(url: Self.base.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await perform(request)
        try Self.validate(data: data, response: response)
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// Turns the server's `{"detail": "…"}` into something the login screen can
    /// show instead of a bare status code.
    private static func validate(data: Data, response: URLResponse) throws {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            if code == 401 {
                if let text = detail(data) { throw APIError.message(text) }
                throw APIError.unauthorized
            }
            if let text = detail(data) { throw APIError.message(text) }
            throw APIError.status(code)
        }
    }

    private static func detail(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let text = object["detail"] as? String, !text.isEmpty { return text }
        return nil
    }

    private func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        var components = URLComponents(url: Self.base.appendingPathComponent(path),
                                       resolvingAgainstBaseURL: false)
        components?.queryItems = query.isEmpty ? nil : query
        guard let url = components?.url else { throw APIError.transport("Bad URL for \(path)") }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await perform(request)
        try Self.validate(data: data, response: response)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw APIError.transport("Bad payload from \(path): \(error.localizedDescription)")
        }
    }

    /// Decodes any JSON object when the fields do not matter (playlist adds).
    struct AnyDecodable: Decodable {
        init(from decoder: Decoder) throws {}
    }

    private func perform(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: request)
        } catch {
            throw APIError.transport(error.localizedDescription)
        }
    }
}

/// GET /personal/home/more: one page of "More from <artist>" shelves.
/// `hasMore` is false when the last seed has been served; `totalSeeds`
/// is how many seeds (followed artists + artists of liked songs) exist.
struct HomeMorePayload: Decodable {
    let shelves: [Shelf]
    let hasMore: Bool
    let totalSeeds: Int

    enum CodingKeys: String, CodingKey {
        case shelves
        case hasMore = "has_more"
        case totalSeeds = "total_seeds"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        shelves = (try c.decodeIfPresent([Shelf].self, forKey: .shelves)) ?? []
        hasMore = (try c.decodeIfPresent(Bool.self, forKey: .hasMore)) ?? false
        totalSeeds = (try c.decodeIfPresent(Int.self, forKey: .totalSeeds)) ?? 0
    }
}

/// GET /genres: one entry per genre family, biggest first.
struct GenreBrowseItem: Decodable {
    let genre: String
    let count: Int
    let cover: String?
    /// Several covers for this genre, most-played first. The tiles rotate
    /// through them instead of showing one image forever.
    let covers: [String]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        genre = (try c.decodeIfPresent(String.self, forKey: .genre)) ?? ""
        count = (try c.decodeIfPresent(Int.self, forKey: .count)) ?? 0
        cover = try c.decodeIfPresent(String.self, forKey: .cover)
        covers = (try c.decodeIfPresent([String].self, forKey: .covers)) ?? []
    }

    private enum CodingKeys: String, CodingKey { case genre, count, cover, covers }
}

struct GenreBrowsePayload: Decodable {
    let items: [GenreBrowseItem]?
    let count: Int?
}
