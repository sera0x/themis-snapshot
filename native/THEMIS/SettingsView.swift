import SwiftUI
import UIKit

/// Account and app settings. The name here is the one the app shows; the
/// sign-in identity (email or username) is fixed by however you signed up.
struct SettingsView: View {
    @State private var session = Session.shared
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var downloads = DownloadStore.shared
    @State private var player = Player.shared
    @State private var animatedArt = AnimatedArt.shared
    @State private var youTubeAuth = YouTubeAuth.shared
    @State private var showYouTubeLogin = false
    @State private var saving = false
    @State private var notice: String?
    @State private var showImport = false
    @State private var showEqualiser = false
    @State private var showSpotifyHistory = false
    @State private var showAddAccount = false
    @State private var lastfmText = "Checking…"
    @State private var showJoin = false
    @State private var showArtist = false
    @FocusState private var nameFocused: Bool

    var onLibraryChanged: () -> Void = {}

    private var me: Me? { session.me }

    private var providerLabel: String {
        switch (me?.provider ?? "").lowercased() {
        case "google": return "Google"
        case "email": return "Email code"
        case "password": return "Password"
        case "legacy": return "Shared password"
        default: return "Signed in"
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    identity
                    nameSection
                    details
                    appearanceSection
                    motionSection
                    youTubeSignInSection
                    playbackSection
                    musicSection
                    offlineSection
                    appSection
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
            }
            .screenBackground()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.text)
                }
            }
            .navigationDestination(isPresented: $showImport) {
                ImportPlaylistsView { onLibraryChanged() }
            }
        }
        .sheet(isPresented: $showJoin) {
            CollabJoinView { _ in onLibraryChanged() }
        }
        .sheet(isPresented: $showArtist) {
            ArtistMixView { _ in onLibraryChanged() }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            if name.isEmpty { name = me?.displayName ?? "" }
        }
    }

    // MARK: - Pieces

    private var identity: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(Theme.surfaceHi)
                if let picture = me?.picture, let url = URL(string: picture), !picture.isEmpty {
                    AsyncImage(url: url) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        initial
                    }
                    .clipShape(Circle())
                } else {
                    initial
                }
            }
            .frame(width: 62, height: 62)

            VStack(alignment: .leading, spacing: 3) {
                Text(me?.displayName ?? "")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text(me?.email.isEmpty == false ? (me?.email ?? "") : (me?.username ?? ""))
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.dim)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    private var initial: some View {
        Text(String((me?.displayName ?? "?").prefix(1)).uppercased())
            .font(.system(size: 24, weight: .semibold))
            .foregroundStyle(Theme.text)
    }

    private var nameSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Display name")
            HStack(spacing: 10) {
                TextField("", text: $name)
                    .textContentType(.nickname)
                    .autocorrectionDisabled()
                    .font(.system(size: 16))
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 14)
                    .frame(height: 46)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                            .stroke(Theme.hairline, lineWidth: 1)
                    )
                    .focused($nameFocused)
                    .submitLabel(.done)
                    .onSubmit(save)
                Button(action: save) {
                    ZStack {
                        RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                            .fill(Theme.accent)
                        if saving {
                            EqBars(color: Theme.bg, height: 10)
                        } else {
                            Text("Save")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Theme.bg)
                        }
                    }
                    .frame(width: 78, height: 46)
                }
                .buttonStyle(PlainHit())
                .disabled(!canSave)
                .opacity(canSave ? 1 : 0.45)
            }
            if let notice {
                Text(notice)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.dim)
            }
        }
    }

    private var canSave: Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !saving && !trimmed.isEmpty && trimmed != (me?.displayName ?? "")
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Account")
            VStack(spacing: 0) {
                infoRow("Email", me?.email.isEmpty == false ? (me?.email ?? "") : "Not added")
                divider
                infoRow("Signed in with", providerLabel)
                divider
                infoRow("Username", me?.username ?? "")
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        }
    }

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Appearance")
            VStack(spacing: 0) {
                ForEach(Array(Appearance.Mode.allCases.enumerated()), id: \.element.id) { offset, mode in
                    Button {
                        Appearance.shared.mode = mode
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(mode.title)
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(Theme.text)
                                Text(mode.detail)
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.dim)
                            }
                            Spacer(minLength: 8)
                            if Appearance.shared.mode == mode {
                                WebIcon(name: .checkmark, size: 14)
                                    .foregroundStyle(Theme.text)
                            }
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 58)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainHit())
                    if offset == 0 { divider }
                }
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            Text("Glass is the default on iPhone. Classic matches the web player.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.dim)
        }
    }

    // (dt/150) Playback Route section removed at the user's request:
    // "after we are done, remove that. No need showing users that."
    // The PlaybackRoute logic (phone-first default ON) and the diag
    // counters keep working; only the Settings UI is gone.

    /// Per-user YouTube login (1.17ds): the phone resolves for itself,
    /// and a signed-in account is far less likely to hit YouTube's
    /// bot-checks than an anonymous request. Optional, never forced;
    /// the server proxy stays the fallback either way.
    private var youTubeSignInSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("YouTube")
            if youTubeAuth.isSignedIn {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Signed in to YouTube")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Theme.text)
                        Text("Signed in " + (youTubeAuth.signedInDateText ?? ""))
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.dim)
                    }
                    Spacer(minLength: 8)
                    Button("Sign out") { youTubeAuth.signOut() }
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.text)
                }
                .padding(.horizontal, 14)
                .frame(height: 58)
            } else {
                Button { showYouTubeLogin = true } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Sign in with YouTube")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(Theme.text)
                            Text("Fewer bot-checks, music plays more reliably")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.dim)
                        }
                        Spacer(minLength: 8)
                        WebIcon(name: .chevron_forward, size: 14)
                            .foregroundStyle(Theme.dim)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 58)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlainHit())
                .sheet(isPresented: $showYouTubeLogin) {
                    YouTubeLoginView()
                }
            }
        }
    }

    /// Apple's animated covers, the same artwork the web player paints over
    /// the still. Also removable from the player itself with one tap.
    private var motionSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Animated artwork")
            Button {
                animatedArt.enabled.toggle()
            } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Moving covers")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Theme.text)
                        Text("In the player and on the lock screen")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.dim)
                    }
                    Spacer(minLength: 8)
                    if animatedArt.enabled {
                        WebIcon(name: .checkmark, size: 14)
                            .foregroundStyle(Theme.text)
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 58)
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainHit())
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            // (du/151) Diagnostic: play the tiny known-good video bundled
            // in the app instead of the server's motion cover. If this
            // animates on the lock screen, the server pipeline was the
            // problem; if it doesn't, the setup is. Tap the lock-screen
            // artwork to open the full-screen presentation.
            Button {
                animatedArt.diagnostic.toggle()
            } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Test with bundled video")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Theme.text)
                        Text("Use a tiny known-good clip instead of the server cover")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.dim)
                    }
                    Spacer(minLength: 8)
                    if animatedArt.diagnostic {
                        WebIcon(name: .checkmark, size: 14)
                            .foregroundStyle(Theme.text)
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 58)
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainHit())
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            // Animated-art diagnostics (1.17de): what the system actually
            // did with the animated artwork objects -- set / preview
            // asked / video asked, per shape. A set count with a zero
            // video count means the system took the object but never
            // asked for the video; a zero set count means no animated
            // artwork was ever offered for the tracks played.
            Text(AnimatedArtDiag.summary)
                .font(.system(size: 12))
                .foregroundStyle(Theme.dim)
                .padding(.horizontal, 14)
        }
    }

    /// Same timer the web player offers, with the same two modes: a countdown
    /// that fades the music out, or stop when this song ends.
    private var playbackSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Playback")
            VStack(spacing: 0) {
                crossfadeRow
                divider
                toggleRow(icon: .checkmark, title: "Normalise volume",
                          subtitle: "Match loudness across tracks",
                          isOn: Binding(get: { player.normaliseOn }, set: { player.normaliseOn = $0 }))
                divider
                toggleRow(icon: .download_outline, title: "Low data mode",
                          subtitle: "Smaller artwork, no background downloads",
                          isOn: Binding(get: { player.lowDataOn }, set: { player.lowDataOn = $0 }))
                divider
                toggleRow(icon: .musical_notes, title: "Animated art",
                          subtitle: "Album covers that move, in the player and on the lock screen",
                          isOn: Binding(get: { animatedArt.enabled }, set: { animatedArt.enabled = $0 }))
                divider
                toggleRow(icon: .image_outline, title: "Follow artwork colours",
                          subtitle: "The accent colour comes from the song's cover",
                          isOn: Binding(get: { player.followArtworkColors }, set: { player.followArtworkColors = $0 }))
                divider
                toggleRow(icon: .musical_notes, title: "FlowMix",
                          subtitle: "When a queue runs out, the next songs keep the same feel as what's playing",
                          isOn: Binding(get: { player.flowMixOn }, set: { player.flowMixOn = $0 }))
                divider
                // Audio effects: crossfeed only. Sing (vocal removal)
                // and reverb were removed in 1.17du — the vocal pull-out
                // was too weak on chopped/screwed vocals and the reverb
                // bled into every track. They run through an
                // MTAudioProcessingTap on each track, so a toggle applies
                // to the next song, not the one playing.
                toggleRow(icon: .swap_horizontal, title: "Crossfeed",
                          subtitle: "Blend the channels a little so headphones sound less hard-panned",
                          isOn: Binding(get: { AudioEffects.shared.settings.crossfeed }, set: { AudioEffects.shared.settings.crossfeed = $0 }))
                divider
                VStack(alignment: .leading, spacing: 6) {
                    Text("Audio quality")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.text)
                    Text("Auto is high quality on Wi-Fi, data saver on mobile data")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.dim)
                    Picker("Audio quality", selection: Binding(get: { player.audioQuality }, set: { player.audioQuality = $0 })) {
                        Text("Auto").tag(0)
                        Text("High").tag(1)
                        Text("Data saver").tag(2)
                    }
                    .pickerStyle(.segmented)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                divider
                toggleRow(icon: .mute24, title: "Mute",
                          subtitle: "Silence playback without losing your volume",
                          isOn: Binding(get: { player.muted }, set: { value in
                              player.muted = value
                              player.setVolume(value ? 0 : 0.8)
                          }))
                divider
                webMusicRow(icon: .reorder_three_outline, title: "Equaliser",
                            subtitle: "Presets and five bands") { showEqualiser = true }
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            sectionTitle("Sleep timer")
            VStack(spacing: 0) {
                sleepRow("Off", selected: player.sleepUntil == nil && !player.sleepAtTrackEnd) {
                    player.cancelSleep()
                }
                divider
                ForEach([15, 30, 45, 60], id: \.self) { minutes in
                    sleepRow("\(minutes) minutes", selected: isSleeping(minutes)) {
                        player.sleep(minutes: minutes)
                    }
                    divider
                }
                sleepRow("End of this track", selected: player.sleepAtTrackEnd) {
                    player.sleepAtEndOfTrack()
                }
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            if let remaining = player.sleepRemaining {
                Text("Pausing in \(TrackRow.clock(remaining))")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.dim)
            }
        }
        .sheet(isPresented: $showEqualiser) { EqualiserView() }
    }

    private var crossfadeRow: some View {
        HStack(spacing: 12) {
            WebIcon(name: .repeat_outline, size: 15)
                .foregroundStyle(Theme.text)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text("Crossfade")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Theme.text)
                Text("Blend into the next track")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.dim)
            }
            Spacer()
            Picker("", selection: Binding(get: { player.crossfadeSeconds }, set: { player.crossfadeSeconds = $0 })) {
                Text("Off").tag(0.0)
                Text("2 s").tag(2.0)
                Text("4 s").tag(4.0)
                Text("6 s").tag(6.0)
            }
            .pickerStyle(.segmented)
            .frame(width: 170)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 58)
    }

    private func toggleRow(icon: WebIconName, title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            WebIcon(name: icon, size: 15)
                .foregroundStyle(Theme.text)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Theme.text)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.dim)
                    .lineLimit(2)
            }
            Spacer()
            // (1.17dn) .tint(.white) made the ON track white, and the
            // iOS knob is white too, so the whole pill was one solid
            // white block with no visible knob. A mid-grey track
            // reads as on (knob right, track filled) without the
            // glare, and stays distinct from the dark off track.
            Toggle("", isOn: isOn).labelsHidden().tint(Theme.dim)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 58)
    }

    private func webMusicRow(icon: WebIconName, title: String, subtitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                WebIcon(name: icon, size: 15)
                    .foregroundStyle(Theme.text)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.text)
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.dim)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                WebIcon(name: .chevron_forward, size: 12)
                    .foregroundStyle(Theme.dim)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 58)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainHit())
    }

    private func refreshLastfm() async {
        if let status = try? await API.shared.lastfmStatus() {
            if status.connected {
                lastfmText = "Connected — scrobbling your plays"
            } else if status.configured {
                lastfmText = "Configured — finish connecting on the server"
            } else {
                lastfmText = "Not connected — add your Last.fm keys on the server"
            }
        } else {
            lastfmText = "Not connected"
        }
    }

    private func isSleeping(_ minutes: Int) -> Bool {
        guard let until = player.sleepUntil else { return false }
        return abs(until.timeIntervalSinceNow - Double(minutes * 60)) < 45
    }

    private func sleepRow(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Theme.text)
                Spacer()
                if selected {
                    WebIcon(name: .checkmark, size: 13)
                        .foregroundStyle(Theme.text)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var musicSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Music")
            VStack(spacing: 0) {
                musicRow(icon: .download_outline,
                         title: "Transfer music in",
                         subtitle: "Deezer search, public links, Soundiiz and TuneMyMusic") {
                    showImport = true
                }
                divider
                musicRow(icon: .person_add,
                         title: "Join a collaborative playlist",
                         subtitle: "Enter a friend's invite code") {
                    showJoin = true
                }
                divider
                musicRow(icon: .sparkles_outline,
                         title: "Playlist from an artist",
                         subtitle: "Pick an artist and THEMIS fills a playlist") {
                    showArtist = true
                }
                divider
                webMusicRow(icon: .document_text_outline, title: "Import Spotify history",
                            subtitle: "Your Extended streaming history JSON") {
                    showSpotifyHistory = true
                }
                divider
                webMusicRow(icon: .sparkles_outline, title: "Last.fm",
                            subtitle: lastfmText) {
                    Task { await refreshLastfm() }
                }
                divider
                webMusicRow(icon: .close_circle_outline, title: "Reset recommendations",
                            subtitle: "Forget what the recommender learned, keep your plays") {
                    Task {
                        try? await API.shared.resetRecommendations()
                        notice = "Recommendations reset. Your plays are kept."
                    }
                }
                divider
                webMusicRow(icon: .person_outline, title: "Add another account",
                            subtitle: "Sign in as a different user") {
                    showAddAccount = true
                }
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        }
        .sheet(isPresented: $showSpotifyHistory) { SpotifyHistoryImportView() }
        .sheet(isPresented: $showAddAccount) { NavigationStack { LoginView() } }
        .task { await refreshLastfm() }
    }

    private func musicRow(icon: WebIconName, title: String, subtitle: String,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                WebIcon(name: icon, size: 15)
                    .foregroundStyle(Theme.text)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.text)
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.dim)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                WebIcon(name: .chevron_forward, size: 12)
                    .foregroundStyle(Theme.dim)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 58)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainHit())
    }

    /// What is actually on the phone. Downloads live outside the server's
    /// cache, so this is the only place that knows the true offline library.
    private var offlineSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Offline")
            VStack(spacing: 0) {
                infoRow("Downloaded", "\(downloads.downloaded.count) songs")
                divider
                infoRow("On this iPhone", downloads.sizeText(downloads.totalBytes))
                if !downloads.downloaded.isEmpty {
                    divider
                    Button {
                        downloads.removeAll()
                    } label: {
                        HStack {
                            Text("Remove all downloads")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(Theme.text)
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .frame(height: 50)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainHit())
                }
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            Text("Download a song from its ⋯ menu, or tap the download button on a playlist header.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.dim)
        }
    }

    private var appSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("App")
            VStack(spacing: 0) {
                infoRow("Version", Self.version)
                divider
                infoRow("Playback", "AAC 128 kbps · normalised")
                divider
                Button {
                    session.signOut()
                    dismiss()
                } label: {
                    HStack {
                        Text("Sign out")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Theme.text)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 50)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlainHit())
            }
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        }
        .padding(.bottom, 10)
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.system(size: 14))
                .foregroundStyle(Theme.dim)
            Spacer(minLength: 12)
            Text(value)
                .font(.system(size: 14))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
    }

    private var divider: some View {
        Rectangle()
            .fill(Theme.hairline)
            .frame(height: 1)
            .padding(.leading, 14)
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(1.2)
            .foregroundStyle(Theme.dim)
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSave else { return }
        nameFocused = false
        saving = true
        notice = nil
        Task {
            defer { saving = false }
            do {
                let stored = try await API.shared.updateDisplayName(trimmed)
                await session.refreshMe()
                name = stored
                notice = "Saved."
            } catch {
                notice = error.localizedDescription
            }
        }
    }

    static var version: String {
        let bundle = Bundle.main
        let short = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.4"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return build.isEmpty ? short : "\(short) (\(build))"
    }
}
