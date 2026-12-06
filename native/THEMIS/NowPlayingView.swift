import SwiftUI

struct NowPlayingView: View {
    /// The morph namespace, and the close action. Both are nil when the
    /// player is opened from a pushed page (artist / playlist), where
    /// there is no mini player to morph from: then it falls back to the
    /// plain fullScreenCover behaviour and the environment dismiss.
    let namespace: Namespace.ID?
    let onClose: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var player = Player.shared

    init(namespace: Namespace.ID? = nil, onClose: (() -> Void)? = nil) {
        self.namespace = namespace
        self.onClose = onClose
    }

    /// Close the player: the overlay's action when one was given,
    /// otherwise the system dismiss for the pushed-page cover.
    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }
    @State private var wash: Color?
    @State private var scrubbing: Double?
    @State private var showQueue = false
    @State private var showLyrics = false
    @State private var showSpeed = false
    @State private var library = LibraryState.shared
    @State private var downloads = DownloadStore.shared
    @State private var actions = ActionCenter.shared
    @State private var art = AnimatedArt.shared
    @State private var youTubeAuth = YouTubeAuth.shared
    @State private var showYouTubeSettings = false
    /// The track's real animated cover (nil when Apple has none).
    /// Hoisted here so the full-screen background and the small
    /// square share one fetch -- the square no longer fetches itself.
    @State private var motionCover: MotionCover?

    /// (1.17dn) Motion plays inside the SHORT square in-app (the
    /// video is the square's content, not the full-screen
    /// background). Full-screen animated is lockscreen only. On Low
    /// Data the art stays small and static. Tracks without a real
    /// cover never get generated motion.
    private var bigAnimated: Bool {
        motionCover != nil && art.enabled
            && !player.motionGate.blocked
            && !UIAccessibility.isReduceMotionEnabled
    }


    /// Why motion is off when a real cover exists (1.17dj): the
    /// videocam badge proves the cover was fetched, so a static
    /// square means one of these gates is closed. Named here so the
    /// player itself says which switch to flip, instead of leaving
    /// the user to dig into Settings -> Animated artwork.
    private var motionBlocker: String? {
        guard motionCover != nil else { return nil }
        if !art.enabled { return "Moving covers is off — tap the camera badge on the art to turn it back on." }
        if let reason = player.motionGate.reason {
            return reason + " — motion stays off while it is on." + (player.motionGate.dataSaver ? " Turn it off to see the animation." : "")
        }
        if UIAccessibility.isReduceMotionEnabled { return "Reduce Motion is on (Settings → Accessibility → Motion) — motion stays off while it is on." }
        return nil
    }
    @StateObject private var share = ShareCenter.shared

    @ObservedObject private var visualizer = AudioVisualizer.shared

    private var track: Track? { player.current }


    var body: some View {
        ZStack {
            // (1.17do) Restored 1.17dh: the background is the wash
            // only. No full-screen Fluid still behind the stage (dm),
            // no blurred-cover backdrop (di) -- both were added after
            // dh without a user complaint behind them. The Fluid
            // branch was also the Follow-colours leak: it showed the
            // cover-tinted still full-screen even with the setting off.
            ArtworkWash(color: player.followArtworkColors ? wash : nil)
            VStack(spacing: 0) {
                topBar
                stage

                // (1.17dj) Only when a real cover was fetched but a
                // gate keeps it still: say which switch, in the
                // player, so the user is not left guessing.
                if let blocker = motionBlocker {
                    Text(blocker)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.dim)
                        .multilineTextAlignment(.center)
                        // (1.17dk) fixedSize(horizontal: false): this
                        // Text's ideal width is its full single line
                        // (~490pt), and an uncapped Text reports that
                        // ideal width to the VStack, widening the whole
                        // column past the screen. Take the proposed
                        // width and wrap instead; the caption stays.
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 24)
                        .padding(.top, 8)
                }

                HStack(alignment: .center, spacing: 14) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(track?.title ?? "Nothing playing")
                            .font(.system(size: 22, weight: .bold))
                            .tracking(-0.5)
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        Button {
                            if let name = track?.artist, !name.isEmpty {
                                // Open the artist the way Search does: on the
                                // Search tab's stack, with a back button and
                                // the mini player still visible. The sheet
                                // route had neither. Dismiss the player
                                // first, then push once it is gone.
                                let trimmed = name.split(separator: ",").first.map(String.init) ?? name
                                let clean = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
                                close()
                                Task { @MainActor in
                                    try? await Task.sleep(nanoseconds: 350_000_000)
                                    Navigation.shared.tab = .search
                                    Navigation.shared.searchPath.append(SearchRoute(artist: clean))
                                }
                            }
                        } label: {
                            HStack(spacing: 7) {
                                Text(track?.artist ?? "")
                                    .font(.system(size: 15))
                                    .foregroundStyle(Color.white.opacity(0.6))
                                    .lineLimit(1)
                                WebIcon(name: .chevron_forward, size: 11)
                                    .foregroundStyle(Theme.dim)
                            }
                        }
                        .buttonStyle(PlainHit())
                        .disabled(track?.artist.isEmpty ?? true)
                        // (dt/150) Why this song: the server's reason for
                        // the pick ("because you liked X"). Only when the
                        // server actually sent one.
                        if let reason = track?.reason, !reason.isEmpty {
                            Text(reason)
                                .font(.system(size: 12))
                                .foregroundStyle(Color.white.opacity(0.5))
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 2) {
                        // Speed sits just above the like button, where the
                        // user asked for it, with a full 44pt tap target.
                        // This used to be a SwiftUI Menu, but taps on its
                        // rows never landed (the menu opened, nothing was
                        // set) and the label never refreshed -- the rate
                        // is a computed UserDefaults read, so @Observable
                        // never saw it change. Now an explicit Button
                        // opening a sheet of plain Buttons (each 44pt+,
                        // each calling setPlaybackRate and dismissing),
                        // and setPlaybackRate bumps playbackRateVersion,
                        // which the label reads via .id so it refreshes
                        // to the chosen speed at once.
                        Button {
                            Haptics.light()
                            showSpeed = true
                        } label: {
                            Text("\(String(format: "%g", player.playbackRate))x")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 44, height: 44)
                                .controlGlass(Capsule())
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PlainHit())
                        .id(player.playbackRateVersion)
                        .accessibilityLabel("Playback speed")
                    }
                    // Like: back in the title row, below the speed menu.
                    if let track {
                        Button {
                            Haptics.medium()
                            Task { await library.toggleLike(track) }
                        } label: {
                            WebIcon(name: library.isLiked(track) ? .heart : .heart_outline, size: 22)
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.6), radius: 3, y: 1)
                                .frame(width: 44, height: 44)
                                // Full player only: spin + splash as the
                                // heart fills. Mini player and rows keep
                                // heartPop.
                                .heartSpinSplash(library.isLiked(track))
                        }
                        .buttonStyle(PressScale())
                        .accessibilityLabel("Like")
                    }
                }
                // (1.17dk) minWidth: 0 pins this row to the proposed
                // width. Plain maxWidth: .infinity passes the child's
                // width through as its lower bound, so the row's
                // lineLimit(1) title/artist Texts -- whose ideal width
                // is their full unwrapped length -- reported that width
                // to the VStack, which adopted it and centred on the
                // screen, clipping every row on both sides. Pinned,
                // the Texts truncate inside 366pt instead.
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .padding(.top, 16)

                scrubber
                    .padding(.top, 14)

                controls
                    .padding(.top, 6)

                extraRow
            }
            // (1.17dk) Structural guarantee for the whole column: a
            // FINITE maxWidth clamps the frame's reported size, so no
            // child -- content-wide or glass-inflated -- can push the
            // VStack past the screen again. 366pt of content + the
            // 24pt margins below = exactly the screen width.
            .frame(maxWidth: UIScreen.main.bounds.width - 48)
            .padding(.horizontal, 24)
            .padding(.bottom, 14)
        }
        .screenBackground()
        .statusBarHidden(false)
        .overlay(alignment: .bottom) {
            if showQueue {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .onTapGesture { withAnimation { showQueue = false } }
                QueuePanel(onClose: { withAnimation { showQueue = false } })
            }
        }
        .overlay {
            // The ··· sheet. It used to live only in MainTabs, which sits
            // behind this full-screen player, so tapping ··· here did
            // nothing visible until the player was minimised.
            if let track = actions.track {
                ZStack(alignment: .bottom) {
                    Color.black.opacity(0.45)
                        .ignoresSafeArea()
                        .onTapGesture { actions.track = nil }
                    TrackActionSheet(track: track)
                        .background(Theme.bg, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .frame(maxHeight: UIScreen.main.bounds.height * 0.58)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 8)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .overlay {
            // The in-app share preview page, above the player.
            if let preview = share.preview {
                SharePreviewView(preview: preview)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // The lyrics picker, above the share preview.
            if let picker = share.lyricsPicker {
                LyricsPickerView(data: picker)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }

        .onAppear {
            if player.presentLyrics { showLyrics = true; player.presentLyrics = false }
            if player.presentQueue { showQueue = true; player.presentQueue = false }
        }
        .task { await library.refresh() }
        .task(id: track?.id) {
            // Fetch the cover even when animation is off: the toggle
            // only appears when a cover exists, so gating the fetch
            // on the setting meant turning it off once removed the
            // way back. Only the video itself is gated on the
            // setting, in bigAnimated above. MotionCache retries a
            // failed fetch itself (cold server, 3G).
            motionCover = nil
            guard let track else { return }
            let found = await MotionCache.shared.cover(for: track)
            guard !Task.isCancelled else { return }
            motionCover = found
        }
        .sheet(isPresented: $showSpeed) { speedSheet }
    }

    /// Playback speed as explicit full-width Buttons in a sheet, not a
    /// Menu: every row is a real 44pt+ tap target that sets the rate and
    /// dismisses, with a checkmark on the current speed. The Menu's rows
    /// never landed their taps.
    private var speedSheet: some View {
        NavigationStack {
            List {
                ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                    Button {
                        player.setPlaybackRate(rate)
                        showSpeed = false
                    } label: {
                        HStack {
                            Text(rate == 1.0 ? "1x (Normal)" : "\(String(format: "%g", rate))x")
                                .font(.system(size: 16))
                                .foregroundStyle(Theme.text)
                            Spacer()
                            if player.playbackRate == rate {
                                WebIcon(name: .checkmark, size: 14)
                                    .foregroundStyle(Theme.text)
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainHit())
                }
            }
            .navigationTitle("Playback speed")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { showSpeed = false }
                }
            }
        }
        .presentationDetents([.medium])
        .preferredColorScheme(.dark)
    }

    // Web .np-top at phone width (max-width:520px): the "Now playing"
    // label is hidden, so the row is just the four buttons. Each button is
    // a 40px glass circle (.np-icon): white .07 over blur(14px), hairline.
    private var topBar: some View {
        HStack(spacing: 0) {
            Button { close() } label: {
                WebIcon(name: .chevron_down, size: 22)
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .npCircle()
            }
            .buttonStyle(PlainHit())

            Spacer()
            // FlowMix is driving now: say so at the top, so after a
            // while of listening the player shows it is automixing.
            if player.isAutomixing {
                // Plain text now: no capsule background, no border.
                // Slightly left of centre, larger/bolder/white so it
                // reads clearly against the artwork wash.
                Text("Automixing")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .offset(x: -10)
            }
            Spacer()

            HStack(spacing: 10) {
                Button { withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { showQueue.toggle() } } label: {
                    WebIcon(name: .list, size: 26)
                        .foregroundStyle(showQueue ? Theme.accent : .white)
                        .frame(width: 40, height: 40)
                        .npCircle()
                }
                .buttonStyle(PlainHit())
                .accessibilityLabel("Up next")

                Button {
                    if let track { ActionCenter.shared.present(track) }
                } label: {
                    WebIcon(name: .ellipsis_horizontal, size: 26)
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .npCircle()
                }
                .buttonStyle(PressScale(scale: 0.88))
                .accessibilityLabel("More options")
            }
        }
    }

    // Web .np-art: width min(78vw, 312px).
    // (1.17do) Restored 1.17dh. The dj full-width art (366pt on
    // iPhone 11) is the +54pt that made the square taller than the
    // older builds.
    private var artSize: CGFloat { min(UIScreen.main.bounds.width * 0.78, 312) }

    /// Swipe the stage: left next, right previous, down close.
    private var stageDrag: some Gesture {
        DragGesture(minimumDistance: 30)
            .onEnded { g in
                if g.translation.width < -60 { player.next() }
                else if g.translation.width > 60 { player.previous() }
                else if g.translation.height > 60 { close() }
            }
    }

    // Web .np-stage: flex:1, the cover centred in the space between the top
    // bar and the titles — not pushed up against the top bar.
    private var stage: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            if showLyrics {
                // Web keeps lyrics inside the player sheet (np-lyrics),
                // not in a separate popup: the cover swaps for the words.
                LyricsPanel(track: track)
                    .frame(height: artSize)
                    .transition(.opacity)
            } else {
                // (1.17dn) Animated tracks show the SHORT square too,
                // with the motion inside it (motionActive). The
                // square carries its own videocam badge.
                NowPlayingArtwork(track: track, size: artSize, color: $wash, cover: motionCover, motionActive: bigAnimated)
                    .playerArtMorph(namespace: namespace)
                    .transition(.scale(scale: 0.96).combined(with: .opacity))
                    .animation(.spring(response: 0.45, dampingFraction: 0.8), value: track?.id)
                    .gesture(stageDrag)
            }
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity)
    }

    /// The current track's download progress (0-1) while it is
    /// downloading, nil otherwise. Shown in the scrubber times row.
    private var downloadProgress: Double? {
        guard let vid = track?.videoId,
              let item = downloads.items[vid],
              case .downloading(let p) = item.state else { return nil }
        return p
    }

    private var scrubber: some View {
        let total = max(player.duration, 1)
        let value = scrubbing ?? player.position
        return VStack(spacing: 3) {
            GeometryReader { geo in
                let width = geo.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.16)).frame(height: 6)
                    Capsule().fill(Color.white)
                        .frame(width: max(0, min(1, value / total)) * width, height: 6)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 12, height: 12)
                        .opacity(scrubbing == nil ? 0 : 1)
                        .scaleEffect(scrubbing == nil ? 0.5 : 1.15)
                        .offset(x: max(0, min(1, value / total)) * width - 6)
                }
                // 44pt hit target (was 22pt): the visible bar is 6pt,
                // so taps kept missing the strip and the timer felt
                // untappable. Tap (down+up) and drag both seek.
                .frame(height: 44)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { gesture in
                            let ratio = min(1, max(0, gesture.location.x / width))
                            scrubbing = ratio * total
                        }
                        .onEnded { _ in
                            if let target = scrubbing { player.seek(target) }
                            scrubbing = nil
                        }
                )
            }
            .frame(height: 44)

            HStack {
                Text(TrackRow.clock(value))
                Spacer()
                // The download status lives here, between the two times.
                // The like is back in the title row, where it belongs.
                if let progress = downloadProgress {
                    Text("Downloading… \(Int(progress * 100))%")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.75))
                }
                Spacer()
                Text(TrackRow.clock(total))
            }
            .font(.system(size: 13, design: .monospaced))
            .foregroundStyle(Color.white.opacity(0.58))
            // A stop after the mid-song retries ran out used to leave
            // a dead player with no explanation (lastError was never
            // shown anywhere). Surface it under the times so the
            // listener knows the song is held, not finished — tapping
            // play reloads it from the held position.
            if let error = player.lastError {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.75))
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            // (1.17ds) The track could not play at all: offer the
            // YouTube sign-in. Only when signed out, and only while
            // the suggestion stands (it clears the moment a track plays).
            if player.youTubeSignInSuggested && !youTubeAuth.isSignedIn {
                Button { showYouTubeSettings = true } label: {
                    Text("Music not playing? Sign in with YouTube for a better experience")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.9))
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .sheet(isPresented: $showYouTubeSettings) {
                    SettingsView()
                }
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 0) {
            Button { player.toggleShuffle() } label: {
                ZStack(alignment: .bottom) {
                    WebIcon(name: .shuffle24, size: 26)
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.7), radius: 4, y: 1)
                    if player.isShuffled { Circle().fill(.white).frame(width: 4, height: 4).offset(y: 8) }
                }
                .frame(width: 46, height: 46)
            }
            .buttonStyle(PressScale(scale: 0.9))
            .accessibilityLabel("Shuffle")
            Spacer()
            Button { player.previous() } label: {
                WebIcon(name: .play_back, size: 30)
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.7), radius: 4, y: 1)
                    .frame(width: 52, height: 52)
            }
            .buttonStyle(PressScale(scale: 0.9))
            .accessibilityLabel("Previous")
            Spacer()
            Button { player.toggle() } label: {
                ZStack {
                    Circle().fill(Color.white).frame(width: 66, height: 66)
                        .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
                    WebIcon(name: (player.isPlaying || player.isLoading) ? .pause24 : .play24, size: 34)
                        .foregroundStyle(Color.black)
                }
                .scaleEffect(player.isPlaying ? 1.0 : 0.96)
                .animation(.spring(response: 0.35, dampingFraction: 0.7), value: player.isPlaying)
            }
            .buttonStyle(PressScale(scale: 0.9))
            // The label follows the state, so the UI test can prove
            // playback started: tapping flips it Play -> Pause.
            .accessibilityLabel((player.isPlaying || player.isLoading) ? "Pause" : "Play")
            Spacer()
            Button { player.next() } label: {
                WebIcon(name: .play_forward, size: 30)
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.7), radius: 4, y: 1)
                    .frame(width: 52, height: 52)
            }
            .buttonStyle(PressScale(scale: 0.9))
            .accessibilityLabel("Next")
            Spacer()
            Button { player.toggleRepeat() } label: {
                ZStack(alignment: .bottom) {
                    WebIcon(name: .repeat24, size: 26)
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.7), radius: 4, y: 1)
                    if player.repeatMode == .one {
                        Text("1").font(.system(size: 7.5, weight: .bold)).foregroundStyle(.white).offset(y: 8)
                    } else if player.repeatMode == .all {
                        Circle().fill(.white).frame(width: 4, height: 4).offset(y: 8)
                    }
                }
                .frame(width: 46, height: 46)
            }
            .buttonStyle(PressScale(scale: 0.9))
            .accessibilityLabel("Repeat")
        }
        .tint(.white)
        // (1.17dl) Dock removed at the user's request: the transport
        // is bare icons again, exactly as in 1.17dh -- no capsule, no
        // glass, no background, no shadow, no width cap.
        .padding(.top, 10)
    }

    private var extraRow: some View {
        HStack {
            Button { withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { showLyrics.toggle() } } label: {
                WebIcon(name: .lyrics24, size: 26)
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .npCircle()
            }
            .buttonStyle(PlainHit())
            .accessibilityLabel("Lyrics")
            Spacer()
            Button {
                if let track { ActionCenter.shared.present(track) }
            } label: {
                WebIcon(name: .share24, size: 26)
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .npCircle()
            }
            .buttonStyle(PlainHit())
            .accessibilityLabel("Share track")
        }
        .padding(.top, 8)
    }

    // Queue overlay, like the web's np-queue: "Up next" + count + Close,
    // the whole remaining queue, tap to play, drag to reorder (long-press
    // handle, like the web's "Press and hold to reorder"), swipe to remove.
    // (The old inline next-4 list had none of that.)
    private var upNext: some View { EmptyView() }
}

