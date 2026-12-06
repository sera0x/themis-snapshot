import SwiftUI

/// Liked Songs and the user's playlists, shared by every row instead of being
/// fetched once per screen. The heart has to look right on Home, in Search, in
/// a playlist and on the full player at the same moment.
@MainActor
@Observable
final class LibraryState {
    static let shared = LibraryState()

    private(set) var liked: Set<String> = []
    private(set) var playlists: [PlaylistSummary] = []
    private var loadedLikes = false

    func isLiked(_ track: Track) -> Bool {
        guard let videoId = track.videoId else { return false }
        return liked.contains(videoId)
    }

    func refresh() async {
        // Liked ids and the library do not depend on each other: run them
        // together, like the web loads its library in parallel.
        async let ids = API.shared.likedVideoIds()
        async let payload = API.shared.library()
        if let ids = try? await ids {
            liked = ids
            loadedLikes = true
        }
        if let payload = try? await payload {
            playlists = payload.playlists
        }
    }

    func refreshPlaylists() async {
        if let payload = try? await API.shared.library() {
            playlists = payload.playlists
        }
    }

    /// True when every song in the list is already in Liked Songs.
    func allLiked(_ tracks: [Track]) -> Bool {
        let ids = tracks.compactMap(\.videoId)
        return !ids.isEmpty && ids.allSatisfy { liked.contains($0) }
    }

    /// Like (or unlike) a whole album / playlist at once. Optimistic,
    /// then reconciled on the next library refresh, like the single toggle.
    func setLikedAll(_ tracks: [Track], to liked: Bool) async {
        let ids = tracks.compactMap(\.videoId)
        guard !ids.isEmpty else { return }
        if liked { ids.forEach { self.liked.insert($0) } }
        else { ids.forEach { self.liked.remove($0) } }
        ToastCenter.shared.show(liked ? "Added \(ids.count) songs to Liked Songs" : "Removed \(ids.count) songs from Liked Songs")
        do {
            try await API.shared.setLiked(tracks, liked: liked)
        } catch {
            // Same rule as the single toggle: do not revert the optimistic
            // flip on a failed POST; the next refresh reconciles it.
        }
    }

    /// Optimistic, then reconciled with what the server stored.
    /// (dt/150) SET, not toggle: POST /likes toggles server-side, so a
    /// retry flipped the heart back and the app never reverted honestly.
    /// /likes/batch takes like: bool, so a retry is idempotent. On a
    /// failed POST (after one retry) the heart reverts to the true state
    /// and says so — a wrong heart is worse than a slow one.
    func toggleLike(_ track: Track) async {
        defer { Player.shared.syncLikeCommand() }
        guard let videoId = track.videoId else { return }
        let wasLiked = liked.contains(videoId)
        let wantLiked = !wasLiked
        if wasLiked { liked.remove(videoId) } else { liked.insert(videoId) }
        // The heart filling is not feedback on its own: say so, like
        // every other action does ("Added to queue", "Link copied").
        ToastCenter.shared.show(wasLiked ? "Removed from Liked Songs" : "Added to Liked Songs")
        // The Home Screen Like action becomes Remove, and vice versa.
        Task { @MainActor in ShortcutCenter.update() }
        do {
            try await API.shared.setLiked([track], liked: wantLiked)
        } catch {
            // One retry: a slow server often fails the first POST.
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            do {
                try await API.shared.setLiked([track], liked: wantLiked)
            } catch {
                // Honest revert: the server never stored it, so the
                // heart goes back to the true state instead of lying.
                if wasLiked { liked.insert(videoId) } else { liked.remove(videoId) }
                ToastCenter.shared.show("Couldn't save that like — try again")
            }
        }
    }
}

/// One place that decides which track the action sheet is about, so a row in
/// any tab can open the same sheet the web player opens on long-press.
@MainActor
@Observable
final class ActionCenter {
    static let shared = ActionCenter()
    var track: Track?
    var artist: String?

    func present(_ track: Track) {
        self.track = track
    }

