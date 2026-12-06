import SwiftUI

struct SearchView: View {
    @State private var player = Player.shared
    @State private var nav = Navigation.shared
    @State private var results: [Track] = []
    @State private var suggestions: [Suggestion] = []
    @State private var suggestTask: Task<Void, Never>?
    @State private var similar: [Track] = []
    @State private var versions: [Track] = []
    @State private var artistTracks: [Track] = []
    @State private var artistMatch = false
    @State private var recentTracks: [Track] = []
    @State private var seed: Track?
    @State private var searching = false
    @State private var error: String?
    @State private var task: Task<Void, Never>?
    /// (du/151) Monotonically increasing search sequence. A fetch applies
    /// its results only when its sequence is still the latest — a stale
    /// response that lands after a newer query must not overwrite it.
    @State private var searchSeq = 0
    @State private var genres: [GenreBrowseItem] = []
    @State private var recent: [String] = UserDefaults.standard.stringArray(forKey: "themis.recentSearches") ?? []

    private var artistName: String? {
        guard let name = seed?.artist, !name.isEmpty else { return nil }
        return name.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    var body: some View {
        NavigationStack(path: $nav.searchPath) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    // (dt/150) Suggestions collapse once results arrive
                    // for the current query — the page is results, not
                    // suggestions + results.
                    if !nav.query.isEmpty, !suggestionRows.isEmpty, results.isEmpty {
                        suggestionList
                    }
                    if searching && results.isEmpty {
                        SkeletonTracks(count: 8)
                            .padding(.top, 4)
                    } else if let error {
                        ErrorNote(message: error) { run(nav.query) }
                    } else if results.isEmpty, !nav.query.isEmpty {
                        // A finished search with no hits must say so.
                        // Showing the generic empty state here made it
                        // look like the search never ran at all.
                        VStack(alignment: .leading, spacing: 8) {
                            Text("No results for “\(nav.query)”")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(Theme.text)
                            Text("Check the spelling, or try an artist or a song title.")
                                .font(.system(size: 14))
                                .foregroundStyle(Theme.dim)
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                    } else if results.isEmpty {
                        emptyState
                    } else {
                        if let seed, let artistName, artistMatch {
                            ArtistCard(name: artistName, artURL: seed.artURL(size: 480),
                                       count: artistTracks.count + 1)
                                .padding(.horizontal, 16)
                        }
                        section("Songs", tracks: results)
                        if !versions.isEmpty {
                            section("More releases", tracks: versions)
                        }
                        if !artistTracks.isEmpty, let artistName {
                            section("More from \(artistName)", tracks: artistTracks)
                        }
                        if !similar.isEmpty {
                            section("Because of this", tracks: similar)
                        }
                    }
                }
                .padding(.vertical, 10)
            }
            .screenBackground()
            .scrollDismissesKeyboard(.immediately)
            .contentMargins(.top, 58, for: .scrollContent)
            .contentMargins(.bottom, 145, for: .scrollContent)
            // Search lives in the floating glass bar, so the tab is only the
            // results list. Nothing repeats the field or eats a nav bar.
            .onChange(of: nav.query) { _, newValue in schedule(newValue) }
            .task { await loadGenres() }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: SearchRoute.self) { route in
                ArtistView(name: route.artist)
            }
            .navigationDestination(for: GenreRoute.self) { route in
                GenreStationView(genre: route.genre)
            }
        }
    }

    /// Recent searches matching the query plus live suggestions, in the
    /// mod's order: your own recent searches first, then catalogue hits.
    private var suggestionRows: [(text: String, recent: Bool)] {
        let q = nav.query.lowercased()
        var rows: [(text: String, recent: Bool)] = []
        for item in recent where item.lowercased().contains(q) {
            rows.append((item, true))
        }
        for sug in suggestions where !rows.contains(where: { $0.text.lowercased() == sug.text.lowercased() }) {
            rows.append((sug.text, false))
        }
        return Array(rows.prefix(8))
    }

    private var suggestionList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(suggestionRows, id: \.text) { row in
                HStack(spacing: 14) {
                    Button {
                        nav.query = row.text
                        hideKeyboard()
                    } label: {
                        HStack(spacing: 14) {
                            WebIcon(name: row.recent ? .time_outline : .search_outline, size: 20)
                                .foregroundStyle(Theme.dim)
                            Text(row.text)
                                .font(.system(size: 16))
                                .foregroundStyle(Theme.text)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(PlainHit())
                    Spacer(minLength: 8)
                    Button {
                        nav.query = row.text
                    } label: {
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 16))
                            .foregroundStyle(Theme.dim)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainHit())
                    .accessibilityLabel("Fill search")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
    }

    // Web's empty search: recent searches, then a genre browse grid.
    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 18) {
            if nav.query.isEmpty {
                if !recentTracks.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Recently played")
                            .font(.system(size: 12, weight: .semibold))
                            .tracking(1.1)
                            .foregroundStyle(Theme.dim)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                ForEach(recentTracks, id: \.id) { track in
                                    Button { player.play([track], startAt: 0) } label: {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Artwork(url: track.artURL(size: 240))
                                                .frame(width: 120, height: 120)
                                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                            Text(track.title)
                                                .font(.system(size: 12.5, weight: .medium))
                                                .foregroundStyle(Theme.text)
                                                .lineLimit(1)
                                            Text(track.artist)
                                                .font(.system(size: 11))
                                                .foregroundStyle(Theme.dim)
                                                .lineLimit(1)
                                        }
                                        .frame(width: 120, alignment: .leading)
                                    }
                                    .buttonStyle(PlainHit())
                                    .trackMenu(track)
                                }
                            }
                        }
                    }
                }
                if !recent.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Recent searches")
                            .font(.system(size: 12, weight: .semibold))
                            .tracking(1.1)
                            .foregroundStyle(Theme.dim)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(recent, id: \.self) { item in
                                    Button { nav.query = item } label: {
                                        Text(item)
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(Theme.text)
                                            .padding(.horizontal, 12).padding(.vertical, 8)
                                            .background(Theme.surface, in: Capsule())
                                    }
                                    .buttonStyle(PlainHit())
                                }
                            }
                        }
                    }
                }
                if genres.isEmpty {
                    Button {
                        Task { await loadGenres() }
                    } label: {
                        HStack(spacing: 8) {
                            Text("Browse genres")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Theme.text)
                            Spacer()
                            Text("Tap to load")
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.dim)
                        }
                    }
                    .buttonStyle(.plain)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Browse genres")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Theme.text)
                            Spacer()
                            Text("\(genres.count) genres")
                                .font(.system(size: 15))
                                .foregroundStyle(Theme.dim)
                        }
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                            ForEach(genres, id: \.genre) { item in
                                Button { nav.searchPath.append(GenreRoute(genre: item.genre)) } label: {
                                    // Apple Music browse card: the cover fills
                                    // the whole card, a dark gradient keeps the
                                    // label legible, and the genre name sits
                                    // big and bold at the bottom-left. The
                                    // label is an overlay on the Artwork (not
                                    // a ZStack child): the old ZStack let the
                                    // label sit below the card's bottom edge,
                                    // so genre names were clipped in half.
                                    Artwork(url: API.hiResThumb(item.covers.first ?? item.cover),
                                                    fallbacks: [(item.covers.first ?? item.cover).flatMap(URL.init(string:))])
                                        .frame(height: 108)
                                        .overlay(
                                            LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .center, endPoint: .bottom)
                                        )
                                        .overlay(alignment: .bottomLeading) {
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(displayGenre(item.genre))
                                                    .font(.system(size: 17, weight: .bold))
                                                    .foregroundStyle(.white)
                                                    .lineLimit(1)
                                                Text("\(item.count) tracks")
                                                    .font(.system(size: 12))
                                                    .foregroundStyle(.white.opacity(0.75))
                                                    .lineLimit(1)
                                            }
                                            .padding(12)
                                        }
                                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                }
                                .buttonStyle(PlainHit())
                            }
                        }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("No matches for “\(nav.query)” yet")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.text)
                    Text("Keep typing — matches appear as you type, or tap a suggestion above.")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.dim)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 26)
    }

    private func loadRecentTracks() async {
        guard recentTracks.isEmpty else { return }
        guard let days = try? await API.shared.history() else { return }
        var seen = Set<String>()
        var out: [Track] = []
        for day in days {
            for ht in day.tracks {
                let t = ht.track
                guard t.isPlayable else { continue }
                let key = t.videoId ?? t.id
                if seen.contains(key) { continue }
                seen.insert(key)
                out.append(t)
                if out.count >= 12 { break }
            }
            if out.count >= 12 { break }
        }
        recentTracks = out
    }

    private func loadGenres() async {
        guard genres.isEmpty else { return }
        // The genre grid is the whole "Browse genres" destination, so a
        // single failed fetch on 3G must not leave the page empty for
        // the rest of the session. Retry a few times before giving up.
        for attempt in 0..<3 {
            if let items = try? await API.shared.genres(), !items.isEmpty {
                genres = items
                break
            }
            if attempt < 2 { try? await Task.sleep(nanoseconds: 700_000_000) }
        }
        await loadRecentTracks()
    }

    /// Web .gb-n uses text-transform: capitalize — first letter of each
    /// word up, the rest untouched (so "R&B" stays "R&B", unlike
    /// String.capitalized which would make it "R&b").
    private func displayGenre(_ s: String) -> String {
        s.split(separator: " ", omittingEmptySubsequences: false)
            .map { w in w.prefix(1).uppercased() + String(w.dropFirst()) }
            .joined(separator: " ")
    }

    @ViewBuilder
    private func section(_ title: String, tracks: [Track]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .tracking(1.1)
                .foregroundStyle(Theme.dim)
                .padding(.horizontal, 16)
                .padding(.bottom, 2)
            ForEach(tracks) { track in
                TrackRow(track: track,
                         playing: player.current?.id == track.id,
                         showDuration: false) {
                    start(track)
                }
                .padding(.horizontal, 16)
                Divider().overlay(Theme.hairline).padding(.leading, 78)
            }
        }
    }

    /// Tapping a search result plays that song, then continues with the
    /// recommender's radio for it. Queuing the result list itself made the
    /// next track whichever other song happened to share the words.
    private func start(_ track: Track) {
        // Tapping a result hides the keyboard (the ScrollView no longer
        // carries a tap gesture for this -- it fought the scroll).
        hideKeyboard()
        player.playSingle(track)
    }

    private func schedule(_ text: String) {
        task?.cancel()
        error = nil
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            results = []
            suggestions = []
            similar = []
            versions = []
            artistTracks = []
            artistMatch = false
            seed = nil
            searching = false
            return
        }
        // (du/156) Clear the old results immediately when a new query is
        // typed, before the debounce + fetch. Otherwise the previous
        // query's songs stay on screen until the new ones arrive.
        results = []
        suggestions = []
        similar = []
        versions = []
        artistTracks = []
        artistMatch = false
        seed = nil
        searchSeq += 1
        let seq = searchSeq
        task = Task {
            // One request per pause in typing, not one per keystroke.
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }
            await fetch(trimmed, seq: seq)
        }
        suggestTask?.cancel()
        suggestTask = Task {
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            if let payload = try? await API.shared.suggest(trimmed) {
                guard !Task.isCancelled else { return }
                suggestions = payload.suggestions
            }
        }
    }

    private func run(_ text: String) {
        task?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        // (du/156) Same immediate clear as schedule(_:).
        results = []
        suggestions = []
        similar = []
        versions = []
        artistTracks = []
        artistMatch = false
        seed = nil
        searchSeq += 1
        let seq = searchSeq
        task = Task { await fetch(trimmed, seq: seq) }
    }

    private func fetch(_ text: String, seq: Int) async {
        searching = true
        defer { searching = false }
        do {
            // (dt/150) Two-step: the main search passes similar=0 so
            // results arrive fast (~0.66s); "Because of this" is fetched
            // separately for the seed and fills in after.
            let payload = try await API.shared.search(text, similar: false)
            guard !Task.isCancelled else { return }
            // (du/151) A newer query has already been issued: this
            // response is stale. Drop it instead of overwriting the
            // newer results with the old query's songs.
            guard seq == searchSeq else { return }
            results = payload.results
            similar = []
            versions = payload.versions
            artistTracks = payload.artistTracks
            artistMatch = payload.artistMatch
            seed = payload.seed
            if let seedId = payload.seed?.id {
                Task {
                    if let items = try? await API.shared.similar(trackId: seedId) {
                        guard !Task.isCancelled else { return }
                        // Only fill in if this is still the latest search.
                        if self.seed?.id == seedId, seq == self.searchSeq {
                            similar = items
                        }
                    }
                }
            }
            if !recent.contains(text) {
                recent = [text] + recent.prefix(7)
                UserDefaults.standard.set(recent, forKey: "themis.recentSearches")
            }
        } catch {
            // A cancelled search is the debounce doing its job (the user
            // typed another character), not a failure. Showing it as
            // "cancelled" is what made real songs look unfindable.
            if Task.isCancelled { return }
            if (error as? URLError)?.code == .cancelled { return }
            self.error = error.localizedDescription
        }
    }
}

