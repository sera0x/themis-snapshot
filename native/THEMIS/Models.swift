import Foundation

/// One playable row of the catalogue. The server sends more than this, but the
/// player only ever needs these fields, and every one of them may be missing on
/// an imported or unstable upload, so all decoding is defensive.
struct Track: Identifiable, Codable, Hashable {
    let id: String
    let videoId: String?
    let title: String
    let artist: String
    let album: String?
    let durationMs: Int?
    let thumbnail: String?
    let thumbnailHD: String?
    let reason: String?

    enum CodingKeys: String, CodingKey {
        case id, title, artist, album, thumbnail, reason
        case videoId = "video_id"
        case durationMs = "duration_ms"
        case thumbnailHD = "thumbnail_hd"
    }

    /// Build a Track from local data (e.g. a downloaded file), where
    /// there is no JSON to decode. The custom Decodable init below
    /// suppresses the memberwise init, so this restores it.
    init(id: String, videoId: String?, title: String, artist: String,
         album: String? = nil, durationMs: Int? = nil,
         thumbnail: String? = nil, thumbnailHD: String? = nil,
         reason: String? = nil) {
        self.id = id
        self.videoId = videoId
        self.title = title
        self.artist = artist
        self.album = album
        self.durationMs = durationMs
        self.thumbnail = thumbnail
        self.thumbnailHD = thumbnailHD
        self.reason = reason
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawId = try c.decodeIfPresent(String.self, forKey: .id)
        let video = try c.decodeIfPresent(String.self, forKey: .videoId)
        id = rawId ?? video ?? UUID().uuidString
        videoId = video
        title = (try c.decodeIfPresent(String.self, forKey: .title)) ?? "Unknown"
        artist = (try c.decodeIfPresent(String.self, forKey: .artist)) ?? "Unknown Artist"
        album = try c.decodeIfPresent(String.self, forKey: .album)
        durationMs = try c.decodeIfPresent(Int.self, forKey: .durationMs)
        thumbnail = try c.decodeIfPresent(String.self, forKey: .thumbnail)
        thumbnailHD = try c.decodeIfPresent(String.self, forKey: .thumbnailHD)
        reason = try c.decodeIfPresent(String.self, forKey: .reason)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(videoId, forKey: .videoId)
        try c.encode(title, forKey: .title)
        try c.encode(artist, forKey: .artist)
        try c.encodeIfPresent(album, forKey: .album)
        try c.encodeIfPresent(durationMs, forKey: .durationMs)
        try c.encodeIfPresent(thumbnail, forKey: .thumbnail)
        try c.encodeIfPresent(thumbnailHD, forKey: .thumbnailHD)
    }

    /// Square, server-processed cover at the size asked for. The web player
    /// asked for 768 and drew it blurred behind the UI; here it is the actual
    /// artwork, so it asks for the largest the server will render.
    func artURL(size: Int) -> URL? {
        guard let videoId, !videoId.isEmpty else {
            return thumbnailHD.flatMap(URL.init(string:)) ?? thumbnail.flatMap(URL.init(string:))
        }
        return API.artURL(videoId: videoId, size: size)
    }

    /// Covers to try when the server's /artwork has none for this video.
    var artFallbacks: [URL?] {
        var list: [URL?] = [thumbnailHD.flatMap(URL.init(string:)),
                            thumbnail.flatMap(URL.init(string:))]
        if let videoId, !videoId.isEmpty {
            list.append(URL(string: "https://i.ytimg.com/vi/\(videoId)/hqdefault.jpg"))
        }
        return list
    }

    var isPlayable: Bool { !(videoId ?? "").isEmpty }
}

/// One artist in a "Your favorite artists" row: the name plus the
/// video id of their top track, so the app can build the circle art.
struct ShelfArtist: Codable {
    let name: String
    let videoId: String?

    enum CodingKeys: String, CodingKey { case name, videoId = "video_id" }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = (try c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        videoId = try c.decodeIfPresent(String.self, forKey: .videoId)
    }
}

struct Shelf: Identifiable, Codable {
    let id: String
    let title: String
    let subtitle: String?
    let items: [Track]
    /// "this_is" | "radio" | "daily_mix" | "top_mix" | "album" | "artist_row"
    let kind: String?
    /// Shelves sharing a group render as one card row under this header.
    let group: String?
    let artist: String?
    let similarArtists: [String]?
    let artists: [ShelfArtist]?
    let album: String?

