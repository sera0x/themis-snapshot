import SwiftUI

struct LibraryView: View {
    @State private var session = Session.shared
    @State private var payload: LibraryPayload?
    @State private var loading = true
    @State private var error: String?
    @State private var section: Section = .playlists
    @State private var nav = Navigation.shared
    @State private var showTaste = false
    @State private var showDownloads = false
    @State private var downloads = DownloadStore.shared
    @State private var connectivity = Connectivity.shared
    @State private var showJoin = false
    @State private var showArtist = false
    @State private var showTransfer = false
    @State private var opened: PlaylistSummary?
    @State private var notice: String?
    @State private var showImport = false
    @State private var showNew = false
    @State private var newName = ""
    @State private var smartLists: [SmartList] = []
    @State private var smartOpened: SmartList?
    @State private var albums: [AlbumSummary] = []
    @State private var openedAlbum: Release?

    private var allPlaylists: [PlaylistSummary] {
        var seen = Set<String>()
        return ((payload?.playlists ?? []) + (payload?.shared ?? []))
            .filter { seen.insert($0.id).inserted }
    }

    enum Section: String, CaseIterable { case playlists = "Playlists", liked = "Liked", artists = "Artists" }

    private let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    libraryActions

                    if let notice {
                        InAppNotice(text: notice)
                            .padding(.horizontal, 18)
                    }