/// Drag reorder for the queue without edit mode, so the red minus
/// circles never appear. The row being dragged is held in state by onDrag.
struct QueuePanel: View {
    @State private var player = Player.shared
    var onClose: () -> Void

    var body: some View {
        let rest = Array(player.queue.dropFirst(player.index + 1))
        return VStack(alignment: .leading, spacing: 0) {
            // The song playing right now, at the top of the queue like
            // Apple Music's Up Next (the mod's layout). Tapping it does
            // nothing — it is already playing; the bars show that.
            if let now = player.current {
                HStack(spacing: 10) {
                    Artwork(url: now.artURL(size: 240))
                        .frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(now.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(now.artist)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.dim)
                            .lineLimit(1)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity)
                    EqBars(color: Theme.accent)
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 10)
                .trackMenu(now)
                Divider()
                    .background(Theme.dim.opacity(0.3))
                    .padding(.horizontal, 20)
            }
            HStack(spacing: 6) {
                Text("UP NEXT")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .tracking(1.7)
                    .foregroundStyle(Theme.text)
                Text("\(rest.count)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .tracking(0)
                    .foregroundStyle(Theme.dim)
                Spacer()
                Button("CLOSE") { onClose() }
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .tracking(1.2)
                    .foregroundStyle(Theme.dim)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)
            List {
                ForEach(Array(rest.enumerated()), id: \.element.id) { restIndex, track in
                    HStack(spacing: 10) {
                            Artwork(url: track.artURL(size: 240))
                                .frame(width: 36, height: 36)
                                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(track.title)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text(track.artist)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Theme.dim)
                                    .lineLimit(1)
                            }
                            .frame(minWidth: 0, maxWidth: .infinity)
                            Spacer()
                            WebIcon(name: .reorder_three_outline, size: 18)
                                .foregroundStyle(Theme.dim)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .contentShape(Rectangle())
                    .onTapGesture { player.skip(to: track) }
                    .listRowBackground(Color.clear)
                    // (du/151) Tighten the Up Next rows — the sheet read
                    // as spaced out with 2pt top/bottom insets on every
                    // row. 0 keeps the rows driven by their content.
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                    .trackMenu(track)
                    // Swipe left to remove, the way Spotify does it — no red
                    // minus circles sitting on every row.
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            player.removeFromQueue(at: IndexSet([restIndex + player.index + 1]))
                        } label: {
                            Label {
                                Text("Remove")
                            } icon: {
                                WebIcon(name: .trash, size: 16)
                            }
                        }
                    }
                }
                // Native List reorder: long-press a row and drag it. The
                // List owns the drag preview, the insertion point and the
                // index math, so there is no duplicate ghost row and no
                // wrong song removed. (The custom drop delegate fired its
                // move with stale indices when the List re-rendered
                // mid-drag, which is how a drag deleted the wrong song.)
                // source / destination are indices into `rest` (Up Next);
                // the queue holds the current track first, so shift by
                // player.index + 1. moveQueue removes then inserts, which
                // matches onMove's destination (the index in the list
                // after the source rows are removed).
                .onMove { source, destination in
                    let from = IndexSet(source.map { $0 + player.index + 1 })
                    let to = destination + player.index + 1
                    player.moveQueue(from: from, to: to)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .frame(height: 220)
        }
        // (1.17dn) Finite width cap, the same guarantee that fixed
        // the main player in 1.17dk: a long queue title (lineLimit(1)
        // in the rows) reports its full unwrapped ideal width and
        // inflated this sheet ~190pt past the screen, clipping the
        // title. The cap clamps the sheet to the screen; rows
        // truncate inside it.
        .frame(maxWidth: UIScreen.main.bounds.width - 24)
        .background(Color(red: 0x0C / 255, green: 0x0A / 255, blue: 0x08 / 255), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Theme.glassLine, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.5), radius: 24, y: -6)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// Web .np-icon: 40px control circle. The disc comes from the shared