    enum CodingKeys: String, CodingKey {
        case id, title, subtitle, items, kind, group, artist
        case similarArtists = "similar_artists"
        case artists, album
    }

    init(id: String, title: String, subtitle: String?, items: [Track]) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.items = items
        kind = nil
        group = nil
        artist = nil
        similarArtists = nil
        artists = nil
        album = nil
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
        title = (try c.decodeIfPresent(String.self, forKey: .title)) ?? ""
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        items = (try c.decodeIfPresent([Track].self, forKey: .items)) ?? []
        kind = try c.decodeIfPresent(String.self, forKey: .kind)
        group = try c.decodeIfPresent(String.self, forKey: .group)
        artist = try c.decodeIfPresent(String.self, forKey: .artist)
        similarArtists = try c.decodeIfPresent([String].self, forKey: .similarArtists)
        artists = try c.decodeIfPresent([ShelfArtist].self, forKey: .artists)
        album = try c.decodeIfPresent(String.self, forKey: .album)
    }
}

struct FeedPayload: Codable {
    let items: [Track]
    let hasMore: Bool?

    enum CodingKeys: String, CodingKey { case items, hasMore = "has_more" }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = (try c.decodeIfPresent([Track].self, forKey: .items)) ?? []
        hasMore = try c.decodeIfPresent(Bool.self, forKey: .hasMore)
    }
}

/// One live search suggestion (the mod's list under the bar).
struct Suggestion: Codable, Hashable {
    let text: String
    let kind: String
}

struct SuggestPayload: Codable {
    let suggestions: [Suggestion]
}

struct SearchPayload: Codable {
    let results: [Track]
    let similar: [Track]
    /// The best match the server ranked, which is what the artist card and the
    /// "more from this artist" section are built from.
    let seed: Track?
    let artistTracks: [Track]
    /// True only when the seed artist's own name matches the query. The top
    /// artist card is hidden when this is false, so a title match ("Afro
    /// Soul") can no longer promote that song's artist to the card.
    let artistMatch: Bool
    /// Other versions of the seed song (remixes, instrumentals, live).
    /// (dt/150) The server's "More releases" grouping.
    let versions: [Track]

    enum CodingKeys: String, CodingKey {
        case results, similar, seed
        case artistTracks = "artist_tracks"
        case artistMatch = "artist_match"
        case versions
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        results = (try c.decodeIfPresent([Track].self, forKey: .results)) ?? []
        similar = (try c.decodeIfPresent([Track].self, forKey: .similar)) ?? []
        seed = try c.decodeIfPresent(Track.self, forKey: .seed)
        versions = (try c.decodeIfPresent([Track].self, forKey: .versions)) ?? []
        artistTracks = (try c.decodeIfPresent([Track].self, forKey: .artistTracks)) ?? []
        artistMatch = (try c.decodeIfPresent(Bool.self, forKey: .artistMatch)) ?? false
    }

    /// Memberwise init so API.search can return a merged payload (local
    /// results + YouTube results) without re-encoding. The custom
    /// Decodable init above suppresses the default memberwise init.
    init(results: [Track], similar: [Track], seed: Track?,
         artistTracks: [Track], artistMatch: Bool, versions: [Track]) {
        self.results = results
        self.similar = similar
        self.seed = seed
        self.artistTracks = artistTracks
        self.artistMatch = artistMatch
        self.versions = versions
    }
}

struct HomePayload: Codable {
    let shelves: [Shelf]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        shelves = (try c.decodeIfPresent([Shelf].self, forKey: .shelves)) ?? []
    }
}

struct PlaylistSummary: Identifiable, Codable, Hashable {
    let id: String
    let name: String
    let count: Int
    let cover: String?
    let preset: String?
    let collab: Bool
    let collabCode: String?
    let owner: Bool