/// A push destination on the Search tab's bound path. Pushing through the
/// path (not a plain NavigationLink destination) is what makes
/// nav.searchPath non-empty, which is what hides the floating search field
/// while an artist page is open.
struct SearchRoute: Hashable {
    let artist: String
}

/// A genre's own page, opened from a browse card.
struct GenreRoute: Hashable {
    let genre: String
}

/// A genre station: the server's /genre/station returns the genre's
/// most-played tracks plus YouTube Music's genre results, so this is a
/// real page of songs to play — not a text search for the genre word.
struct GenreStationView: View {
    let genre: String
    @Environment(\.dismiss) private var dismiss
    @State private var player = Player.shared
    @State private var tracks: [Track] = []
    @State private var loading = true
    @State private var error: String?

    private var title: String {
        genre.split(separator: " ", omittingEmptySubsequences: false)
            .map { w in w.prefix(1).uppercased() + String(w.dropFirst()) }
            .joined(separator: " ")
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title)
                            .font(.system(size: 28, weight: .bold))
                            .foregroundStyle(Theme.text)
                        Text(loading ? "Loading..." : "\(tracks.count) tracks")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.dim)
                    }
                    Spacer()
                    if !loading && error == nil {
                        Button {
                            Task {
                                do {
                                    let saved = try await API.shared.genrePlaylist(genre: genre)
                                    ToastCenter.shared.show("Saved \(saved.name) — new songs arrive daily.")
                                } catch {
                                    ToastCenter.shared.show("Could not save this genre.")
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                WebIcon(name: .add, size: 15)
                                Text("Save")
                                    .font(.system(size: 14, weight: .semibold))
                            }
                            .foregroundStyle(Theme.bg)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.white, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 6)
                if loading {
                    SkeletonTracks(count: 8)
                } else if let error {
                    ErrorNote(message: error) { Task { await load() } }
                } else if tracks.isEmpty {
                    Text("No songs in this genre yet.")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.dim)
                        .padding(.horizontal, 16)
                } else {
                    ForEach(tracks) { track in
                        TrackRow(track: track,
                                 playing: player.current?.id == track.id,
                                 showDuration: false) {
                            hideKeyboard()
                            player.playSingle(track)
                        }
                    }
                }
            }
            .padding(.vertical, 10)
        }
        .screenBackground()
        .contentMargins(.top, 58, for: .scrollContent)
        .contentMargins(.bottom, 145, for: .scrollContent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .task { await load() }
    }

    private func load() async {
        loading = true
        error = nil
        defer { loading = false }
        do {
            tracks = try await API.shared.genreStation(genre: genre)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// The round artist result that sits above the song list, exactly where the web
/// player puts it. One tap opens the profile instead of leaving the search.
struct ArtistCard: View {
    let name: String
    let artURL: URL?
    let count: Int

    var body: some View {
        NavigationLink(value: SearchRoute(artist: name)) {
            HStack(spacing: 13) {
                ZStack {
                    Circle().fill(Theme.surfaceHi)
                    if let artURL {
                        Artwork(url: artURL)
                    } else {
                        Text(String(name.prefix(1)).uppercased())
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(Theme.dim)
                    }
                }
                .frame(width: 56, height: 56)
                .clipShape(Circle())

                VStack(alignment: .leading, spacing: 3) {
                    Text(name)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text("Artist · open profile" + (count > 1 ? " · \(count) songs" : ""))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.dim)
                }
                Spacer(minLength: 6)
                WebIcon(name: .chevron_forward, size: 12)
                    .foregroundStyle(Theme.dim)
            }
            .padding(12)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainHit())
    }
}