                    Picker("", selection: $section) {
                        ForEach(Section.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 18)

                    switch section {
                    case .playlists: playlistsGrid
                    case .liked: likedSection
                    case .artists: artistsSection
                    }

                    if section == .playlists {
                        sharedSection
                        albumsSection
                        followingSection
                    }
                }
                .padding(.vertical, 12)
            }
            .screenBackground()
            .refreshable { await load() }
            .scrollDismissesKeyboard(.interactively)
            .contentMargins(.top, 58, for: .scrollContent)
            .contentMargins(.bottom, 145, for: .scrollContent)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(item: $opened) { playlist in
                PlaylistView(playlistId: playlist.id, fallbackName: playlist.name)
            }
            .navigationDestination(item: $openedAlbum) { release in
                ReleaseView(release: release, artistTracks: [])
            }
            .navigationDestination(isPresented: $showTransfer) {
                ImportPlaylistsView { bump() }
            }
            .sheet(isPresented: $showDownloads) {
            DownloadsView()
                .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showTaste) {
                TasteMatchView { bump() }
            }
            .sheet(isPresented: $showImport) {
                ImportPlaylistsView { bump() }
            }
            .sheet(item: $smartOpened) { smart in
                SmartPlaylistView(smart: smart)
            }
            .alert("New playlist", isPresented: $showNew) {
                TextField("Name", text: $newName)
                Button("Create") {
                    let name = newName.trimmingCharacters(in: .whitespaces)
                    guard !name.isEmpty else { return }
                    newName = ""
                    Task {
                        if let created = try? await API.shared.createPlaylist(name: name) {
                            await load()
                            opened = created
                        }
                    }
                }
                Button("Cancel", role: .cancel) { newName = "" }
            }
            .sheet(isPresented: $showJoin) {
                CollabJoinView { playlist in
                    bump()
                    opened = playlist
                }
            }
            .sheet(isPresented: $showArtist) {
                ArtistMixView { playlist in
                    bump()
                    opened = playlist
                }
            }
        }
        .task { if payload == nil { await load() } }
        .task { await loadExtras() }
        .onChange(of: nav.libraryVersion) { _, _ in
            Task { await load() }
        }
    }

    private var libraryActions: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                actionCard("Import", icon: .download_outline) { showImport = true }
                actionCard("New playlist", icon: .add) { showNew = true }
                actionCard("Join a playlist", icon: .person_add) { showJoin = true }
                actionCard("Artist playlist", icon: .sparkles_outline) { showArtist = true }
                actionCard("Transfer music", icon: .sync) {
                    showTransfer = true
                }
            }
            .padding(.horizontal, 18)
        }
    }

    private func actionCard(_ title: String, icon: WebIconName, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                WebIcon(name: icon, size: 14)
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(Theme.surface, in: Capsule())
            .overlay(Capsule().stroke(Theme.hairline, lineWidth: 1))
        }
        .buttonStyle(PlainHit())
    }

    // MARK: - Stage 4 sections


    private var sharedSection: some View {
        Group {
            if let shared = payload?.shared, !shared.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Shared with you")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .padding(.horizontal, 18)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(shared) { playlist in
                                Button { opened = playlist } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        AsyncImage(url: URL(string: playlist.cover ?? "")) { phase in
                                            if let image = phase.image {
                                                image.resizable().scaledToFill()
                                            } else {
                                                RoundedRectangle(cornerRadius: 12).fill(Theme.surfaceHi)
                                            }
                                        }
                                        .frame(width: 140, height: 140)
                                        .clipShape(RoundedRectangle(cornerRadius: 12))
                                        Text(playlist.name)
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(Theme.text)
                                            .lineLimit(1)
                                        Text("\(playlist.count) tracks")
                                            .font(.system(size: 12))
                                            .foregroundStyle(Theme.dim)
                                    }
                                    .frame(width: 140, alignment: .leading)
                                }
                                .buttonStyle(PlainHit())
                            }
                        }
                        .padding(.horizontal, 18)
                    }
                }
            }
        }
    }

    private var albumsSection: some View {
        Group {
            albumGrid(title: "Albums", albums: albums.filter(\.isAlbum))
            albumGrid(title: "Singles & EPs", albums: albums.filter { !$0.isAlbum })
        }
    }

    private func albumGrid(title: String, albums: [AlbumSummary]) -> some View {
        Group {
            if !albums.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text(title)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .padding(.horizontal, 18)
                    LazyVGrid(columns: columns, spacing: 18) {
                        ForEach(albums) { album in
                            Button {
                                openedAlbum = album.release
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    GeometryReader { geo in
                                        AsyncImage(url: album.cover) { phase in
                                            if let image = phase.image {
                                                image.resizable().scaledToFill()
                                            } else {
                                                RoundedRectangle(cornerRadius: 12).fill(Theme.surfaceHi)
                                            }
                                        }
                                        .frame(width: geo.size.width, height: geo.size.width)
                                        .clipShape(RoundedRectangle(cornerRadius: 12))
                                    }
                                    .aspectRatio(1, contentMode: .fit)
                                    Text(album.name)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(Theme.text)
                                        .lineLimit(1)
                                    Text(album.artist)
                                        .font(.system(size: 12))
                                        .foregroundStyle(Theme.dim)
                                        .lineLimit(1)
                                }
                            }
                            .buttonStyle(PlainHit())
                        }
                    }
                    .padding(.horizontal, 18)
                }
            }
        }
    }

    private var followingSection: some View {
        Group {
            if let follows = payload?.follows, !follows.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Following")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .padding(.horizontal, 18)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(follows, id: \.name) { follow in
                                Button {
                                    ActionCenter.shared.openArtist(follow.name)
                                } label: {
                                    Text(follow.name)
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(Theme.text)
                                        .padding(.horizontal, 14)
                                        .frame(height: 36)
                                        .background(Theme.surface, in: Capsule())
                                }
                                .buttonStyle(PlainHit())
                            }
                        }
                        .padding(.horizontal, 18)
                    }
                }
            }
        }
    }

    private func loadExtras() async {
        if let lists = try? await API.shared.smart() { smartLists = lists }
        if let lib = try? await API.shared.library(), let liked = lib.liked,
           let detail = try? await API.shared.playlist(id: liked.id) {
            albums = AlbumSummary.group(detail.items)
        }
    }

    private func bump() {
        notice = "Your library is up to date."
        Task { await load() }
    }

    // MARK: - Sections

    /// The Downloads tile, pulled out of the playlists grid so the
    /// loading and error branches can show it too. Offline, the
    /// library call fails and the grid used to show only an error --
    /// the only way to reach downloaded songs was the "you are
    /// offline" popup. Downloads is fully local (DownloadStore loads
    /// index.json from disk, no network), so the tile is always usable.
    @ViewBuilder
    private var downloadsTile: some View {
        // Downloads: the offline playlist. Always first after
        // Taste Match, so it is there when the internet is not.
        // It shows as a normal playlist tile: the first
        // downloaded song's cover, not a generic icon.
        Button { showDownloads = true } label: {
            VStack(alignment: .leading, spacing: 8) {
                GeometryReader { geo in
                    if let first = downloads.downloaded.first,
                       let art = API.artURL(videoId: first.videoId, size: 640) {
                        Artwork(url: art)
                            .frame(width: geo.size.width, height: geo.size.width)
                            .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                    } else {
                        RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                            .fill(Theme.surfaceHi)
                            .aspectRatio(1, contentMode: .fit)
                            .overlay(
                                WebIcon(name: .download_outline, size: 34)
                                    .foregroundStyle(Theme.text)
                            )
                    }
                }
                .aspectRatio(1, contentMode: .fit)
                Text("Downloads")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text(downloads.downloaded.isEmpty ? "Songs for offline" : "\(downloads.downloaded.count) song\(downloads.downloaded.count == 1 ? "" : "s") on this iPhone")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.dim)
            }
        }
        .buttonStyle(PlainHit())
    }

    @ViewBuilder
    private var playlistsGrid: some View {
        if loading {
            if connectivity.isOffline {
                // Offline the library call never returns, so the grid
                // would sit on skeletons: show the Downloads tile
                // instead -- it is fully local and always works.
                LazyVGrid(columns: columns, spacing: 18) {
                    downloadsTile
                }
                Text("You're offline — your downloaded songs are above.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.dim)
                    .padding(.top, 12)
            } else {
                SkeletonGrid(count: 6)
            }
        } else if let error {
            LazyVGrid(columns: columns, spacing: 18) {
                downloadsTile
            }
            ErrorNote(message: error) { Task { await load() } }
        } else {
            // Taste Match is always first in the grid, even with no
            // playlists yet, so it is never hidden by an empty library.
            LazyVGrid(columns: columns, spacing: 18) {
                // Spotify-style: Taste Match lives in the Playlists grid as
                // a card, not in Settings and not as a pill above the grid.
                Button { showTaste = true } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                            .fill(Theme.accent)
                            .aspectRatio(1, contentMode: .fit)
                            .overlay(
                                WebIcon(name: .people, size: 34)
                                    .foregroundStyle(.black)
                            )
                        Text("Taste match")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        Text("Compare with a friend")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.dim)
                    }
                }
                .buttonStyle(PlainHit())
                downloadsTile
                ForEach(smartLists) { smart in
                    Button { smartOpened = smart } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            GeometryReader { geo in
                                AsyncImage(url: URL(string: smart.cover ?? "")) { phase in
                                    if let image = phase.image {
                                        image.resizable().scaledToFill()
                                    } else {
                                        RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.surfaceHi)
                                    }
                                }
                                .frame(width: geo.size.width, height: geo.size.width)
                                .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                            }
                            .aspectRatio(1, contentMode: .fit)
                            Text(smart.name)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(Theme.text)
                                .lineLimit(1)
                            Text(smart.sub ?? "\(smart.count) tracks")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.dim)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(PlainHit())
                }
                ForEach(allPlaylists) { playlist in
                    NavigationLink {
                        PlaylistView(playlistId: playlist.id, fallbackName: playlist.name)
                    } label: {
                        PlaylistTile(playlist: playlist)
                    }
                    .buttonStyle(PlainHit())
                }
            }
            .padding(.horizontal, 18)
        }
    }

    @ViewBuilder
    private var likedSection: some View {
        if let liked = payload?.liked {
            NavigationLink {
                PlaylistView(playlistId: liked.id, fallbackName: liked.name, isLiked: true)
            } label: {
                LikedHero(playlist: liked)
            }
            .buttonStyle(PlainHit())
            .padding(.horizontal, 18)
        } else if loading {
            SkeletonBlock(height: 108, radius: Theme.cardRadius, fill: Theme.surface)
                .padding(.horizontal, 18)
                .shimmer()
        } else {
            empty("Nothing liked yet")
        }
    }

    @ViewBuilder
    private var artistsSection: some View {
        let follows = payload?.follows ?? []
        if follows.isEmpty {
            empty("No followed artists")
        } else {
            VStack(spacing: 0) {
                ForEach(follows, id: \.name) { follow in
                    NavigationLink {
                        ArtistView(name: follow.name)
                    } label: {
                        HStack(spacing: 12) {
                            Circle()
                                .fill(Theme.surfaceHi)
                                .frame(width: 42, height: 42)
                                .overlay(
                                    Text(String(follow.name.prefix(1)).uppercased())
                                        .font(.system(size: 17, weight: .semibold))
                                        .foregroundStyle(Theme.text)
                                )
                            Text(follow.name)
                                .font(.system(size: 15))
                                .foregroundStyle(Theme.text)
                            Spacer()
                            WebIcon(name: .chevron_forward, size: 12)
                                .foregroundStyle(Theme.dim)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainHit())
                    Divider().overlay(Theme.hairline).padding(.leading, 72)
                }
            }
        }
    }

    private func empty(_ message: String) -> some View {
        Text(message)
            .font(.system(size: 14))
            .foregroundStyle(Theme.dim)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.top, 24)
    }

    private func load() async {
        loading = payload == nil
        error = nil
        do {
            payload = try await API.shared.library()
        } catch APIError.unauthorized {
            session.signOut()
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }
}