    enum CodingKeys: String, CodingKey {
        case id, name, count, cover, preset, collab, owner
        case collabCode = "collab_code"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
        name = (try c.decodeIfPresent(String.self, forKey: .name)) ?? "Playlist"
        count = (try c.decodeIfPresent(Int.self, forKey: .count)) ?? 0
        cover = try c.decodeIfPresent(String.self, forKey: .cover)
        preset = try c.decodeIfPresent(String.self, forKey: .preset)
        collab = (try c.decodeIfPresent(Bool.self, forKey: .collab)) ?? false
        collabCode = try c.decodeIfPresent(String.self, forKey: .collabCode)
        owner = (try c.decodeIfPresent(Bool.self, forKey: .owner)) ?? true
    }
}

/// The server sends follows as objects ({"name": ...}); older payloads
/// sent plain strings. Accept both, so a follow can never break the library.
struct FollowSummary: Codable, Hashable {
    let name: String
    init(name: String) { self.name = name }
    init(from decoder: Decoder) throws {
        if let c = try? decoder.singleValueContainer(), let s = try? c.decode(String.self) {
            name = s
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = (try c.decodeIfPresent(String.self, forKey: .name)) ?? ""
    }
    enum CodingKeys: String, CodingKey { case name }
}

struct LibraryPayload: Codable {
    let liked: PlaylistSummary?
    let playlists: [PlaylistSummary]
    let shared: [PlaylistSummary]
    let follows: [FollowSummary]

    enum CodingKeys: String, CodingKey { case liked, playlists, shared, follows }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        liked = try c.decodeIfPresent(PlaylistSummary.self, forKey: .liked)
        playlists = (try c.decodeIfPresent([PlaylistSummary].self, forKey: .playlists)) ?? []
        shared = (try c.decodeIfPresent([PlaylistSummary].self, forKey: .shared)) ?? []
        follows = (try? c.decodeIfPresent([FollowSummary].self, forKey: .follows)) ?? (try? c.decodeIfPresent([String].self, forKey: .follows))?.map { FollowSummary(name: $0) } ?? []
    }
}

struct PlaylistPayload: Codable {
    let name: String
    let items: [Track]
    let cover: String?
    let preset: String?
    let collab: Bool
    let collabCode: String?
    let owner: Bool
    let canEdit: Bool

    enum CodingKeys: String, CodingKey {
        case name, items, cover, preset, collab, owner, canEdit
        case collabCode = "collab_code"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = (try c.decodeIfPresent(String.self, forKey: .name)) ?? "Playlist"
        items = (try c.decodeIfPresent([Track].self, forKey: .items)) ?? []
        cover = try c.decodeIfPresent(String.self, forKey: .cover)
        preset = try c.decodeIfPresent(String.self, forKey: .preset)
        collab = (try c.decodeIfPresent(Bool.self, forKey: .collab)) ?? false
        collabCode = try c.decodeIfPresent(String.self, forKey: .collabCode)
        owner = (try c.decodeIfPresent(Bool.self, forKey: .owner)) ?? true
        canEdit = (try c.decodeIfPresent(Bool.self, forKey: .canEdit)) ?? true
    }
}

/// A generated taste comparison. Only overlap is sent back, never a full
/// library from either side.
struct TasteMatch: Codable {
    let score: Int?
    let label: String
    let with: String
    let code: String?
    let sameUser: Bool
    let sharedArtists: [String]
    let sharedTracks: [Track]
    let sharedArtistCount: Int
    let sharedTrackCount: Int
    let yourTracks: Int
    let theirTracks: Int
    let yourTop: [String]
    let theirTop: [String]

