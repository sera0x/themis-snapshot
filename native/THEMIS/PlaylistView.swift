import SwiftUI

/// A playlist or Liked Songs: cover header, count and running time, Play and
/// Shuffle, then a numbered list. The header shrinks into the navigation bar as
/// the list scrolls, which is the layout the system Music app uses and the one
/// people already know how to read.
struct PlaylistView: View {
    let playlistId: String
    let fallbackName: String
    var isLiked: Bool = false

    @State private var player = Player.shared
    @State private var nav = Navigation.shared
    @State private var tracks: [Track] = []
    @State private var name: String = ""
    @State private var loading = true
    @State private var error: String?
    @State private var wash: Color?
    @State private var showNowPlaying = false
    @State private var downloads = DownloadStore.shared
    @State private var connectivity = Connectivity.shared
    @State private var library = LibraryState.shared
    @State private var cover: String?
    @State private var preset: String?
    @State private var collabCode: String?
    @State private var owner = true
    @State private var showCover = false
    @State private var showInvite = false

    private var totalSeconds: Int {
        tracks.reduce(0) { $0 + (($1.durationMs ?? 0) / 1000) }
    }

    private var allTracksLiked: Bool {
        !tracks.isEmpty && tracks.allSatisfy { library.isLiked($0) }
    }

    /// One artist only: every track names the same artist. A playlist
    /// like that carries no music art in the list; a mixed one shows
    /// each song's cover.
    private var isSingleArtist: Bool {
        let artists = Set(tracks.map { $0.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        return artists.count == 1 && !(artists.first ?? "").isEmpty
    }

    var body: some View {
        ZStack(alignment: .top) {
            ArtworkWash(color: wash)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    header
                        .padding(.bottom, 10)

                    if loading {
                        SkeletonTracks(count: 9)
                            .padding(.top, 10)
                    } else if let error {
                        ErrorNote(message: error) { Task { await load() } }
                    } else {
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { offset, track in
                            PlaylistRow(index: offset + 1,
                                        track: track,
                                        playing: player.current?.id == track.id,
                                        showArt: !isSingleArtist) {
                                player.play(tracks, startAt: offset)
                            }
                        }
                    }
                }
                // The floating mini player (56) + gap (8) + tab bar
                // (~56) + bottom padding (15) cover about 135pt; 90pt of
                // bottom padding left the last tracks hidden behind them.
                .padding(.bottom, 160)
            }
            .scrollIndicators(.hidden)
        }
        .screenBackground()
        .navigationTitle(name.isEmpty ? fallbackName : name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)

        .fullScreenCover(isPresented: $showNowPlaying) { NowPlayingView() }
        .onAppear { nav.libraryPushed = true }
        .onDisappear { nav.libraryPushed = false }
        .task { if tracks.isEmpty { await load() } }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 16) {
            Group {
                if let value = preset, let builtIn = CoverPreset(rawValue: value) {
                    builtIn.gradient
                        .overlay(
                            WebIcon(name: builtIn.symbol, size: 44)
                                .foregroundStyle(Color.white.opacity(0.85))
                                .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
                        )
                } else {
                    HeroArtwork(url: API.mediaURL(cover) ?? tracks.first?.artURL(size: 1200),
                                size: 152,
                                color: $wash)
                }
            }
            .frame(width: 152, height: 152)
            .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .shadow(color: .black.opacity(0.5), radius: 24, y: 14)
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 5) {
                Text(name.isEmpty ? fallbackName : name)
                    .font(.system(size: 27, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(2)
                HStack(spacing: 7) {
                    Text("\(tracks.count) songs" + (totalSeconds > 0 ? " · \(TrackRow.clock(Double(totalSeconds)))" : ""))
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.dim)
                    if collabCode != nil {
                        Label {
                            Text(owner ? "Collaborative" : "Shared with you")
                        } icon: {
                            WebIcon(name: .people, size: 11)
                        }
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.text)
                            .padding(.horizontal, 8)
                            .frame(height: 22)
                            .background(Color.white.opacity(0.10), in: Capsule())
                    }
                }
            }

