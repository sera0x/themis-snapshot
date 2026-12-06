import SwiftUI
import UIKit

/// A name the action sheet can hand to a sheet presentation.
struct ArtistRef: Identifiable, Hashable {
    let name: String
    var id: String { name }
}

/// The artist page the web player opens from a search result or a row's
/// byline. The server has no separate artist endpoint, but its search already
/// returns the artist's catalogue plus the matching seed, which is exactly what
/// this screen draws.
struct ArtistView: View {
    let name: String

    @State private var player = Player.shared
    @State private var tracks: [Track] = []
    @State private var loading = true
    @State private var error: String?
    @State private var showNowPlaying = false
    @State private var making = false
    @State private var notice: String?
    @State private var releases: [Release] = []
    @State private var heroImage: URL?
    @State private var openRelease: Release?
    @State private var bio: String?
    @State private var origin: String?
    @State private var born: String?
    @State private var genres: [String] = []
    @State private var followerCount = 0
    @State private var monthlyListeners = 0
    @State private var similar: [SimilarArtist] = []
    @State private var totalCount = 0
    @State private var isFollowing = false
    /// About "See more / See less": the bio is truncated to 4 lines
    /// until the user asks for the rest. Toggles only this bio's
    /// line limit and its own button -- hero, Play/Shuffle, Popular,
    /// mini-player and tab bar are untouched. Expanding pushes the
    /// sections below down in normal flow; collapsing restores the
    /// exact previous layout.
    @State private var bioExpanded = false

    private var artURL: URL? { heroImage ?? tracks.first?.artURL(size: 1280) }

    /// The artist's cover already on the device (the hero art this page
    /// already loaded), if any. Synchronous and network-free, the same
    /// cachedArt-style lookup track share uses: a miss returns nil and
    /// ShareCenter downloads the art once instead of the page
    /// re-downloading art it already has.
    private var cachedArtistArt: UIImage? {
        for url in [artURL, tracks.first?.artURL(size: 768), tracks.first?.artURL(size: 320)] {
            if let url, let image = ImageStore.shared.cachedImage(for: url) { return image }
        }
        return nil
    }

    /// A URL to download the cover from when the cache missed.
    private var artistArtDownloadURL: URL? {
        tracks.first?.artURL(size: 768) ?? artURL
    }