    enum CodingKeys: String, CodingKey {
        case score, label, with, code
        case sameUser = "same_user"
        case sharedArtists = "shared_artists"
        case sharedTracks = "shared_tracks"
        case sharedArtistCount = "shared_artist_count"
        case sharedTrackCount = "shared_track_count"
        case yourTracks = "your_tracks"
        case theirTracks = "their_tracks"
        case yourTop = "your_top"
        case theirTop = "their_top"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        score = try c.decodeIfPresent(Int.self, forKey: .score)
        label = (try c.decodeIfPresent(String.self, forKey: .label)) ?? "Taste match"
        with = (try c.decodeIfPresent(String.self, forKey: .with)) ?? "A listener"
        code = try c.decodeIfPresent(String.self, forKey: .code)
        sameUser = (try c.decodeIfPresent(Bool.self, forKey: .sameUser)) ?? false
        sharedArtists = (try c.decodeIfPresent([String].self, forKey: .sharedArtists)) ?? []
        sharedTracks = (try c.decodeIfPresent([Track].self, forKey: .sharedTracks)) ?? []
        sharedArtistCount = (try c.decodeIfPresent(Int.self, forKey: .sharedArtistCount)) ?? 0
        sharedTrackCount = (try c.decodeIfPresent(Int.self, forKey: .sharedTrackCount)) ?? 0
        yourTracks = (try c.decodeIfPresent(Int.self, forKey: .yourTracks)) ?? 0
        theirTracks = (try c.decodeIfPresent(Int.self, forKey: .theirTracks)) ?? 0
        yourTop = (try c.decodeIfPresent([String].self, forKey: .yourTop)) ?? []
        theirTop = (try c.decodeIfPresent([String].self, forKey: .theirTop)) ?? []
    }
}

struct TasteLinkPayload: Codable {
    let code: String
    let url: String
}

struct CollabInvite: Codable {
    let code: String
    let url: String
    let name: String?
}

struct CollabPreview: Codable {
    let name: String
    let count: Int
    let curator: String
    let joined: Bool
}

struct ImportService: Identifiable, Codable, Hashable {
    let id: String
    let name: String
    let method: String
    let detail: String
    let available: Bool
    let guideUrl: String?

    enum CodingKeys: String, CodingKey {
        case id, name, method, detail, available
        case guideUrl = "guide_url"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
        name = (try c.decodeIfPresent(String.self, forKey: .name)) ?? "Service"
        method = (try c.decodeIfPresent(String.self, forKey: .method)) ?? "link"
        detail = (try c.decodeIfPresent(String.self, forKey: .detail)) ?? ""
        available = (try c.decodeIfPresent(Bool.self, forKey: .available)) ?? true
        guideUrl = try c.decodeIfPresent(String.self, forKey: .guideUrl)
    }
}

struct ImportServicesPayload: Codable {
    let services: [ImportService]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        services = (try c.decodeIfPresent([ImportService].self, forKey: .services)) ?? []
    }
}

struct Me: Codable {
    let username: String
    let displayName: String
    let onboarded: Bool
    let email: String
    let provider: String
    let picture: String
    /// Seed artists saved by onboarding (POST /auth/onboarding).
    let artists: [String]

    enum CodingKeys: String, CodingKey {
        case username, onboarded, email, provider, picture, artists
        case displayName = "display_name"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        username = (try c.decodeIfPresent(String.self, forKey: .username)) ?? "personal"
        displayName = (try c.decodeIfPresent(String.self, forKey: .displayName)) ?? username
        onboarded = (try c.decodeIfPresent(Bool.self, forKey: .onboarded)) ?? true
        email = (try c.decodeIfPresent(String.self, forKey: .email)) ?? ""
        provider = (try c.decodeIfPresent(String.self, forKey: .provider)) ?? ""
        picture = (try c.decodeIfPresent(String.self, forKey: .picture)) ?? ""
        artists = (try c.decodeIfPresent([String].self, forKey: .artists)) ?? []
    }
}

/// One row of GET /explore/artists: the account's most-listened artists
/// (subscriptions + history, charts only as fallback) — the same list the
/// web login wall and the web onboarding grid draw from.
struct ExploreArtist: Codable, Hashable, Identifiable {
    let name: String
    let image: String
    let subscribers: String
    let source: String
    let plays: Int

    var id: String { name.lowercased() }

    init(name: String, image: String, subscribers: String = "", source: String = "", plays: Int = 0) {
        self.name = name
        self.image = image
        self.subscribers = subscribers
        self.source = source
        self.plays = plays
    }

    enum CodingKeys: String, CodingKey { case name, image, subscribers, source, plays }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = (try c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        image = (try c.decodeIfPresent(String.self, forKey: .image)) ?? ""
        subscribers = (try c.decodeIfPresent(String.self, forKey: .subscribers)) ?? ""
        source = (try c.decodeIfPresent(String.self, forKey: .source)) ?? ""
        plays = (try c.decodeIfPresent(Int.self, forKey: .plays)) ?? 0
    }
}

