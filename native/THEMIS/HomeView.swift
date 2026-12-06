import SwiftUI

struct HomeView: View {
    @State private var session = Session.shared
    @State private var player = Player.shared
    @State private var nav = Navigation.shared
    @State private var shelves: [Shelf] = []
    /// Day 0: (shelfId:trackId) pairs already logged for this load.
    /// onAppear fires again on every re-render, so without this the
    /// same card would log an impression per scroll.
    @State private var loggedImpressions: Set<String> = []

    private func logImpression(shelf: Shelf, track: Track, position: Int) {
        let key = "\(shelf.id):\(track.id)"
        guard !loggedImpressions.contains(key) else { return }
        loggedImpressions.insert(key)
        API.shared.markImpression(track, shelf: shelf.id, position: position)
    }
    /// Shelf ids pushed as detail pages. Tapping a mix / essentials /
    /// radio / album card opens its page instead of playing at once.
    /// This lives on the shared Navigation now, so the floating top bar
    /// knows a detail is open and shows a back button, not the gear.

    // Web .hero at phone width: the "Personal radio" kicker pill, the
    // big title, the subtitle — and no ledger (the web hides .ledger
    // below 860px, so it never shows on a phone).
    private var heroSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(Theme.accent).frame(width: 5, height: 5)
                Text("PERSONAL RADIO")
                    .font(.system(size: 9.5, design: .monospaced))
                    .tracking(1.3)
                    .foregroundStyle(Theme.dim)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.white.opacity(0.02)))
            .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 1))
            Text("Home")
                .font(.system(size: 37, weight: .bold))
                .tracking(-2)
                .foregroundStyle(Theme.text)
            Text("Made from what you actually play.")
                .font(.system(size: 15))
                .foregroundStyle(Theme.dim)
        }
        .padding(.horizontal, 16)
    }

    // Web .card: flex 0 0 43%, max 184px.
    private var cardWidth: CGFloat { min((UIScreen.main.bounds.width - 32) * 0.43, 184) }

    /// Consecutive shelves sharing a `group` render as one card row under
    /// that header (Spotify's "For fans of X" / "Made For You" sections).
    private var sections: [[Shelf]] {
        var out: [[Shelf]] = []
        for shelf in shelves {
            if let g = shelf.group, !g.isEmpty,
               let last = out.last, last.first?.group == g {
                out[out.count - 1].append(shelf)
            } else {
                out.append([shelf])
            }
        }
        return out
    }

    private func isCardKind(_ shelf: Shelf) -> Bool {
        ["this_is", "radio", "daily_mix", "top_mix", "album"].contains(shelf.kind ?? "")
    }
    @State private var loading = true
    @State private var error: String?
    /// Endless Home: the offset (in seeds) for the next /personal/home/more
    /// page, whether the server has more seeds, and a guard so one page
    /// loads at a time. Reset by load().
    @State private var moreOffset = 0
    @State private var hasMore = true
    @State private var loadingMore = false
    /// When the shelves were last loaded, so returning to the tab
    /// refreshes them when they are stale (>60s) instead of showing
    /// yesterday's Home forever.
    @State private var lastLoadAt: Date?

    private var shelvesStale: Bool {
        guard let last = lastLoadAt else { return true }
        return Date().timeIntervalSince(last) > 60
    }

    var body: some View {
        NavigationStack(path: $nav.homePath) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    if loading {
                        skeleton
                    } else if let error {
                        ErrorNote(message: error) { Task { await load() } }
                    } else {
                        heroSection
                        ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                            if let first = section.first {
                                if first.kind == "artist_row" {
                                    artistRowSection(first)
                                } else if let group = first.group, !group.isEmpty {
                                    cardSection(header: group, subtitle: nil, shelves: section)
                                } else if isCardKind(first) {
                                    cardSection(header: first.title, subtitle: first.subtitle, shelves: section)
                                } else {
                                    trackSection(first)
                                }
                            }
                        }
                        // Endless Home: a spinner at the very bottom while
                        // the next page loads (the scroll trigger above
                        // fires loadMore()). Hidden once the server says
                        // there are no more seeds.
                        if hasMore {
                            HStack {
                                Spacer()
                                if loadingMore { ProgressView() }
                                Spacer()
                            }
                            .padding(.vertical, 16)
                        }
                    }
                }
                .padding(.vertical, 14)
            }
            .screenBackground()
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await load() }
            // Endless Home: when the user scrolls to the bottom, fetch
            // the next few "More from <artist>" shelves instead of
            // ending the page (see homeEndlessTrigger below).
            .homeEndlessTrigger { await loadMore() }
            .contentMargins(.top, 100, for: .scrollContent)
            .contentMargins(.bottom, 145, for: .scrollContent)
            // The floating glass bar is the header on every tab now; a system
            // navigation bar here just cost vertical space and repeated the
            // brand.
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: String.self) { id in
                if let shelf = shelves.first(where: { $0.id == id }) {
                    ShelfDetailView(shelf: shelf)
                }
            }
        }
        .task { if shelves.isEmpty || shelvesStale { await load() } }
    }

    private var skeleton: some View {
        VStack(alignment: .leading, spacing: 26) {
            ForEach(0..<3, id: \.self) { _ in
                SkeletonShelf()
            }
        }
    }

    private func load() async {
        // Show the last shelves at once (the web keeps its last home in
        // memory); the network refreshes them in the background.
        if shelves.isEmpty,
           let data = UserDefaults.standard.data(forKey: "themis.cachedShelves"),
           let cached = try? JSONDecoder().decode([Shelf].self, from: data),
           !cached.isEmpty {
            shelves = cached
            loading = false
        } else {
            loading = shelves.isEmpty
        }
        error = nil
        do {
            var loaded = try await API.shared.home(userId: session.userId)
            if loaded.isEmpty {
                // A brand-new account has no shelves yet: the ranked feed is
                // still a real answer, so show that rather than an empty page.
                let items = try await API.shared.feed(userId: session.userId, section: "home")
                if !items.isEmpty {
                    loaded = [Shelf(id: "feed", title: "For you", subtitle: nil, items: items)]
                }
            }
            shelves = loaded
            loggedImpressions.removeAll()
            lastLoadAt = Date()
            // A fresh load restarts the endless pages from the first seed.
            moreOffset = 0
            hasMore = true
            if let data = try? JSONEncoder().encode(loaded) {
                UserDefaults.standard.set(data, forKey: "themis.cachedShelves")
            }
        } catch APIError.unauthorized {
            session.signOut()
        } catch {
            if shelves.isEmpty { self.error = error.localizedDescription }
        }
        loading = false
    }

    /// Endless Home: fetch the next page of "More from <artist>" shelves
    /// from GET /personal/home/more and append them. Paginated (k=3 seeds
    /// a page), never one giant up-front load. Best-effort: a failed page
    /// is silently skipped so a slow page never breaks the Home the user
    /// is already looking at; the next near-bottom scroll retries it.
    private func loadMore() async {
        guard !loadingMore, hasMore, !loading else { return }
        loadingMore = true
        defer { loadingMore = false }
        do {
            let page = try await API.shared.homeMore(userId: session.userId, offset: moreOffset)
            // Dedup by id: a refresh racing a page must not double a shelf.
            let known = Set(shelves.map { $0.id })
            shelves.append(contentsOf: page.shelves.filter { !known.contains($0.id) })
            moreOffset += 3
            hasMore = page.hasMore
        } catch {
            // Best-effort: leave hasMore true so the next scroll retries.
        }
    }

    // MARK: - Shelf sections

    private func sectionHeader(_ title: String, subtitle: String?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: 20, weight: .bold))
                .tracking(-0.8)
                .foregroundStyle(Theme.text)
            Spacer()
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.dim)
            }
        }
        .padding(.horizontal, 16)
    }

    /// The plain track row: Jump Back In, More like X, New for you.
    private func trackSection(_ shelf: Shelf) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader(shelf.title, subtitle: shelf.subtitle)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 13) {
                    ForEach(Array(shelf.items.enumerated()), id: \.element.id) { offset, track in
                        TrackCard(track: track, width: cardWidth) {
                            if shelf.id == "jump_back_in" {
                                // Jump Back In is one song, not the whole
                                // shelf as a queue.
                                player.playSingle(track)
                            } else {
                                // An artist shelf hands its artist along:
                                // tapping a song starts that artist's
                                // endless radio (more of them, similar
                                // artists, same-feel tracks).
                                player.play(shelf.items, startAt: offset, artist: shelf.artist)
                            }
                        }
                        .onAppear { logImpression(shelf: shelf, track: track, position: offset) }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    /// A row of big cards: This Is / Radio / Daily Mix / Top Mix / Album.
    /// One card per shelf; tapping a card opens that shelf's page. The
    /// queue forms when the user presses Play there -- nothing plays
    /// just from tapping a card.
    private func cardSection(header: String, subtitle: String?, shelves: [Shelf]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader(header, subtitle: subtitle)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 13) {
                    ForEach(shelves) { shelf in
                        MixCard(shelf: shelf, width: cardWidth) {
                            if !shelf.items.isEmpty {
                                nav.homePath.append(shelf.id)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    /// Your favorite artists: a row of circular avatars. Tapping one
    /// opens that artist's page.
    private func artistRowSection(_ shelf: Shelf) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader(shelf.title, subtitle: shelf.subtitle)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 16) {
                    ForEach(Array((shelf.artists ?? []).enumerated()), id: \.offset) { _, artist in
                        ArtistCircle(artist: artist) {
                            nav.tab = .search
                            nav.searchPath.append(SearchRoute(artist: artist.name))
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }
}

/// Endless-Home scroll trigger. onScrollGeometryChange only exists on
/// iOS 18+, and the deployment target is iOS 17, so the modifier has to
/// live behind #available -- calling it unconditionally fails the build
/// ("only available in iOS 18.0 or newer"). On iOS 17 this is a no-op:
/// the Home just ends after the fixed shelves there (pull-to-refresh
/// still works). On iOS 18+ (including the user's iOS 26.5 phone) it
/// fires loadMore() when the user scrolls near the bottom -- only when
/// the content is actually scrollable (taller than the screen), so a
/// short Home never cascade-loads every page on sight.
private extension View {
    @ViewBuilder
    func homeEndlessTrigger(_ loadMore: @escaping () async -> Void) -> some View {
        if #available(iOS 18.0, *) {
            self.onScrollGeometryChange(for: Bool.self, of: { geo in
                geo.contentSize.height > geo.containerSize.height + 50
                    && geo.contentOffset.y + geo.containerSize.height > geo.contentSize.height - 300
            }, action: { _, nearBottom in
                if nearBottom { Task { await loadMore() } }
            })
        } else {
            self
        }
    }
}

/// A shelf opened from a card: its cover, title, Play, then the
/// tracks. Nothing plays until the user presses Play (or a track) here.
struct ShelfDetailView: View {
    let shelf: Shelf
    @State private var player = Player.shared

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    Artwork(url: shelf.items.first?.artURL(size: 640),
                            fallbacks: shelf.items.first?.artFallbacks ?? [])
                        .frame(width: 220, height: 220)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .shadow(color: .black.opacity(0.4), radius: 20, y: 10)
                    Text(shelf.title)
                        .font(.system(size: 28, weight: .bold))
                        .tracking(-0.8)
                        .foregroundStyle(Theme.text)
                    if let subtitle = shelf.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.dim)
                    }
                    Text("\(shelf.items.count) songs")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.dim)
                    Button {
                        guard !shelf.items.isEmpty else { return }
                        player.play(shelf.items, startAt: 0, artist: shelf.artist)
                    } label: {
                        HStack(spacing: 8) {
                            WebIcon(name: .play, size: 18)
                            Text("Play")
                                .font(.system(size: 16, weight: .semibold))
                        }
                        .foregroundStyle(Color.black)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(Color.white, in: Capsule())
                    }
                    .buttonStyle(PlainHit())
                    .disabled(shelf.items.isEmpty)
                    .padding(.top, 6)
                }
                .padding(.horizontal, 18)
                .padding(.top, 16)
                ForEach(Array(shelf.items.enumerated()), id: \.element.id) { offset, track in
                    TrackRow(track: track,
                             playing: player.current?.id == track.id,
                             showDuration: false) {
                        player.play(shelf.items, startAt: offset, artist: shelf.artist)
                    }
                }
                .padding(.top, 8)
            }
            .padding(.bottom, 160)
        }
        .screenBackground()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
    }
}