    /// The web's artist meta: first genre, release count, song count.
    private var metaLine: String {
        let total = totalCount > 0 ? totalCount : tracks.count
        return [genres.first,
                releases.isEmpty ? nil : "\(releases.count) release\(releases.count == 1 ? "" : "s")",
                total > 0 ? "\(total) song\(total == 1 ? "" : "s")" : nil]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// The web's followers line: "1,234 monthly listeners · 567 followers".
    private var listenersLine: String {
        var parts: [String] = []
        if monthlyListeners > 0 {
            parts.append("\(monthlyListeners.formatted()) monthly listener\(monthlyListeners == 1 ? "" : "s")")
        }
        if followerCount > 0 {
            parts.append("\(followerCount.formatted()) follower\(followerCount == 1 ? "" : "s")")
        }
        return parts.joined(separator: " · ")
    }

    private var originLine: String {
        [origin, born, genres.isEmpty ? nil : genres.joined(separator: ", ")]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 18.4, weight: .bold))
            .tracking(-0.7)
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 16)
            .padding(.top, 16)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                header
                if loading {
                    SkeletonTracks(count: 8)
                        .padding(.top, 14)
                } else if let error {
                    ErrorNote(message: error) { Task { await load() } }
                        .padding(.top, 16)
                } else if tracks.isEmpty {
                    Text("No songs for this artist yet.")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.dim)
                        .padding(.horizontal, 18)
                        .padding(.top, 24)
                } else {
                    if let bio, !bio.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("About")
                                .font(.system(size: 18.4, weight: .bold))
                                .tracking(-0.7)
                                .foregroundStyle(Theme.text)
                            Text(bio)
                                .font(.system(size: 14))
                                .foregroundStyle(Theme.dim)
                                .lineLimit(bioExpanded ? nil : 4)
                            // Only for a bio long enough to be truncated
                            // (4 lines hold ~200 chars at this width): a
                            // short bio never needs the button. Sits UNDER
                            // the bio only, and toggles nothing else.
                            if bio.count > 200 {
                                Button {
                                    withAnimation(.easeInOut(duration: 0.25)) { bioExpanded.toggle() }
                                } label: {
                                    Text(bioExpanded ? "See less" : "See more")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(Theme.text)
                                }
                                .buttonStyle(PlainHit())
                                .accessibilityLabel(bioExpanded ? "Show less of the biography" : "Show more of the biography")
                            }
                            if !originLine.isEmpty {
                                Text(originLine)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(Theme.dim)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 16)
                    }
                    sectionTitle("Popular")
                    ForEach(Array(tracks.prefix(10).enumerated()), id: \.element.id) { offset, track in
                        ArtistRow(track: track, index: offset + 1,
                                  playing: player.current?.id == track.id) {
                            player.play(tracks, startAt: offset, artist: name)
                            showNowPlaying = true
                        }
                                    }
                    // The shelves sit right after the top ten, the way the
                    // web lays them out — not buried under the whole list.
                    ReleaseShelf(title: "Albums", releases: releases.filter(\.isAlbum), open: { openRelease = $0 })
                    ReleaseShelf(title: "Singles & EPs", releases: releases.filter { !$0.isAlbum }, open: { openRelease = $0 })
                    if tracks.count > 10 {
                        sectionTitle("All songs")
                        ForEach(Array(tracks.dropFirst(10).enumerated()), id: \.element.id) { offset, track in
                            ArtistRow(track: track, index: offset + 11,
                                      playing: player.current?.id == track.id) {
                                player.play(tracks, startAt: offset + 10, artist: name)
                                showNowPlaying = true
                            }
                                            }
                    }
                    if !similar.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Similar artists")
                                .font(.system(size: 18.4, weight: .bold))
                                .tracking(-0.7)
                                .foregroundStyle(Theme.text)
                                .padding(.horizontal, 16)
                                .padding(.top, 16)
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 14) {
                                    ForEach(similar, id: \.name) { sim in
                                        NavigationLink { ArtistView(name: sim.name) } label: {
                                            VStack(spacing: 8) {
                                                if let thumb = sim.thumbnail, let url = URL(string: thumb) {
                                                    Artwork(url: url)
                                                        .frame(width: 96, height: 96)
                                                        .clipShape(Circle())
                                                } else {
                                                    Circle().fill(Theme.surfaceHi)
                                                        .frame(width: 96, height: 96)
                                                        .overlay(
                                                            Text(String(sim.name.prefix(1)).uppercased())
                                                                .font(.system(size: 32, weight: .bold))
                                                                .foregroundStyle(Theme.dim)
                                                        )
                                                }
                                                Text(sim.name)
                                                    .font(.system(size: 13, weight: .medium))
                                                    .foregroundStyle(Theme.text)
                                                    .lineLimit(1)
                                            }
                                            .frame(width: 96)
                                        }
                                        .buttonStyle(PlainHit())
                                    }
                                }
                                .padding(.horizontal, 16)
                            }
                        }
                    }
                }
            }
            .padding(.bottom, 220)
        }
        .scrollIndicators(.hidden)
        .screenBackground()
        // Full-screen hero: the art runs under the status bar and the
        // nav bar (whose background is already hidden), so there is no
        // dark strip across the top.
        .ignoresSafeArea(edges: .top)
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)

        .fullScreenCover(isPresented: $showNowPlaying) { NowPlayingView() }
        .navigationDestination(item: $openRelease) { rel in
            ReleaseView(release: rel, artistTracks: tracks)
        }
        .task { if tracks.isEmpty { await load() } }
        .task { await loadFollow() }
    }

    private func loadFollow() async {
        isFollowing = (try? await API.shared.follows())?
            .contains { $0.name.lowercased() == name.lowercased() } ?? false
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            // HERO — iOS 27 artist page: the art is full-bleed at the top
            // and fades into the page background, instead of a small
            // circle. The name sits on the background, not on the photo.
            ZStack(alignment: .bottomLeading) {
                if let artURL {
                    Artwork(url: artURL)
                        .frame(maxWidth: .infinity)
                        .frame(height: 370)
                        .clipped()
                } else {
                    Theme.surfaceHi
                        .frame(height: 370)
                }
                LinearGradient(
                    colors: [Theme.bg.opacity(0), Theme.bg.opacity(0.55), Theme.bg],
                    startPoint: .top, endPoint: .bottom
                )
                .frame(height: 370)
            }
            .frame(height: 370)

            // Name + meta, left-aligned and large, the way iOS 27 sets it.
            VStack(alignment: .leading, spacing: 4) {
                Text(name)
                    .font(.system(size: 28, weight: .bold))
                    .tracking(-0.5)
                    .foregroundStyle(Theme.text)
                if !metaLine.isEmpty {
                    Text(metaLine)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.dim)
                }
                if !listenersLine.isEmpty {
                    Text(listenersLine)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.dim)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)

            // ACTION ROW — Share, Play, Follow. Follow is a capsule,
            // not a star (THEMIS uses a heart for like and a Follow
            // button for artists). Shuffle + Make Playlist stay, as a
            // quieter row below. The three sit as one centred group with
            // tight spacing, not stretched to the edges. Share sits in
            // the "i" button's old spot (same 44pt circle): the About
            // section below already shows the bio, so the "i" was
            // redundant; Share opens the artist's card + link.
            // Play stays in the middle of the group; Follow keeps its
            // capsule and its shrink, so it still cannot run off the
            // right edge.
            HStack(spacing: 16) {
                // Share: the artist's Spine card + link, in the
                // system share sheet.
                Button {
                    Haptics.light()
                    ShareCenter.shared.shareArtist(name: name, art: cachedArtistArt,
                                                   artURL: artistArtDownloadURL)
                } label: {
                    ZStack {
                        Circle().fill(Theme.surfaceHi)
                        WebIcon(name: .share24, size: 20)
                            .foregroundStyle(Theme.text)
                    }
                    .frame(width: 44, height: 44)
                }
                .buttonStyle(PlainHit())
                .accessibilityLabel("Share artist")
                // Play: the big white circle, centre of the group.
                Button {
                    guard !tracks.isEmpty else { return }
                    player.play(tracks, startAt: 0, artist: name)
                    showNowPlaying = true
                } label: {
                    ZStack {
                        Circle().fill(Color.white)
                        WebIcon(name: .play, size: 26)
                            .foregroundStyle(Color.black)
                    }
                    .frame(width: 72, height: 72)
                    .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
                }
                .buttonStyle(PlainHit())
                .disabled(tracks.isEmpty)
                .opacity(tracks.isEmpty ? 0.4 : 1)
                // Follow: white capsule on the right.
                Button {
                    Task {
                        if let following = try? await API.shared.toggleFollow(name: name) {
                            isFollowing = following
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isFollowing ? "checkmark" : "plus")
                            .font(.system(size: 12, weight: .semibold))
                        Text(isFollowing ? "Following" : "Follow")
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .foregroundStyle(isFollowing ? Color.black.opacity(0.6) : Color.black)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.white, in: Capsule())
                }
                .buttonStyle(PlainHit())
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, 18)
            .padding(.top, 20)

            // Shuffle + Make Playlist, quieter, below the action row.
            HStack(spacing: 12) {
                Button {
                    guard !tracks.isEmpty else { return }
                    player.play(tracks.shuffled(), startAt: 0, artist: name)
                    showNowPlaying = true
                } label: {
                    HStack(spacing: 7) {
                        WebIcon(name: .shuffle, size: 13)
                        Text("Shuffle").font(.system(size: 15, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(Theme.surfaceHi, in: Capsule())
                }
                .buttonStyle(PlainHit())
                .disabled(tracks.isEmpty)
                .opacity(tracks.isEmpty ? 0.4 : 1)

                Button {
                    Task { await makePlaylist() }
                } label: {
                    HStack(spacing: 7) {
                        if making {
                            EqBars(color: .white, height: 11)
                        } else {
                            WebIcon(name: .add_circle_outline, size: 16)
                                .foregroundStyle(.white)
                        }
                        Text("Playlist").font(.system(size: 15, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(Theme.surfaceHi, in: Capsule())
                }
                .buttonStyle(PlainHit())
                .disabled(making || tracks.isEmpty)
                .opacity(tracks.isEmpty ? 0.4 : 1)
                .accessibilityLabel("Make a playlist from this artist")
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)

            if let notice {
                InAppNotice(text: notice, good: !notice.lowercased().contains("could not"))
                    .padding(.horizontal, 18)
                    .padding(.top, 10)
            }

            // LATEST RELEASE — iOS 27 gives the newest release its own
            // glass card, split out of the discography. Cover + type/year
            // + title, tap to open it.
            if let latest = releases.max(by: { ($0.year ?? 0) < ($1.year ?? 0) }) {
                Button { openRelease = latest } label: {
                    HStack(spacing: 12) {
                        Artwork(url: latest.cover)
                            .frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(latest.subtitle.uppercased())
                                .font(.system(size: 10.5, weight: .semibold))
                                .tracking(0.8)
                                .foregroundStyle(Theme.dim)
                            Text(latest.name)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Theme.text)
                                .lineLimit(2)
                        }
                        Spacer()
                        ZStack {
                            Circle().fill(Theme.surfaceHi)
                            WebIcon(name: .add, size: 16)
                                .foregroundStyle(.white)
                        }
                        .frame(width: 36, height: 36)
                    }
                    .padding(12)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.glassLine, lineWidth: 1))
                }
                .buttonStyle(PlainHit())
                .padding(.horizontal, 18)
                .padding(.top, 16)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// The server searches the artist's catalogue and writes a real playlist,
    /// so the result survives a restart and is in the Library tab immediately.
    private func makePlaylist() async {
        guard !making else { return }
        making = true
        notice = nil
        defer { making = false }
        do {
            let playlist = try await API.shared.playlistFromArtist(name)
            notice = "\(playlist.name) added to your library — \(playlist.count) songs."
        } catch {
            notice = error.localizedDescription
        }
    }

    private func load() async {
        loading = tracks.isEmpty
        error = nil
        do {
            // The server's /artist returns the whole catalogue, the bio and
            // the counts. Search only ever returned a top slice, which is
            // why the page showed 24 songs and no albums.
            if let detail = try? await API.shared.artist(name) {
                let playable = detail.tracks.filter(\.isPlayable)
                if !playable.isEmpty {
                    tracks = playable
                    releases = detail.releases
                    heroImage = detail.image
                    bio = detail.bio
                    origin = detail.origin
                    born = detail.born
                    genres = detail.genres
                    followerCount = detail.followerCount
                    monthlyListeners = detail.monthlyListeners
                    similar = detail.similar
                    totalCount = detail.count
                    loading = false
                    return
                }
            }
            let payload = try await API.shared.search(name, similar: false)
            var seen = Set<String>()
            var merged: [Track] = []
            for track in payload.artistTracks + payload.results {
                guard track.isPlayable else { continue }
                let key = "\(track.title.lowercased())|\(track.artist.lowercased())"
                if seen.contains(key) { continue }
                seen.insert(key)
                merged.append(track)
            }
            // Keep this artist's own recordings. The search also returns
            // covers, features and same-word songs, and a profile made of
            // those is not a profile; if there are too few, show the list as
            // the server ranked it rather than an empty page.
            let target = name.lowercased()
            let own = merged.filter { $0.artist.lowercased().contains(target) }
            tracks = Array((own.count >= 3 ? own : merged).prefix(60))
            totalCount = tracks.count
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }
}

private struct ArtistRow: View {
    let track: Track
    let index: Int
    var playing: Bool
    var onPlay: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text("\(index)")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(playing ? Theme.accent : Theme.dim)
                .frame(width: 20, alignment: .trailing)

            Button {
                onPlay()
            } label: {
                HStack(spacing: 12) {
                    Artwork(url: track.artURL(size: 240))
                        .frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title)
                            .font(.system(size: 14.5, weight: .medium))
                            .foregroundStyle(playing ? Theme.accent : Theme.text)
                            .lineLimit(1)
                        Text(track.artist)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.dim)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if playing {
                        EqBars(color: Theme.accent)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainHit())

            Button {
                ActionCenter.shared.present(track)
            } label: {
                WebIcon(name: .ellipsis_horizontal, size: 20)
                    .foregroundStyle(Theme.dim)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressScale())
            .accessibilityLabel("More options")
        }
        .padding(.horizontal, 18)
        .trackMenu(track)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                Player.shared.addToQueue(track)
                ToastCenter.shared.show("Added to queue.")
            } label: {
                Label("Queue", systemImage: "text.line.first.and.arrowtriangle.forward")
            }
            .tint(Theme.accent)
        }
        .padding(.vertical, 6)
    }
}