    func openArtist(_ name: String) {
        hideKeyboard()
        let trimmed = name.split(separator: ",").first.map(String.init) ?? name
        artist = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Sheet

struct TrackActionSheet: View {
    let track: Track

    @State private var library = LibraryState.shared
    @State private var downloads = DownloadStore.shared
    @State private var connectivity = Connectivity.shared
    @State private var player = Player.shared
    @State private var lyricsSettings = LyricsSettings.shared
    @State private var lyricsAvail = LyricsAvailability.shared
    @StateObject private var share = ShareCenter.shared
    @State private var showPlaylists = false
    @State private var showLanguages = false
    @State private var playlistName = ""
    @State private var creating = false
    @State private var notice: String?

    private var liked: Bool { library.isLiked(track) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Capsule()
                .fill(Theme.hairline)
                .frame(width: 36, height: 4)
                .frame(maxWidth: .infinity)
                .padding(.top, 10)

            HStack(spacing: 12) {
                Artwork(url: track.artURL(size: 240))
                    .frame(width: 46, height: 46)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text(track.artist)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.dim)
                        .lineLimit(1)
                }
                .frame(minWidth: 0, maxWidth: .infinity)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 10)

            ScrollView {
                VStack(spacing: 0) {
                    row(.add, "Add to queue", "end of queue") {
                        player.addToQueue(track)
                        ActionCenter.shared.track = nil
                    }
                    row(.play_forward, "Play next", "up next") {
                        player.playNext(track)
                        ActionCenter.shared.track = nil
                    }
                    row(liked ? .heart : .heart_outline, liked ? "Remove from Liked Songs" : "Like", nil) {
                        Task { await library.toggleLike(track) }
                    }
                    row(.add_circle_outline, "Add to playlist", nil) {
                        showPlaylists.toggle()
                        if showPlaylists { Task { await library.refreshPlaylists() } }
                    }
                    if showPlaylists {
                        playlistPicker
                    }
                    if downloads.isDownloaded(track.videoId) || downloads.localURL(for: track) != nil {
                        row(.trash, "Remove download", downloads.sizeText(downloads.item(for: track)?.bytes ?? 0)) {
                            downloads.remove(track.videoId ?? "")
                            notice = "Download removed."
                            ToastCenter.shared.show("Download removed.")
                        }
                    } else {
                    row(.download_outline, "Download",
                            connectivity.isOffline ? "needs internet" : "keep offline",
                            disabled: connectivity.isOffline) {
                            // This sheet is a custom overlay, not a system
                            // sheet, so @Environment dismiss does nothing
                            // and the sheet stayed up hiding the toast.
                            // Close it by clearing the track, then toast.
                            ActionCenter.shared.track = nil
                            downloads.download(track)
                            notice = "Downloading."
                            ToastCenter.shared.show("Downloading…")
                        }
                    }
                    row(.person, "Go to artist", nil) {
                        ActionCenter.shared.openArtist(track.artist)
                        ActionCenter.shared.track = nil
                    }
                    row(.image_outline, "Share artwork", "save or send the card") {
                        share.shareArtwork(track: track)
                    }
                    // Lyrics rows: only when the track is known to have
                    // lyrics. While the check is still running they show
                    // disabled; when the track has none they are hidden
                    // entirely -- the menu knows, so the user never taps
                    // one of them on a track that has no lyrics.
                    if lyricsAvail.state(for: track) != .noLyrics {
                        let lstate = lyricsAvail.state(for: track)
                        row(.swap_horizontal, "Translate lyrics",
                            lstate != .hasLyrics ? "Checking for lyrics…" : (lyricsSettings.translateOn ? "\(lyricsSettings.translateLanguage) · On" : lyricsSettings.translateLanguage),
                            checked: lyricsSettings.translateOn,
                            disabled: lstate != .hasLyrics) {
                            lyricsSettings.translateOn.toggle()
                            showLanguages = lyricsSettings.translateOn
                        }
                        if showLanguages, lyricsSettings.translateOn, lstate == .hasLyrics {
                            languagePicker
                        }
                        row(.sparkles_outline, "Meanings",
                            lstate != .hasLyrics ? "Checking for lyrics…" : (lyricsSettings.meaningsOn ? "AI-generated · On" : "AI-generated line meanings"),
                            checked: lyricsSettings.meaningsOn,
                            disabled: lstate != .hasLyrics) {
                            lyricsSettings.meaningsOn.toggle()
                        }
                        row(.document_text_outline, "Share lyrics",
                            lstate != .hasLyrics ? "Checking for lyrics…" : nil,
                            disabled: lstate != .hasLyrics) {
                            share.shareLyrics(track: track)
                        }
                    }

                    if let notice = notice ?? share.notice {
                        Text(notice)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.dim)
                            .padding(.top, 12)
                    }

                    Button("Close") { ActionCenter.shared.track = nil }
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                        .padding(.horizontal, 20)
                        .padding(.top, 14)
                        .padding(.bottom, 20)
                }
            }
        }
        // (1.17dn) Finite width cap, the same guarantee that fixed
        // the main player in 1.17dk and the queue sheet: a long
        // track title (lineLimit(1) in the header) reports its full
        // unwrapped ideal width and inflated this menu past the
        // screen, clipping the title. The cap clamps the menu to
        // the screen; the header truncates inside it.
        .frame(maxWidth: UIScreen.main.bounds.width - 16)
        .background(Theme.bg)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.hidden)
        .preferredColorScheme(.dark)
        .onAppear {
            Task { await library.refresh() }
            Task { await lyricsAvail.check(track: track) }
        }
    }

    /// The Translate target language, as chips. Tapping one sets it
    /// (remembered in UserDefaults by LyricsSettings) and the lyrics
    /// panel reloads in that language.
    private var languagePicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(TranslateLanguage.allCases) { lang in
                    Button {
                        lyricsSettings.translateLanguage = lang.rawValue
                    } label: {
                        Text(lang.rawValue)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(lyricsSettings.translateLanguage == lang.rawValue ? Theme.bg : Theme.text)
                            .padding(.horizontal, 12)
                            .frame(height: 32)
                            .background(
                                lyricsSettings.translateLanguage == lang.rawValue
                                    ? Theme.accent
                                    : Theme.surface,
                                in: Capsule())
                    }
                    .buttonStyle(PlainHit())
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 6)
        }
    }

    private func row(_ icon: WebIconName, _ title: String, _ subtitle: String?, checked: Bool = false, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                WebIcon(name: icon, size: 18)
                    .foregroundStyle(disabled ? Theme.dim : Theme.text)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(disabled ? Theme.dim : Theme.text)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.dim)
                    }
                }
                Spacer(minLength: 8)
                if checked {
                    WebIcon(name: .checkmark, size: 18)
                        .foregroundStyle(Theme.text)
                }
            }
            .padding(.horizontal, 20)
            .frame(height: 55)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainHit())
        .disabled(disabled)
        .opacity(disabled ? 0.55 : 1)
    }

    private var playlistPicker: some View {
        VStack(spacing: 6) {
            ForEach(library.playlists) { playlist in
                Button {
                    Task {
                        try? await API.shared.addToPlaylist(id: playlist.id, track: track)
                        notice = "Added to \(playlist.name)."
                        ToastCenter.shared.show("Added to \(playlist.name).")
                        showPlaylists = false
                    }
                } label: {
                    HStack {
                        Text(playlist.name)
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.text)
                        Spacer()
                        Text("\(playlist.count)")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.dim)
                    }
                    .padding(.horizontal, 20)
                    .frame(height: 40)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlainHit())
            }
            HStack(spacing: 8) {
                TextField("New playlist", text: $playlistName)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 12)
                    .frame(height: 40)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                Button {
                    createAndAdd()
                } label: {
                    ZStack {
                        RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).fill(Theme.accent)
                        if creating {
                            EqBars(color: Theme.bg, height: 9)
                        } else {
                            Text("Create")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.bg)
                        }
                    }
                    .frame(width: 82, height: 40)
                }
                .buttonStyle(PlainHit())
                .disabled(playlistName.trimmingCharacters(in: .whitespaces).isEmpty || creating)
                .opacity(playlistName.trimmingCharacters(in: .whitespaces).isEmpty ? 0.5 : 1)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
        }
    }

    private func createAndAdd() {
        let name = playlistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        creating = true
        Task {
            defer { creating = false }
            do {
                let playlist = try await API.shared.createPlaylist(name: name)
                try await API.shared.addToPlaylist(id: playlist.id, track: track)
                await library.refreshPlaylists()
                playlistName = ""
                showPlaylists = false
                notice = "Added to \(playlist.name)."
                ToastCenter.shared.show("Added to \(playlist.name).")
            } catch {
                notice = error.localizedDescription
            }
        }
    }
}