struct PlaylistTile: View {
    let playlist: PlaylistSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // An explicit square frame: .aspectRatio(1, .fit) alone let a
            // wide collage cover size the tile by its own width and cover
            // the card beside it.
            GeometryReader { geo in
                PlaylistArt(cover: playlist.cover, preset: playlist.preset, symbol: .albums)
                    .frame(width: geo.size.width, height: geo.size.width)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            }
            .aspectRatio(1, contentMode: .fit)
                .overlay(alignment: .topTrailing) {
                    if playlist.collab {
                        WebIcon(name: .people, size: 10)
                            .foregroundStyle(.white)
                            .padding(6)
                            .background(.black.opacity(0.55), in: Circle())
                            .padding(7)
                    }
                }
            Text(playlist.name)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
            Text("\(playlist.count) songs")
                .font(.system(size: 12))
                .foregroundStyle(Theme.dim)
        }
    }
}

/// Liked Songs gets the one non-photographic treatment in the app: a white
/// gradient plate with the heart, so it reads as a system collection, not a
/// playlist with no cover.
struct LikedHero: View {
    let playlist: PlaylistSummary

    var body: some View {
        HStack(spacing: 16) {
            RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                .fill(LinearGradient(colors: [Theme.accent, Theme.accent.opacity(0.62)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 84, height: 84)
                .overlay(
                    WebIcon(name: .heart, size: 30)
                        .foregroundStyle(Theme.bg)
                )
            VStack(alignment: .leading, spacing: 4) {
                Text(playlist.name)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text("\(playlist.count) songs")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.dim)
            }
            Spacer()
            WebIcon(name: .chevron_forward, size: 13)
                .foregroundStyle(Theme.dim)
        }
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }
}

/// An album, grouped from the tracks of a playlist (the server has no album
/// list endpoint; the Liked Songs tracks carry the album names).
struct AlbumSummary: Identifiable {
    let id = UUID()
    let name: String
    let artist: String
    let cover: URL?
    let tracks: [Track]