/// controlGlass (Theme.swift) -- one treatment for every glass icon,
/// readable on light and dark art in both Glass states. No clipShape:
/// the fill and the glass effect are already constrained to the Circle,
/// and clipping a glassEffect view flattens its edge refraction.
private extension View {
    func npCircle() -> some View {
        // (1.17do) The old branch split (liquidGlass when ON,
        // translucent black when OFF) is what left the ON discs
        // near-white and unreadable on light art.
        self
            .controlGlass(Circle())
            .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
    }
}

/// Lyrics inside the player, like the web's np-lyrics: timed lines from
/// /lyrics (startMs/endMs), the line playing now highlighted and kept in
/// view, instead of a separate popup sheet.
struct LyricsPanel: View {
    let track: Track?
    @State private var player = Player.shared
    @State private var lines: [(start: Double, text: String, words: [(text: String, start: Double, end: Double)]?, translation: String?, meaning: String?)] = []
    @State private var plain: String? = nil
    @State private var loading = true
    /// The language a translation is loading into right now, if any.
    /// Set the moment the language changes (before the fetch even
    /// starts) so the panel acknowledges the tap instantly; the old
    /// lyrics stay visible underneath until the new ones land. Without
    /// this the silent reload showed nothing for the ~3s a cold Groq
    /// translation takes, which read as "the tap does nothing".
    @State private var translatingLanguage: String? = nil
    /// Monotonic load id: a load that finishes after a newer one
    /// started is stale and must not overwrite the newer result (a
    /// cached language answers in ~6ms, a cold one in ~3s, so two fast
    /// taps would otherwise end on the slower, wrong language).
    @State private var loadToken = 0
    /// Translation (English) and line meanings are Groq-generated,
    /// fetched on demand and cached per song on the server. The
    /// switches live in the Now Playing three-dot (...) menu now, not
    /// on the panel -- this just reads the shared state.
    @State private var lyricsSettings = LyricsSettings.shared
    @State private var expandedMeaning: Int? = nil
    /// The "Tap a line to see what it means" hint shows until the
    /// user expands a meaning once, then never again.
    private static let meaningHintKey = "themis.meaningHintSeen"
    @State private var meaningHintSeen = UserDefaults.standard.bool(forKey: LyricsPanel.meaningHintKey)
    /// Meanings were requested but none came back (fetch failed or
    /// Groq returned none): show a retry instead of a dead tap.
    @State private var meaningsFailed = false
    /// A silent meanings reload is in flight (toggle-on / retry).
    @State private var meaningsLoading = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let translatingLanguage {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Translating to \(translatingLanguage)\u{2026}")
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.dim)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if meaningsLoading {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Loading meanings\u{2026}")
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.dim)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if loading {
                        ProgressView().padding(.top, 120)
                    } else if lines.isEmpty {
                        Text(plain ?? "No lyrics for this one")
                            .font(.system(size: 16))
                            .foregroundStyle(Theme.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                            let active = player.position >= line.start
                                && (i + 1 >= lines.count || player.position < lines[i + 1].start)
                            // Karaoke: when the server has REAL word timing
                            // (enhanced LRC), highlight word by word from it.
                            // When it does not -- most tracks -- highlight
                            // the WHOLE LINE, which is accurate. The old
                            // proportional word split guessed timing by word
                            // length and drifted from the voice, so it is
                            // gone: no fake word timing.
                            // Apple Music style: the line being sung is
                            // large, bold and white; the rest are smaller
                            // and dim. The flip is a spring (scale +
                            // opacity + a slight rise), not a snap.
                            // Translating: the translated line IS the
                            // main line (large, bold when active) and
                            // the original drops to a small plain line
                            // under it -- the user reads the translation
                            // first and still sees what was sung.
                            // Karaoke word highlighting only runs on the
                            // main line when NOT translating: the
                            // translation has no word timing.
                            let translating = lyricsSettings.translateOn
                                && (line.translation ?? "").isEmpty == false
                            VStack(alignment: .leading, spacing: 4) {
                                if translating, let tr = line.translation {
                                    Text(tr)
                                        .font(.system(size: active ? 24 : 18, weight: active ? .bold : .regular))
                                        .foregroundStyle(active ? Theme.text : Theme.dim.opacity(0.75))
                                    Text(line.text)
                                        .font(.system(size: 15))
                                        .foregroundStyle(Theme.dim.opacity(0.85))
                                } else if let words = line.words, !words.isEmpty {
                                    Text(karaokeRealText(words: words, active: active))
                                        .font(.system(size: active ? 24 : 18, weight: active ? .bold : .regular))
                                } else {
                                    Text(line.text)
                                        .font(.system(size: active ? 24 : 18, weight: active ? .bold : .regular))
                                        .foregroundStyle(active ? Theme.text : Theme.dim.opacity(0.75))
                                }
                                if lyricsSettings.meaningsOn, let meaning = line.meaning, expandedMeaning == i {
                                    Text("Meaning")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(Theme.dim.opacity(0.7))
                                        .textCase(.uppercase)
                                    Text(meaning)
                                        .font(.system(size: 14))
                                        .foregroundStyle(Theme.dim)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .overlay(alignment: .topTrailing) {
                                // A line with a meaning says so: a small
                                // info mark until it is expanded.
                                if lyricsSettings.meaningsOn, line.meaning != nil, expandedMeaning != i {
                                    Image(systemName: "info.circle")
                                        .font(.system(size: 13))
                                        .foregroundStyle(Theme.dim.opacity(0.7))
                                }
                            }
                            .scaleEffect(active ? 1.0 : 0.97, anchor: .leading)
                            .opacity(active ? 1.0 : 0.55)
                            .offset(y: active ? 0 : 2)
                            .animation(.spring(response: 0.5, dampingFraction: 0.85), value: active)
                            .id(i)
                            .onChange(of: active) { _, now in
                                if now {
                                    withAnimation(.spring(response: 0.6, dampingFraction: 0.85)) {
                                        proxy.scrollTo(i, anchor: .center)
                                    }
                                }
                            }
                            .onTapGesture {
                                if line.meaning != nil {
                                    if expandedMeaning == i {
                                        expandedMeaning = nil
                                    } else {
                                        expandedMeaning = i
                                        // First expansion: the hint has
                                        // done its job, never show it again.
                                        if !meaningHintSeen {
                                            meaningHintSeen = true
                                            UserDefaults.standard.set(true, forKey: Self.meaningHintKey)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if lyricsSettings.meaningsOn,
                       lines.contains(where: { $0.meaning != nil }),
                       !meaningHintSeen {
                        Text("Tap a line to see what it means")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.dim)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                    }
                    if lyricsSettings.meaningsOn, meaningsFailed, !lines.isEmpty {
                        Button {
                            Task { await load(silent: true) }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.circle")
                                Text("Meanings didn't load — tap to retry")
                            }
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.dim)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                    }
                    if lines.contains(where: { $0.translation != nil || $0.meaning != nil }) {
                        Text("Translations & meanings are AI-generated and may be wrong.")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.dim.opacity(0.7))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 12)
            }
        }
        }
        .task(id: track?.id) { await load() }
        .onChange(of: lyricsSettings.translateOn) { _, _ in
            if lyricsSettings.translateOn { translatingLanguage = lyricsSettings.translateLanguage }
            Task { await load(silent: true) }
        }
        .onChange(of: lyricsSettings.translateLanguage) { _, _ in
            if lyricsSettings.translateOn { translatingLanguage = lyricsSettings.translateLanguage }
            Task { await load(silent: true) }
        }
        .onChange(of: lyricsSettings.meaningsOn) { _, _ in Task { await load(silent: true) } }
    }

    /// Build one AttributedString for a lyric line from REAL word
    /// timing (enhanced LRC from the server). The word being sung now
    /// is bold white; sung words are dimmed; upcoming words mid-grey.
    /// A single Text wraps naturally so the lyrics read straight,
    /// line by line.
    private func karaokeRealText(words: [(text: String, start: Double, end: Double)], active: Bool) -> AttributedString {
        var result = AttributedString()
        for (i, w) in words.enumerated() {
            var part = AttributedString(w.text + (i + 1 == words.count ? "" : " "))
            let isCurrent = player.position >= w.start && player.position < w.end
            let isSung = player.position >= w.end
            if isCurrent {
                part.foregroundColor = Theme.text
                part.font = .system(size: active ? 24 : 18, weight: .bold)
            } else if isSung {
                part.foregroundColor = Theme.dim.opacity(0.6)
                part.font = .system(size: active ? 24 : 18, weight: active ? .bold : .regular)
            } else {
                part.foregroundColor = Theme.dim
                part.font = .system(size: active ? 24 : 18, weight: active ? .bold : .regular)
            }
            result.append(part)
        }
        return result
    }

    private func load(silent: Bool = false) async {
        loadToken += 1
        let token = loadToken
        if !silent { loading = true }
        if silent, lyricsSettings.meaningsOn { meaningsLoading = true; meaningsFailed = false }
        defer {
            if !silent { loading = false }
            if token == loadToken { translatingLanguage = nil; meaningsLoading = false }
        }
        // Clear the previous song's words first: without this a failed or
        // empty fetch for the new track left the old lyrics on screen,
        // which is exactly the stuck-lyrics bug (only visible when the
        // lyrics page stays open across a track change).
        if !silent {
            lines = []
            plain = nil
            expandedMeaning = nil
            meaningsFailed = false
        }
        guard let track, let vid = track.videoId else { plain = "No lyrics for this one"; return }
        // The web sends title + artist + duration with every lyrics request:
        // video_id alone makes the server answer empty for every song.
        // The plain text lives under "plain", not "lyrics" or "text".
        // (1.17dn) Meanings fetch, with one automatic retry. A cold
        // Groq explain is slow and can 429 / time out; the old code
        // swallowed the failure and left meaning-less lines with no
        // feedback, so tapping a line did nothing and read as broken.
        // Two attempts, then the panel says so and offers a retry.
        var payload: LyricsPayload? = nil
        for attempt in 0..<2 {
            if attempt > 0 { try? await Task.sleep(nanoseconds: 1_500_000_000) }
            guard token == loadToken else { return }
            do {
                payload = try await API.shared.lyrics(
                    videoId: vid, title: track.title, artist: track.artist,
                    durationMs: track.durationMs ?? 0,
                    translate: lyricsSettings.translateOn ? lyricsSettings.translateLanguage : nil,
                    meanings: lyricsSettings.meaningsOn)
                break
            } catch {
                continue
            }
        }
        // A newer load started while this one was in flight: its
        // result wins, this one is stale -- see loadToken above.
        guard token == loadToken else { return }
        if let payload {
            // Publish whether this track has lyrics, so the three-dot
            // menu knows without fetching again. Only on a successful
            // fetch -- a failed fetch must not record "no lyrics".
            LyricsAvailability.shared.record(
                videoId: vid,
                hasLyrics: payload.available && (!payload.lines.isEmpty || !(payload.plain ?? "").isEmpty))
            if payload.available, !payload.lines.isEmpty {
                lines = payload.lines
                    .filter { !$0.text.isEmpty }
                    .map { (start: $0.startMs / 1000, text: $0.text,
                            words: $0.words?.map { (text: $0.text, start: $0.startMs / 1000, end: $0.endMs / 1000) },
                            translation: $0.translation, meaning: $0.meaning) }
                    .sorted { $0.start < $1.start }
            } else if let text = payload.plain, !text.isEmpty {
                plain = text
            }
            // Meanings were requested and there are timed lines, but
            // none of them has one: the enrichment failed. Say so
            // (retry row below) instead of leaving lines with no info
            // mark and a dead tap.
            meaningsFailed = lyricsSettings.meaningsOn && !lines.isEmpty
                && !lines.contains(where: { $0.meaning != nil })
        } else if lyricsSettings.meaningsOn {
            // Both attempts failed: keep the old lines (if any) but
            // say the meanings did not load, with a tap to retry.
            meaningsFailed = true
        }
        if lines.isEmpty, (plain ?? "").isEmpty { plain = "No lyrics for this one" }
    }
}

/// The mod's audio visualizer: a row of bars driven by the live bass /
/// mid / treble levels, glowing in the accent colour. Shown only while
/// the setting is on and a track is playing.
private struct VisualizerView: View {
    let color: Color
    @ObservedObject private var visualizer = AudioVisualizer.shared

