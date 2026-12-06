import SwiftUI

struct MainTabs: View {
    @State private var player = Player.shared
    @State private var nav = Navigation.shared
    @State private var showNowPlaying = false
    @Namespace private var playerNamespace
    @State private var showDownloads = false
    @State private var actions = ActionCenter.shared
    @State private var library = LibraryState.shared
    @StateObject private var share = ShareCenter.shared
    @State private var tasteCode: SocialCode?
    @State private var collabCode: SocialCode?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $nav.tab) {
                HomeView()
                    .tabItem { Label { Text("Home") } icon: { WebIcon(name: .home_outline, size: 20) } }
                    .tag(Navigation.Tab.home)
                    .toolbar(.hidden, for: .tabBar)
                DiscoverView()
                    .tabItem { Label { Text("Discover") } icon: { WebIcon(name: .compass_outline, size: 20) } }
                    .tag(Navigation.Tab.discover)
                    .toolbar(.hidden, for: .tabBar)
                SearchView()
                    .tabItem { Label { Text("Search") } icon: { WebIcon(name: .search_outline, size: 20) } }
                    .tag(Navigation.Tab.search)
                    .toolbar(.hidden, for: .tabBar)
                LibraryView()
                    .tabItem { Label { Text("Library") } icon: { WebIcon(name: .library_outline, size: 20) } }
                    .tag(Navigation.Tab.library)
                    .toolbar(.hidden, for: .tabBar)
                ProfileView()
                    .tabItem { Label { Text("You") } icon: { WebIcon(name: .person_outline, size: 20) } }
                    .tag(Navigation.Tab.you)
                    .toolbar(.hidden, for: .tabBar)
            }
            .toolbar(.hidden, for: .tabBar)
            .viewEnter(on: nav.tab)

            // The web's floating glass bar: it covers the page rather than
            // pushing it down, and every tab shares the same search text.
            // A pushed page has its own navigation bar; the scrim used to
            // sit on top of it and dim the back button to almost nothing.
            TopScrim()
                .opacity(nav.isPushed ? 0 : 1)

            VStack(spacing: 0) {
                GlassTopBar()
                    .padding(.top, 8)
                    // A pushed page (playlist, artist) has its own
                    // navigation bar with a back button; the floating bar's
                    // gear used to sit right on top of it.
                    .opacity(nav.isPushed ? 0 : 1)
                    .allowsHitTesting(!nav.isPushed)
                Spacer(minLength: 0)
            }

            // The web's bottom is a floating glass capsule tab bar with the
            // mini player sitting directly on top of it (8px gap).
            VStack(spacing: 8) {
                if player.hasTrack && !showNowPlaying {
                    MiniPlayer(namespace: playerNamespace) { showNowPlaying = true }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                CustomTabBar()
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 15)
            // The margins, the gap and the padding around the bar are
            // transparent, so a tap there used to fall through to the list
            // underneath and switch to whatever track was below it. A clear
            // background over the whole padded area swallows those taps,
            // and the empty tap gesture makes the claim explicit: this stack
            // owns every tap inside its frame, buttons included, so nothing
            // reaches the list below it. (A Button's action still fires —
            // the gesture here does nothing, it only stops the fall-through.)
            // The claim lives on a clear *background*, behind the buttons.
            // As a gesture on the stack itself it competed with every
            // tab and mini-player button inside it, which is why they
            // sometimes needed a second press.
            .background {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {}
            }

            // Offline: stop hiding it and offer the downloads instead
            // of letting every screen retry a dead connection.
            if Connectivity.shared.isOffline {
                Button { showDownloads = true } label: {
                    HStack(spacing: 8) {
                        WebIcon(name: .download_outline, size: 16)
                            .foregroundStyle(Theme.text)
                        Text("You're offline — your downloads are ready")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(Theme.text)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Theme.surfaceHi, in: Capsule())
                    .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                }
                .buttonStyle(PlainHit())
                .padding(.bottom, 150)
            }

            // The confirmation toast: "Added to X", "Downloaded", ...
            // It sits above the tab bar so it is seen after the sheet closes.
            // zIndex 10 puts it above the full player (zIndex 5) and the
            // action sheet: a download started from the player must still
            // show its "Downloading…" popup.
            if let message = ToastCenter.shared.message {
                HStack(spacing: 8) {
                    if let icon = ToastCenter.shared.icon {
                        WebIcon(name: icon, size: 15)
                            .foregroundStyle(Theme.text)
                    }
                    Text(message)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.text)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                // iOS glass pill, not a solid dark Android toast: blur
                // material, a hairline border, a soft shadow.
                .liquidGlass(Capsule())
                .modifier(PrismWarpGlass(shape: Capsule(), wash: false))
                .overlay { if !Theme.glass { Capsule().stroke(.white.opacity(0.15), lineWidth: 0.5) } }
                .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
                .padding(.bottom, 150)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(10)
            }

            // The action sheet is an overlay, not a system sheet, so a tap
            // on the dimmed area outside it closes it.
            if let track = actions.track {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .onTapGesture { actions.track = nil }
                VStack {
                    Spacer()
                    TrackActionSheet(track: track)
                        .background(Theme.bg, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        // The sheet's ScrollView takes all the height it is
                        // offered; 72% of the screen was still too big.
                        .frame(maxHeight: UIScreen.main.bounds.height * 0.58)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 8)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // The in-app share preview page (Spotify-style), above the
            // action sheet. It lives here and in the player, so sharing
            // works from either place.
            if let preview = share.preview {
                SharePreviewView(preview: preview)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // The lyrics picker, above the share preview.
            if let picker = share.lyricsPicker {
                LyricsPickerView(data: picker)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // The full player is an overlay in this hierarchy, not a
            // fullScreenCover, so the artwork can morph from the mini
            // player into the big cover (matchedGeometryEffect, Apple
            // Music style). The morph carries the movement; the rest
            // fades in around it.
            if showNowPlaying {
                NowPlayingView(namespace: playerNamespace, onClose: { showNowPlaying = false })
                    .transition(.opacity)
                    .zIndex(5)
            }
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .sheet(item: Binding(get: { actions.artist.map(ArtistRef.init) },
                             set: { actions.artist = $0?.name })) { ref in
            NavigationStack {
                ArtistView(name: ref.name)
            }
            .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showDownloads) {
            DownloadsView()
                .preferredColorScheme(.dark)
        }
        .animation(.easeOut(duration: 0.22), value: player.hasTrack)
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: showNowPlaying)
        .onOpenURL { url in
            guard url.scheme == "themis" else { return }
            let code = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "c" }?.value ?? ""
            switch url.host {
            case "toggle-play":
                // Widget play button: toggle (or resume the last track
                // when nothing is loaded) and show the player.
                player.toggleOrResumeLast()
                showNowPlaying = true
            case "nowplaying":
                showNowPlaying = true
            case "taste":
                if !code.isEmpty { tasteCode = SocialCode(value: code) }
            case "collab":
                if !code.isEmpty { collabCode = SocialCode(value: code) }
            default:
                break
            }
        }
        .sheet(item: $tasteCode) { ref in
            TasteMatchView(initialCode: ref.value)
                .preferredColorScheme(.dark)
        }
        .sheet(item: $collabCode) { ref in
            CollabJoinView(initialCode: ref.value) { playlist in
                nav.libraryVersion += 1
                nav.tab = .library
                nav.query = ""
                _ = playlist
            }
            .preferredColorScheme(.dark)
        }
        .task { await library.refresh() }
        .onChange(of: scenePhase) { _, phase in
            // Back from Instagram, a call or the lock screen: if the session
            // was taken away, this is the moment it is free again.
            if phase == .active {
                player.resumeIfInterrupted()
                // Widget tap woke the app: act on its command at once
                // instead of waiting up to 0.5s for the poll timer.
                player.checkWidgetCommands()
            }
        }
        .onChange(of: nav.showSettings) { _, showing in
            if !showing { nav.libraryVersion += 1 }
        }
        .sheet(isPresented: $nav.showSettings) {
            SettingsView(onLibraryChanged: { nav.libraryVersion += 1 })
                .preferredColorScheme(.dark)
        }

    }
}

/// The web bar (#bar) at phone width: below 899px the seek row, the
/// Lyrics/Queue pills, mute + volume, Like, Shuffle and Repeat are all
/// hidden, so the phone bar is just art + title/artist + Prev/Play/Next,
/// with the hairline progress underneath. (The old mini player copied the
/// desktop bar, which is why the pills wrapped and the bar was crowded.)
struct MiniPlayer: View {
    @State private var player = Player.shared
    var namespace: Namespace.ID
    var onOpen: () -> Void

    /// Progress shown in the mini bar: the player's position. The bar
    /// is display-only -- tapping it must never seek (the user kept
    /// moving the duration by accident). The full player's scrubber
    /// still seeks; this bar does nothing on tap.
    private var miniProgress: Double {
        let total = max(player.duration, 1)
        return min(1, max(0, player.position / total))
    }

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                Artwork(url: player.current?.artURL(size: 240))
                    .frame(width: 40, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .matchedGeometryEffect(id: "playerArt", in: namespace)
                VStack(alignment: .leading, spacing: 1) {
                    Text(player.current?.title ?? "")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        // (1.17dk) Legibility over a light card scrolling
                        // behind the bar: a soft text shadow, never an
                        // opaque fill. The bar itself is clear glass now.
                        .shadow(color: .black.opacity(0.4), radius: 2, x: 0, y: 1)
                    Text(player.current?.artist ?? "")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.white.opacity(0.65))
                        .lineLimit(1)
                        .shadow(color: .black.opacity(0.4), radius: 2, x: 0, y: 1)
                }
            }
            Spacer(minLength: 0)
            // Prev / play / next. The swipe (left/right on the bar) still
            // changes the track too, but the buttons are back: the user
            // asked for them.
            Button { Haptics.light(); player.previous() } label: {
                WebIcon(name: .play_back, size: 20)
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlainHit())
            .accessibilityLabel("Previous")
            Button { Haptics.light(); player.toggle() } label: {
                WebIcon(name: (player.isPlaying || player.isLoading) ? .pause24 : .play24, size: 22)
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(PlainHit())
            .accessibilityLabel("Play or pause")
            Button { Haptics.light(); player.next() } label: {
                WebIcon(name: .play_forward, size: 20)
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlainHit())
            .accessibilityLabel("Next")
        }
        .padding(.horizontal, 12)
        .frame(height: 56)
        // (dt/150) Dimmed bar glass: the ds clear glass left the mini
        // player's text washed out over content. barGlass is a dark
        // translucent fill under clear glass — readable, still glass.
        .barGlass(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .modifier(PrismWarpGlass(shape: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous), wash: false))
        // Any tap on the bar opens the full player, not just the artwork.
        // The prev/play/next buttons above still win their own taps.
        // A horizontal swipe on the bar changes the song: left for next,
        // right for previous. The 30pt minimum keeps a plain tap opening
        // the player instead of changing the track.
        .contentShape(Rectangle())
        .onTapGesture { onOpen() }
        .gesture(
            DragGesture(minimumDistance: 30, coordinateSpace: .local)
                .onEnded { value in
                    if value.translation.width < -40 {
                        Haptics.light(); player.next()
                    } else if value.translation.width > 40 {
                        Haptics.light(); player.previous()
                    }
                }
        )
        .overlay(alignment: .bottom) {
            GeometryReader { geo in
                Rectangle()
                    .fill(Color.white.opacity(0.46))
                    .frame(width: geo.size.width * miniProgress, height: 2)
            }
            .frame(height: 2)
            .padding(.horizontal, 12)
            .padding(.bottom, 1)
        }
        // No seek strip here any more: the 2pt bar above is display
        // only. The old 18pt clear strip over the bottom edge sought
        // on tap/drag, so tapping the mini player moved the duration.
        // Tapping the bar now just opens the full player (onTapGesture
        // above); seeking lives in the full player's scrubber.
        .shadow(color: .black.opacity(0.45), radius: 18, y: 6)
    }
}