struct ExploreArtistsPayload: Codable {
    let available: Bool
    let items: [ExploreArtist]

    enum CodingKeys: String, CodingKey { case available, items }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        available = (try c.decodeIfPresent(Bool.self, forKey: .available)) ?? true
        items = (try c.decodeIfPresent([ExploreArtist].self, forKey: .items)) ?? []
    }
}

/// A playlist that lives in the connected YouTube Music account.
struct YtPlaylist: Identifiable, Codable, Hashable {
    let id: String
    let title: String
    let count: Int
    let author: String
    let thumbnail: String?

    enum CodingKeys: String, CodingKey { case id, title, count, author, thumbnail }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
        title = (try c.decodeIfPresent(String.self, forKey: .title)) ?? "Playlist"
        count = (try c.decodeIfPresent(Int.self, forKey: .count)) ?? 0
        author = (try c.decodeIfPresent(String.self, forKey: .author)) ?? ""
        thumbnail = try c.decodeIfPresent(String.self, forKey: .thumbnail)
    }
}

struct YtPlaylistPayload: Codable {
    let available: Bool
    let items: [YtPlaylist]
    let reason: String?

    enum CodingKeys: String, CodingKey { case available, items, reason }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        available = (try c.decodeIfPresent(Bool.self, forKey: .available)) ?? false
        items = (try c.decodeIfPresent([YtPlaylist].self, forKey: .items)) ?? []
        reason = try c.decodeIfPresent(String.self, forKey: .reason)
    }
}

/// A playlist import that runs on the server while the app polls it.
struct ImportJob: Codable {
    let jobId: String?
    let state: String
    let title: String
    let sourceName: String
    let total: Int
    let done: Int
    let imported: Int
    let items: [Track]
    let unmatched: [String]
    let detail: String?

    enum CodingKeys: String, CodingKey {
        case state, title, total, done, imported, items, unmatched, detail
        case jobId = "job_id"
        case sourceName = "source_name"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        jobId = try c.decodeIfPresent(String.self, forKey: .jobId)
        state = (try c.decodeIfPresent(String.self, forKey: .state)) ?? "running"
        title = (try c.decodeIfPresent(String.self, forKey: .title)) ?? "Playlist"
        sourceName = (try c.decodeIfPresent(String.self, forKey: .sourceName)) ?? ""
        total = (try c.decodeIfPresent(Int.self, forKey: .total)) ?? 0
        done = (try c.decodeIfPresent(Int.self, forKey: .done)) ?? 0
        imported = (try c.decodeIfPresent(Int.self, forKey: .imported)) ?? 0
        items = (try c.decodeIfPresent([Track].self, forKey: .items)) ?? []
        unmatched = (try c.decodeIfPresent([String].self, forKey: .unmatched)) ?? []
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
    }

    var isRunning: Bool { state == "running" }
    var progress: Double {
        guard total > 0 else { return 0 }
        return min(1, Double(done) / Double(total))
    }
}

struct YtImportPayload: Codable {
    let imported: Int
    let playlist: ImportedPlaylist

    struct ImportedPlaylist: Codable {
        let title: String

        enum CodingKeys: String, CodingKey { case title }

        init(title: String) { self.title = title }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            title = (try c.decodeIfPresent(String.self, forKey: .title)) ?? "Playlist"
        }
    }

    enum CodingKeys: String, CodingKey { case imported, playlist }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        imported = (try c.decodeIfPresent(Int.self, forKey: .imported)) ?? 0
        playlist = (try c.decodeIfPresent(ImportedPlaylist.self, forKey: .playlist))
            ?? ImportedPlaylist(title: "Playlist")
    }
}

/// One public Deezer playlist or album returned by import search. No link and
/// no account on Deezer is needed; the id is enough for the server to read the
/// public track list.
struct DeezerResult: Identifiable, Codable, Hashable {
    let id: String
    let kind: String
    let title: String
    let subtitle: String
    let count: Int
    let art: String?
    let url: String?