/// A horizontal shelf of albums or singles under an artist's songs.
private struct ReleaseShelf: View {
    let title: String
    let releases: [Release]
    var open: (Release) -> Void

    var body: some View {
        if !releases.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(title)
                    .font(.system(size: 18.4, weight: .bold))
                    .tracking(-0.7)
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 16)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 13) {
                        ForEach(releases) { rel in
                            Button { open(rel) } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    Artwork(url: rel.cover)
                                        .frame(width: 148, height: 148)
                                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    Text(rel.name)
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(Theme.text)
                                        .lineLimit(1)
                                    Text(rel.subtitle)
                                        .font(.system(size: 12))
                                        .foregroundStyle(Theme.dim)
                                        .lineLimit(1)
                                }
                                .frame(width: 148, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(PressScale(scale: 0.96))
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .padding(.top, 26)
        }
    }
}

/// One album / single / EP: cover, Play + Shuffle, and its songs. Falls back
/// to the artist's songs from that album when the server sent no item list,
/// like the web's `rel.items || catalog`.
struct ReleaseView: View {
    let release: Release
    let artistTracks: [Track]

    @State private var player = Player.shared
    @State private var library = LibraryState.shared
    @State private var showNowPlaying = false

    private var allSongsLiked: Bool {
        !songs.isEmpty && songs.allSatisfy { library.isLiked($0) }
    }