/// The web's floating glass capsule tab bar: left/right 12px, bottom 15px
/// above the safe area, 26px radius, glass. No pill behind the active tab —
/// the active tab is the accent colour with its filled icon, the rest are
/// outline icons (iOS 26's system tab bar draws a pill; the web has none).
struct CustomTabBar: View {
    @State private var nav = Navigation.shared
    @Namespace private var lens

    /// Water-drop state: the tab the lens just left, which way it is
    /// travelling, and the trail's live stretch/opacity. A new tap
    /// restarts the drop, so rapid taps just re-fire it instead of
    /// queuing trails.
    @State private var trailTab: Navigation.Tab?
    @State private var trailTowardRight = true
    @State private var trailScale: CGFloat = 1
    @State private var trailOpacity = 0.0
    @State private var headStretch: CGFloat = 1

    var body: some View {
        row
            .padding(4)
            // (dt/150) Same dimmed bar glass as the mini player.
            .barGlass(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .modifier(PrismWarpGlass(shape: RoundedRectangle(cornerRadius: 26, style: .continuous), wash: false))
            .shadow(color: .black.opacity(0.5), radius: 18, y: 6)
    }

    private var row: some View {
        HStack(spacing: 2) {
            tab(.home, "Home", filled: .home, outline: .home_outline)
            tab(.discover, "Discover", filled: .compass, outline: .compass_outline)
            tab(.search, "Search", filled: .search_outline, outline: .search_outline)
            tab(.library, "Library", filled: .library, outline: .library_outline)
            tab(.you, "You", filled: .person, outline: .person_outline)
        }
    }

    /// The selection lens: a translucent capsule that slides between
    /// tabs (matchedGeometryEffect), like a water drop -- it stretches
    /// briefly mid-flight and leaves a fading stream behind on the tab
    /// it left (trailShape). It used to be a nested glassEffect, but a
    /// glass lens over the black page rendered as a solid dark oval and
    /// the container composited it above the tab icon, hiding Search
    /// entirely. A plain translucent pill cannot do that: it is a
    /// background, so the icon is always on top of it.
    private var lensShape: some View {
        Capsule()
            .fill(Color.white.opacity(0.14))
            .matchedGeometryEffect(id: "tabLens", in: lens)
            .modifier(PrismWarpGlass(shape: Capsule()))
            // The head stretches briefly mid-flight, like a drop
            // elongating as it slides; headStretch eases back to 1.
            .scaleEffect(x: headStretch, y: 1)
    }

    /// The stream the drop leaves behind: a capsule on the departed
    /// tab that stretches toward the new tab (anchored on the far
    /// side, so it grows in the direction of travel) and fades to
    /// nothing. It never takes touches.
    private var trailShape: some View {
        Capsule()
            .fill(Color.white.opacity(0.10))
            .scaleEffect(x: trailScale, anchor: trailTowardRight ? .leading : .trailing)
            .opacity(trailOpacity)
            .allowsHitTesting(false)
    }

    /// Tab order, left to right, for the trail direction.
    private func index(of tab: Navigation.Tab) -> Int {
        switch tab {
        case .home: return 0
        case .discover: return 1
        case .search: return 2
        case .library: return 3
        case .you: return 4
        }
    }

    private func tab(_ tab: Navigation.Tab, _ label: String, filled: WebIconName, outline: WebIconName) -> some View {
        let active = nav.tab == tab
        return Button {
            Haptics.light()
            if active, tab == .search {
                // Already on Search: pop back to the Search page itself.
                nav.searchPath = NavigationPath()
            }
            if !active {
                // Water drop: leave a fading stream behind on the tab
                // being left, and stretch the head briefly mid-flight.
                // The slide itself is still the matchedGeometryEffect
                // spring below -- this only adds the stretch + trail.
                let from = nav.tab
                trailTab = from
                trailTowardRight = index(of: tab) > index(of: from)
                trailScale = 1
                trailOpacity = 0.45
                headStretch = 1.18
                withAnimation(.spring(response: 0.5, dampingFraction: 0.72)) { nav.tab = tab }
                withAnimation(.easeOut(duration: 0.35)) {
                    trailScale = 1.6
                    trailOpacity = 0
                }
                withAnimation(.easeOut(duration: 0.3).delay(0.12)) { headStretch = 1 }
                Task {
                    try? await Task.sleep(for: .seconds(0.4))
                    trailTab = nil
                    trailScale = 1
                }
            }
        } label: {
            VStack(spacing: 3) {
                WebIcon(name: active ? filled : outline, size: tab == .search ? 27 : 24)
                Text(label)
                    .font(.system(size: 10.5, weight: .medium))
            }
            .foregroundStyle(active ? Theme.accent : Color.white.opacity(0.6))
            .scaleEffect(active ? 1.1 : 1)   // the lens magnifies what is under it
            .frame(maxWidth: .infinity, minHeight: 48)
            .background {
                if active { lensShape }
                if trailTab == tab { trailShape }
            }
        }
        .buttonStyle(PlainHit())
    }
}