    enum CodingKeys: String, CodingKey { case id, kind, title, subtitle, count, art, url }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
        kind = (try c.decodeIfPresent(String.self, forKey: .kind)) ?? "playlist"
        title = (try c.decodeIfPresent(String.self, forKey: .title)) ?? "Untitled"
        subtitle = (try c.decodeIfPresent(String.self, forKey: .subtitle)) ?? ""
        count = (try c.decodeIfPresent(Int.self, forKey: .count)) ?? 0
        art = try c.decodeIfPresent(String.self, forKey: .art)
        url = try c.decodeIfPresent(String.self, forKey: .url)
    }
}

struct DeezerSearchPayload: Codable {
    let results: [DeezerResult]

    enum CodingKeys: String, CodingKey { case results }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        results = (try c.decodeIfPresent([DeezerResult].self, forKey: .results)) ?? []
    }
}

// MARK: - Stage 4: Spotify placements

struct SmartList: Codable, Identifiable, Hashable {
    let key: String
    let name: String
    let sub: String?
    let count: Int
    let cover: String?
    var id: String { key }
    enum CodingKeys: String, CodingKey { case key, name, sub, count, cover }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = (try c.decodeIfPresent(String.self, forKey: .key)) ?? ""
        name = (try c.decodeIfPresent(String.self, forKey: .name)) ?? "Smart playlist"
        sub = try c.decodeIfPresent(String.self, forKey: .sub)
        count = (try c.decodeIfPresent(Int.self, forKey: .count)) ?? 0
        cover = try c.decodeIfPresent(String.self, forKey: .cover)
    }
}

struct SmartPayload: Codable {
    let key: String
    let name: String
    let sub: String?
    let count: Int
    let items: [Track]
    let cover: String?
    enum CodingKeys: String, CodingKey { case key, name, sub, count, items, cover }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = (try c.decodeIfPresent(String.self, forKey: .key)) ?? ""
        name = (try c.decodeIfPresent(String.self, forKey: .name)) ?? "Smart playlist"
        sub = try c.decodeIfPresent(String.self, forKey: .sub)
        count = (try c.decodeIfPresent(Int.self, forKey: .count)) ?? 0
        items = (try c.decodeIfPresent([Track].self, forKey: .items)) ?? []
        cover = try c.decodeIfPresent(String.self, forKey: .cover)
    }
}

struct WrappedArtist: Codable, Hashable {
    let name: String
    let plays: Int
    let minutes: Int
    let thumbnail: String?
    enum CodingKeys: String, CodingKey { case name, plays, minutes, thumbnail }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = (try c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        plays = (try c.decodeIfPresent(Int.self, forKey: .plays)) ?? 0
        minutes = (try c.decodeIfPresent(Int.self, forKey: .minutes)) ?? 0
        thumbnail = try c.decodeIfPresent(String.self, forKey: .thumbnail)
    }
}

struct WrappedGenre: Codable, Hashable {
    let family: String
    let label: String
    let plays: Int
    enum CodingKeys: String, CodingKey { case family, label, plays }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        family = (try c.decodeIfPresent(String.self, forKey: .family)) ?? ""
        label = (try c.decodeIfPresent(String.self, forKey: .label)) ?? family
        plays = (try c.decodeIfPresent(Int.self, forKey: .plays)) ?? 0
    }
}

struct BusiestDay: Codable {
    let date: String
    let plays: Int
    enum CodingKeys: String, CodingKey { case date, plays }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = (try c.decodeIfPresent(String.self, forKey: .date)) ?? ""
        plays = (try c.decodeIfPresent(Int.self, forKey: .plays)) ?? 0
    }
}

struct WrappedPayload: Codable {
    let days: Int
    let plays: Int
    let minutes: Int
    let uniqueTracks: Int
    let uniqueArtists: Int
    let topArtists: [WrappedArtist]
    let topTracks: [Track]
    let topGenres: [WrappedGenre]
    let busiestDay: BusiestDay?
    enum CodingKeys: String, CodingKey {
        case days, plays, minutes
        case uniqueTracks = "unique_tracks"
        case uniqueArtists = "unique_artists"
        case topArtists = "top_artists"
        case topTracks = "top_tracks"
        case topGenres = "top_genres"
        case busiestDay = "busiest_day"
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        days = (try c.decodeIfPresent(Int.self, forKey: .days)) ?? 0
        plays = (try c.decodeIfPresent(Int.self, forKey: .plays)) ?? 0
        minutes = (try c.decodeIfPresent(Int.self, forKey: .minutes)) ?? 0
        uniqueTracks = (try c.decodeIfPresent(Int.self, forKey: .uniqueTracks)) ?? 0
        uniqueArtists = (try c.decodeIfPresent(Int.self, forKey: .uniqueArtists)) ?? 0
        topArtists = (try c.decodeIfPresent([WrappedArtist].self, forKey: .topArtists)) ?? []
        topTracks = (try c.decodeIfPresent([Track].self, forKey: .topTracks)) ?? []
        topGenres = (try c.decodeIfPresent([WrappedGenre].self, forKey: .topGenres)) ?? []
        busiestDay = try c.decodeIfPresent(BusiestDay.self, forKey: .busiestDay)
    }
}