    /// The server's rule: 1–2 tracks is a single, 3–6 an EP, 7+ an album.
    /// A one-song "album" is not an album.
    var isAlbum: Bool { tracks.count >= 7 }

    /// The release page for this card: the existing ReleaseView (cover,
    /// Play/Shuffle, track rows). The grid tap opens it; it never plays.
    var release: Release {
        let type = tracks.count >= 7 ? "Album" : (tracks.count >= 3 ? "EP" : "Single")
        return Release(name: name, type: type, count: tracks.count, cover: cover, items: tracks)
    }

    static func group(_ tracks: [Track]) -> [AlbumSummary] {
        var order: [String] = []
        var byAlbum: [String: [Track]] = [:]
        for track in tracks {
            let album = (track.album ?? "").trimmingCharacters(in: .whitespaces)
            guard !album.isEmpty else { continue }
            if byAlbum[album] == nil { order.append(album) }
            byAlbum[album, default: []].append(track)
        }
        return order.compactMap { name in
            guard let list = byAlbum[name], !list.isEmpty else { return nil }
            return AlbumSummary(name: name, artist: list[0].artist, cover: list[0].artURL(size: 320), tracks: list)
        }
    }
}

/// A smart playlist, opened exactly like a saved one.
struct SmartPlaylistView: View {
    let smart: SmartList
    @State private var player = Player.shared
    @State private var tracks: [Track] = []
    @State private var loading = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if loading {
                        SkeletonTracks(count: 6)
                    } else {
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                            Button {
                                player.play(tracks, startAt: index)
                            } label: {
                                HStack(spacing: 12) {
                                    AsyncImage(url: track.artURL(size: 160)) { phase in
                                        if let image = phase.image {
                                            image.resizable().scaledToFill()
                                        } else {
                                            RoundedRectangle(cornerRadius: 8).fill(Theme.surfaceHi)
                                        }
                                    }
                                    .frame(width: 48, height: 48)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(track.title)
                                            .font(.system(size: 15, weight: .medium))
                                            .foregroundStyle(Theme.text)
                                            .lineLimit(1)
                                        Text(track.artist)
                                            .font(.system(size: 13))
                                            .foregroundStyle(Theme.dim)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    WebIcon(name: .play24, size: 18)
                                        .foregroundStyle(Theme.dim)
                                }
                                .padding(.horizontal, 18)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(PlainHit())
                            .trackMenu(track)
                        }
                    }
                }
                .padding(.vertical, 12)
            }
            .screenBackground()
            .navigationTitle(smart.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                if let detail = try? await API.shared.smartPlaylist(key: smart.key) {
                    tracks = detail.items
                }
                loading = false
            }
        }
    }
}