/// One big card for a mix / This Is / Radio / Album shelf.
private struct MixCard: View {
    let shelf: Shelf
    var width: CGFloat = 148
    var onPlay: () -> Void

    private var badge: String? {
        switch shelf.kind {
        case "this_is": return "ESSENTIALS"
        case "radio": return "RADIO"
        case "daily_mix": return "MIX"
        case "top_mix": return "MIX"
        case "album": return "ALBUM"
        default: return nil
        }
    }

    var body: some View {
        Button(action: onPlay) {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .topLeading) {
                    Artwork(url: shelf.items.first?.artURL(size: 640), fallbacks: shelf.items.first?.artFallbacks ?? [])
                        .frame(width: width, height: width)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    if let badge {
                        Text(badge)
                            .font(.system(size: 10, weight: .bold))
                            .tracking(0.8)
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.black.opacity(0.55)))
                            .padding(8)
                    }
                }
                Text(shelf.title)
                    .font(.system(size: 15, weight: .bold))
                    .tracking(-0.3)
                    .foregroundStyle(Theme.text)
                    .lineLimit(2)
                if let subtitle = shelf.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.dim)
                        .lineLimit(2)
                }
            }
            .frame(width: width, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainHit())
    }
}

/// One circular artist avatar for the "Your favorite artists" row.
private struct ArtistCircle: View {
    let artist: ShelfArtist
    var onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 8) {
                Artwork(
                    url: artist.videoId.flatMap { API.artURL(videoId: $0, size: 320) },
                    fallbacks: []
                )
                .frame(width: 96, height: 96)
                .clipShape(Circle())
                Text(artist.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
            }
            .frame(width: 104)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainHit())
    }
}

struct ErrorNote: View {
    let message: String
    var retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Could not load")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.text)
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(Theme.dim)
            Button("Try again", action: retry)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.accent)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .padding(.horizontal, 16)
    }
}