struct HistoryTrack: Codable {
    let track: Track
    let plays: Int
    enum CodingKeys: String, CodingKey { case track, plays }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        track = try c.decode(Track.self, forKey: .track)
        plays = (try c.decodeIfPresent(Int.self, forKey: .plays)) ?? 1
    }
}

struct HistoryDay: Codable {
    let date: String
    let plays: Int
    let ms: Int
    let tracks: [HistoryTrack]
    let artists: [String]
    enum CodingKeys: String, CodingKey { case date, plays, ms, tracks, artists }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = (try c.decodeIfPresent(String.self, forKey: .date)) ?? ""
        plays = (try c.decodeIfPresent(Int.self, forKey: .plays)) ?? 0
        ms = (try c.decodeIfPresent(Int.self, forKey: .ms)) ?? 0
        tracks = (try c.decodeIfPresent([HistoryTrack].self, forKey: .tracks)) ?? []
        artists = (try c.decodeIfPresent([String].self, forKey: .artists)) ?? []
    }
}

struct FeedStats: Codable {
    var tracks: Int
    var plays: Int
    var artists: Int
    init(tracks: Int = 0, plays: Int = 0, artists: Int = 0) {
        self.tracks = tracks; self.plays = plays; self.artists = artists
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tracks = (try c.decodeIfPresent(Int.self, forKey: .tracks)) ?? 0
        plays = (try c.decodeIfPresent(Int.self, forKey: .plays)) ?? 0
        artists = (try c.decodeIfPresent(Int.self, forKey: .artists)) ?? 0
    }
    enum CodingKeys: String, CodingKey { case tracks, plays, artists }
}

struct FeedStatsPayload: Codable {
    let stats: FeedStats?
    enum CodingKeys: String, CodingKey { case stats }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        stats = try c.decodeIfPresent(FeedStats.self, forKey: .stats)
    }
}

struct LastfmStatus: Codable {
    let configured: Bool
    let connected: Bool
    enum CodingKeys: String, CodingKey { case configured, connected }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        configured = (try c.decodeIfPresent(Bool.self, forKey: .configured)) ?? false
        connected = (try c.decodeIfPresent(Bool.self, forKey: .connected)) ?? false
    }
}


// MARK: - Artist discography (the web's `/artist?name=` payload)

/// One album, single or EP on an artist page. Every field but the name is
/// optional because the web treats them that way (`rel.year ? ... : ''`).
struct Release: Identifiable, Hashable, Decodable {
    let name: String
    let type: String
    let year: Int?
    let count: Int?
    let cover: URL?
    let items: [Track]

    var id: String { "\(type)|\(name)|\(year ?? 0)" }
    var isAlbum: Bool { type == "Album" }
    var subtitle: String {
        var parts = [type.isEmpty ? "Album" : type]
        if let year { parts.append(String(year)) }
        if let count { parts.append("\(count)") }
        return parts.joined(separator: " · ")
    }

    /// Build a release from local data (e.g. a Library album grouped
    /// from Liked tracks), where there is no JSON to decode. The custom
    /// Decodable init below suppresses the memberwise init, so this
    /// restores it.
    init(name: String, type: String, year: Int? = nil, count: Int? = nil,
         cover: URL? = nil, items: [Track] = []) {
        self.name = name
        self.type = type
        self.year = year
        self.count = count
        self.cover = cover
        self.items = items
    }