    private var songs: [Track] {
        let own = release.items.filter(\.isPlayable)
        if !own.isEmpty { return own }
        return artistTracks.filter { ($0.album ?? "").lowercased() == release.name.lowercased() }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                VStack(spacing: 14) {
                    Artwork(url: release.cover)
                        .frame(width: 220, height: 220)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .padding(.top, 12)
                    VStack(spacing: 4) {
                        Text(release.name)
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(Theme.text)
                            .multilineTextAlignment(.center)
                        Text(release.subtitle)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.dim)
                    }
                    HStack(spacing: 12) {
                        Button {
                            guard !songs.isEmpty else { return }
                            player.play(songs, startAt: 0); showNowPlaying = true
                        } label: {
                            Text("Play").font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.black)
                                .frame(maxWidth: .infinity).frame(height: 44)
                                .background(Color.white, in: Capsule())
                        }
                        Button {
                            guard !songs.isEmpty else { return }
                            player.play(songs.shuffled(), startAt: 0); showNowPlaying = true
                        } label: {
                            Text("Shuffle").font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity).frame(height: 44)
                                .background(Theme.surfaceHi, in: Capsule())
                        }

                        // Liking an album likes every song on it, so they
                        // all land in Liked Songs.
                        Button {
                            guard !songs.isEmpty else { return }
                            Task { await LibraryState.shared.setLikedAll(songs, to: !allSongsLiked) }
                        } label: {
                            WebIcon(name: allSongsLiked ? .heart : .heart_outline, size: 18)
                                .foregroundStyle(allSongsLiked ? .white : .white.opacity(0.55))
                                .frame(width: 44, height: 44)
                                .background(Theme.surfaceHi, in: Circle())
                        }
                        .buttonStyle(PressScale(scale: 0.96))
                        .disabled(songs.isEmpty)
                        .opacity(songs.isEmpty ? 0.4 : 1)
                        .accessibilityLabel(allSongsLiked ? "Remove all songs from Liked Songs" : "Add all songs to Liked Songs")
                    }
                    .buttonStyle(PressScale(scale: 0.96))
                    .disabled(songs.isEmpty)
                    .opacity(songs.isEmpty ? 0.4 : 1)
                    .padding(.horizontal, 18)
                }
                .frame(maxWidth: .infinity)

                if songs.isEmpty {
                    Text("No songs listed for this release.")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.dim)
                        .padding(.horizontal, 18).padding(.top, 24)
                } else {
                    ForEach(Array(songs.enumerated()), id: \.element.id) { offset, track in
                        TrackRow(track: track, playing: player.current?.id == track.id) {
                            player.play(songs, startAt: offset); showNowPlaying = true
                        }
                        .padding(.horizontal, 16)
                    }
                    .padding(.top, 18)
                }
            }
            .padding(.bottom, 160)
        }
        .scrollIndicators(.hidden)
        .screenBackground()
        .navigationTitle(release.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .fullScreenCover(isPresented: $showNowPlaying) { NowPlayingView() }
    }
}