    var body: some View {
        GeometryReader { geo in
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(0..<28, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(color.opacity(0.55))
                        .frame(width: max(2, (geo.size.width - 27 * 3) / 28),
                               height: barHeight(i, maxHeight: geo.size.height * 0.5))
                        .shadow(color: color.opacity(0.35), radius: 6, x: 0, y: 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, 8)
            .opacity(0.9)
        }
    }

    private func barHeight(_ i: Int, maxHeight: CGFloat) -> CGFloat {
        // Each bar follows one band (bass / mid / treble in turn) with
        // a fixed per-bar weight, so the row reads as a spectrum.
        let band = visualizer.bands[i % 3]
        let weight = Float(0.45 + 0.55 * abs(sin(Double(i) * 1.7)))
        let h = CGFloat(max(0.06, band * weight + visualizer.level * 0.12)) * maxHeight
        return max(4, h)
    }
}

/// Full-screen artwork: the cover edge to edge on black. Tap anywhere
/// or the X to close. This is what tapping the cover in Now Playing
/// opens; the lyrics button in the bottom row still toggles lyrics.

/// Applies the mini-player -> full-player artwork morph when a namespace
/// was given; a no-op for the pushed-page player, which has no mini
/// player to morph from.
private extension View {
    @ViewBuilder
    func playerArtMorph(namespace: Namespace.ID?) -> some View {
        if let namespace {
            self.matchedGeometryEffect(id: "playerArt", in: namespace)
        } else {
            self
        }
    }
}