/// The long-press menu every track row gets. It carries the same actions as
/// the sheet so nothing needs a trip to the full player.
struct TrackMenu: View {
    let track: Track
    @State private var library = LibraryState.shared
    @State private var downloads = DownloadStore.shared
    @State private var connectivity = Connectivity.shared

    var body: some View {
        Button {
            Player.shared.playNext(track)
        } label: { Label { Text("Play next") } icon: { WebIcon(name: .play_forward, size: 16) } }

        Button {
            Player.shared.addToQueue(track)
        } label: { Label { Text("Add to queue") } icon: { WebIcon(name: .add, size: 16) } }

        Button {
            Task { await library.toggleLike(track) }
        } label: {
            Label {
                Text(library.isLiked(track) ? "Remove from Liked Songs" : "Like")
            } icon: {
                WebIcon(name: library.isLiked(track) ? .heart : .heart_outline, size: 16)
            }
        }

        Button {
            ActionCenter.shared.present(track)
        } label: { Label { Text("Add to playlist") } icon: { WebIcon(name: .add_circle_outline, size: 16) } }

        if downloads.isDownloaded(track.videoId) {
            Button {
                downloads.remove(track.videoId ?? "")
            } label: { Label { Text("Remove download") } icon: { WebIcon(name: .trash, size: 16) } }
        } else {
            Button {
                downloads.download(track)
                ToastCenter.shared.show("Downloading…")
            } label: { Label { Text("Download") } icon: { WebIcon(name: .download_outline, size: 16) } }
                .disabled(connectivity.isOffline)
        }

        Button {
            ActionCenter.shared.openArtist(track.artist)
        } label: { Label { Text("Go to artist") } icon: { WebIcon(name: .person, size: 16) } }
    }
}