            HStack(spacing: 12) {
                Button {
                    guard !tracks.isEmpty else { return }
                    player.play(tracks, startAt: 0)
                    showNowPlaying = true
                } label: {
                    HStack(spacing: 7) {
                        WebIcon(name: .play, size: 16).font(.system(size: 14, weight: .bold))
                        Text("Play").font(.system(size: 15, weight: .semibold))
                    }
                    .foregroundStyle(Color.black)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(Color.white, in: Capsule())
                }
                .buttonStyle(PlainHit())
                .disabled(tracks.isEmpty)
                .opacity(tracks.isEmpty ? 0.4 : 1)

                Button {
                    guard !tracks.isEmpty else { return }
                    let shuffled = tracks.shuffled()
                    player.play(shuffled, startAt: 0)
                    showNowPlaying = true
                } label: {
                    HStack(spacing: 7) {
                        WebIcon(name: .shuffle, size: 16).font(.system(size: 14, weight: .bold))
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

                Button(action: downloadAll) {
                    ZStack {
                        Circle().fill(Theme.surfaceHi)
                        if downloads.activeCount > 0 {
                            EqBars(color: .white, height: 11)
                        } else {
                            WebIcon(name: .download_outline, size: 17)
                                .foregroundStyle(.white)
                        }
                    }
                    .frame(width: 44, height: 44)
                }
                .buttonStyle(PlainHit())
                .disabled(tracks.isEmpty || connectivity.isOffline)
                .opacity(tracks.isEmpty || connectivity.isOffline ? 0.4 : 1)
                .accessibilityLabel("Download this playlist")

                // Liking a playlist likes every song in it, so they all
                // land in Liked Songs. Not shown on Liked Songs itself.
                if !isLiked {
                    Button {
                        guard !tracks.isEmpty else { return }
                        Task { await LibraryState.shared.setLikedAll(tracks, to: !allTracksLiked) }
                    } label: {
                        ZStack {
                            Circle().fill(Theme.surfaceHi)
                            WebIcon(name: allTracksLiked ? .heart : .heart_outline, size: 17)
                                .foregroundStyle(allTracksLiked ? .white : .white.opacity(0.55))
                        }
                        .frame(width: 44, height: 44)
                    }
                    .buttonStyle(PlainHit())
                    .disabled(tracks.isEmpty)
                    .opacity(tracks.isEmpty ? 0.4 : 1)
                    .accessibilityLabel(allTracksLiked ? "Remove all songs from Liked Songs" : "Add all songs to Liked Songs")
                }

                if !isLiked {
                    Menu {
                        Button {
                            showCover = true
                        } label: {
                            Label {
                                Text("Change cover")
                            } icon: {
                                WebIcon(name: .image_outline, size: 16)
                            }
                        }
                        Button {
                            showInvite = true
                        } label: {
                            Label {
                                Text(owner ? "Invite friends" : "Share this playlist")
                            } icon: {
                                WebIcon(name: .person_add, size: 16)
                            }
                        }
                    } label: {
                        ZStack {
                            Circle().fill(Theme.surfaceHi)
                            WebIcon(name: .ellipsis_horizontal, size: 20)
                                .foregroundStyle(.white)
                        }
                        .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Playlist options")
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .task(id: preset) {
            if let value = preset, let builtIn = CoverPreset(rawValue: value) {
                wash = builtIn.colors.first
            }
        }
        .sheet(isPresented: $showCover) {
            CoverPickerView(playlistId: playlistId, currentPreset: preset) { saved in
                cover = saved.cover
                preset = saved.preset
            }
            .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showInvite) {
            CollabInviteView(playlistId: playlistId,
                             playlistName: name.isEmpty ? fallbackName : name,
                             existingCode: collabCode) { code in
                collabCode = code
            }
            .preferredColorScheme(.dark)
        }
    }

    /// Downloads every song that is not already on disk. Copies go through the
    /// same store the row menu uses, so progress shows in both places.
    private func downloadAll() {
        let pending = tracks.filter { !downloads.isDownloaded($0.videoId) }
        guard !pending.isEmpty else {
            ToastCenter.shared.show("Already downloaded.")
            return
        }
        for track in pending {
            downloads.download(track)
        }
        ToastCenter.shared.show("Downloading \(pending.count) song\(pending.count == 1 ? "" : "s")…")
    }

    private func load() async {
        loading = tracks.isEmpty
        error = nil
        do {
            let payload = try await API.shared.playlist(id: playlistId)
            tracks = payload.items.filter { $0.isPlayable }
            if name.isEmpty { name = payload.name }
            cover = payload.cover
            preset = payload.preset
            collabCode = payload.collabCode
            owner = payload.owner
        } catch APIError.unauthorized {
            Session.shared.signOut()
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }
}

struct PlaylistRow: View {
    let index: Int
    let track: Track
    var playing: Bool
    var showArt: Bool = false
    var onPlay: () -> Void
    @State private var downloads = DownloadStore.shared

    var body: some View {
        HStack(spacing: 6) {
            if showArt {
                // A mixed playlist shows each song's cover in the list.
                Artwork(url: track.artURL(size: 240), fallbacks: track.artFallbacks)
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(.leading, 18)
            } else {
                // One artist: no music art in the list, just the number.
                Text("\(index)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(playing ? Theme.accent : Theme.dim)
                    .frame(width: 20, alignment: .trailing)
                    .padding(.leading, 18)
            }

            Button(action: onPlay) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(playing ? Theme.accent : Theme.text)
                            .lineLimit(1)
                        Text(track.artist)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.dim)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if downloads.isDownloaded(track.videoId) {
                        OfflineBadge()
                    }
                    if playing {
                        EqBars(color: Theme.accent)
                    }
                }
                .padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainHit())

            Button {
                ActionCenter.shared.present(track)
            } label: {
                WebIcon(name: .ellipsis_horizontal, size: 20)
                    .foregroundStyle(Theme.dim)
                    .frame(width: 34, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlainHit())
            .accessibilityLabel("More options")
            .padding(.trailing, 12)
        }
        .trackMenu(track)
    }
}