    static func == (a: Release, b: Release) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    private enum Keys: String, CodingKey { case name, type, year, count, cover, items }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        name = try c.decode(String.self, forKey: .name)
        type = (try? c.decodeIfPresent(String.self, forKey: .type)) ?? "Album"
        year = Self.flexibleInt(c, .year)
        count = Self.flexibleInt(c, .count)
        cover = (try? c.decodeIfPresent(String.self, forKey: .cover)).flatMap { $0 }.flatMap(URL.init(string:))
        items = (try? c.decodeIfPresent([Track].self, forKey: .items)) ?? []
    }

    private static func flexibleInt(_ c: KeyedDecodingContainer<Keys>, _ key: Keys) -> Int? {
        if let i = try? c.decodeIfPresent(Int.self, forKey: key) { return i }
        if let s = try? c.decodeIfPresent(String.self, forKey: key) { return Int(s) }
        return nil
    }
}

/// The server's /lyrics payload: timed lines when it has them, plain text
/// when it does not. The plain text lives under "plain", not "lyrics".
struct LyricsPayload: Decodable {
    let available: Bool
    let synced: Bool
    let lines: [LyricLine]
    let plain: String?

    struct LyricLine: Decodable {
        let startMs: Double
        let text: String
        /// Real per-word timing from enhanced LRC, when the track has
        /// it. Nil for most tracks -- then the panel highlights the
        /// whole line instead of guessing word timing.
        let words: [LyricWord]?
        /// Groq-generated English translation (null when the line is
        /// already English) and one-sentence meaning, when the panel
        /// asked for them. Generated, not authoritative -- the panel
        /// labels them AI-generated.
        let translation: String?
        let meaning: String?
    }

    struct LyricWord: Decodable {
        let text: String
        let startMs: Double
        let endMs: Double
    }
}


/// One artist in the web artist page's "similar artists" row.
struct SimilarArtist: Decodable {
    let name: String
    let thumbnail: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = (try c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        thumbnail = try c.decodeIfPresent(String.self, forKey: .thumbnail)
    }

    private enum CodingKeys: String, CodingKey { case name, thumbnail }
}

struct ArtistDetail: Decodable {
    let image: URL?
    let releases: [Release]
    /// The artist's whole catalogue, not the search's top slice.
    let tracks: [Track]
    let count: Int
    let bio: String?
    let origin: String?
    let born: String?
    let genres: [String]
    let followerCount: Int
    let monthlyListeners: Int
    let similar: [SimilarArtist]

    private enum Keys: String, CodingKey {
        case image, releases, tracks, count, bio, origin, born, genres, similar
        case followerCount = "follower_count"
        case monthlyListeners = "monthly_listeners"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        image = (try? c.decodeIfPresent(String.self, forKey: .image)).flatMap { $0 }.flatMap(URL.init(string:))
        // One malformed track must not hide the rest of the catalogue.
        var ts: [Track] = []
        if var arr = try? c.nestedUnkeyedContainer(forKey: .tracks) {
            while !arr.isAtEnd {
                if let t = try? arr.decode(Track.self) { ts.append(t) }
                else { _ = try? arr.decode(Skip.self) }
            }
        }
        tracks = ts
        count = (try? c.decodeIfPresent(Int.self, forKey: .count)) ?? ts.count
        bio = try? c.decodeIfPresent(String.self, forKey: .bio)
        origin = try? c.decodeIfPresent(String.self, forKey: .origin)
        born = try? c.decodeIfPresent(String.self, forKey: .born)
        genres = (try? c.decodeIfPresent([String].self, forKey: .genres)) ?? []
        followerCount = (try? c.decodeIfPresent(Int.self, forKey: .followerCount)) ?? 0
        monthlyListeners = (try? c.decodeIfPresent(Int.self, forKey: .monthlyListeners)) ?? 0
        similar = (try? c.decodeIfPresent([SimilarArtist].self, forKey: .similar)) ?? []
        // One malformed release must not hide the rest of the discography.
        var list: [Release] = []
        if var arr = try? c.nestedUnkeyedContainer(forKey: .releases) {
            while !arr.isAtEnd {
                if let rel = try? arr.decode(Release.self) { list.append(rel) }
                else { _ = try? arr.decode(Skip.self) }
            }
        }
        releases = list
    }

    private struct Skip: Decodable {}
}
