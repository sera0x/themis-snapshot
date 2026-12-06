import SwiftUI

/// Local record of the onboarding picks: the names themselves, and the fact
/// that this device already finished onboarding, so the picker never
/// reappears even if /me has not refreshed yet. The server copy of the
/// same truth is the account's `onboarded` flag (POST /auth/onboarding).
enum OnboardingStore {
    private static let artistsKey = "themis.onboarding.artists"
    private static let doneKey = "themis.onboarding.done"

    static var done: Bool {
        get { UserDefaults.standard.bool(forKey: doneKey) }
        set { UserDefaults.standard.set(newValue, forKey: doneKey) }
    }

    static var savedArtists: [String] {
        get { UserDefaults.standard.stringArray(forKey: artistsKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: artistsKey) }
    }
}

/// First launch for a new account: pick artists so the recommender has
/// something to build from — no import needed. Same source as the web
/// onboarding grid (GET /explore/artists) and the same save
/// (POST /auth/onboarding). Shown only while /me says onboarded == false;
/// see the RootView gate in THEMISApp.swift.
struct OnboardingView: View {
    @State private var session = Session.shared
    @State private var artists: [ExploreArtist] = []
    @State private var loading = true
    @State private var query = ""
    @State private var searchResults: [ExploreArtist] = []
    @State private var searching = false
    @State private var selected: Set<String> = []
    @State private var displayNames: [String: String] = [:]
    @State private var pickOrder: [String] = []
    @State private var saving = false
    @State private var notice: String?
    @State private var searchTask: Task<Void, Never>?
    @State private var youTubeAuth = YouTubeAuth.shared
    @State private var showYouTubeLogin = false

    /// The user's own rule: at least 2, at most 5 (they said 2–3; the
    /// picker requires 2 and allows up to 5).
    private static let minPicks = 2
    private static let maxPicks = 5

    /// Last resort when the server has no artists at all (no history, no
    /// subscriptions, charts down): the picker still has to work.
    private static let fallbackNames = [
        "Burna Boy", "Wizkid", "Davido", "Tems", "Asake", "Rema",
        "Drake", "Taylor Swift", "The Weeknd", "Beyoncé", "Ed Sheeran", "Coldplay",
    ]

    private var canContinue: Bool { selected.count >= Self.minPicks }

    private var countText: String {
        if selected.count < Self.minPicks {
            "Pick at least 2 artists (\(selected.count)/\(Self.minPicks))"
        } else {
            "\(selected.count) selected · up to \(Self.maxPicks)"
        }
    }

    private var shownArtists: [ExploreArtist] {
        query.trimmingCharacters(in: .whitespaces).count >= 2 ? searchResults : artists
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 48)

            Text("Pick your artists")
                .font(.system(size: 32, weight: .semibold))
                .tracking(-1)
                .foregroundStyle(Theme.text)
                .padding(.bottom, 8)
            Text("Choose \(Self.minPicks)–\(Self.maxPicks) artists you love. Your feed and radio build from them — no import needed.")
                .font(.system(size: 15))
                .foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 20)

            searchField
                .padding(.bottom, 16)

            if loading {
                HStack(spacing: 10) {
                    EqBars(color: Theme.accent, height: 11)
                    Text("Reading your listening history…")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.dim)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 60)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())],
                              spacing: 16) {
                        ForEach(shownArtists) { artist in
                            artistTile(artist)
                        }
                    }
                    .padding(.bottom, 16)
                }
                .scrollDismissesKeyboard(.interactively)
            }

            Spacer(minLength: 8)

            Text(countText)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.dim)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.bottom, 10)

            if let notice, !notice.isEmpty {
                Text(notice)
                    .font(.system(size: 13))
                    .foregroundStyle(Color(red: 1, green: 0.42, blue: 0.39))
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.bottom, 10)
            }

            // (dt/150) Optional YouTube sign-in: brings your
            // playlists and Liked Songs in, and music plays more
            // reliably (fewer bot-checks). Skipping is fine — the
            // artist picks above are enough to start.
            if youTubeAuth.isSignedIn {
                HStack(spacing: 12) {
                    WebIcon(name: .checkmark_circle, size: 20)
                        .foregroundStyle(Theme.text)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Signed in to YouTube")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Theme.text)
                        Text("Your playlists and Liked Songs will be imported")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.dim)
                    }
                    Spacer(minLength: 8)
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 12)
            } else {
                Button { showYouTubeLogin = true } label: {
                    HStack(spacing: 12) {
                        WebIcon(name: .musical_notes, size: 20)
                            .foregroundStyle(Theme.text)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Sign in with YouTube (optional)")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(Theme.text)
                            Text("Import your playlists and Liked Songs")
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.dim)
                        }
                        Spacer(minLength: 8)
                        WebIcon(name: .chevron_forward, size: 14)
                            .foregroundStyle(Theme.dim)
                    }
                    .padding(.horizontal, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlainHit())
                .padding(.bottom, 12)
                .sheet(isPresented: $showYouTubeLogin) {
                    YouTubeLoginView()
                }
            }

            Button(action: { Task { await finish() } }) {
                ZStack {
                    Capsule()
                        .fill(Theme.accent)
                    if saving {
                        EqBars(color: Theme.bg, height: 12)
                    } else {
                        Text("Start listening")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Theme.bg)
                    }
                }
                .frame(height: 50)
            }
            .buttonStyle(PlainHit())
            .disabled(!canContinue || saving)
            .opacity(canContinue ? 1 : 0.45)
            .padding(.bottom, 8)
        }
        .padding(.horizontal, 22)
        .screenBackground()
        .task { await loadArtists() }
        .onChange(of: query) { _, newValue in runSearch(query: newValue) }
    }

    // MARK: - Search

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.dim)
            TextField("Search any artist", text: $query)
                .font(.system(size: 16))
                .foregroundStyle(Theme.text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !query.isEmpty {
                Button(action: { query = "" }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.dim)
                }
                .buttonStyle(PlainHit())
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 48)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                .stroke(Theme.hairline, lineWidth: 1)
        )
    }

    private func runSearch(query: String) {
        searchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 2 else {
            searchResults = []
            searching = false
            return
        }
        searching = true
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            do {
                // The search endpoint returns tracks; the distinct artists
                // behind them are the pickable rows, exactly like the web
                // onboarding search (/search?q=… then cleanArtist per hit).
                let payload = try await API.shared.search(trimmed, similar: false)
                var seen: Set<String> = []
                var found: [ExploreArtist] = []
                for track in ([payload.seed].compactMap { $0 } + payload.artistTracks + payload.results) {
                    let name = track.artist.trimmingCharacters(in: .whitespaces)
                    let key = name.lowercased()
                    guard !name.isEmpty, !seen.contains(key) else { continue }
                    seen.insert(key)
                    found.append(ExploreArtist(name: name,
                                               image: track.thumbnailHD ?? track.thumbnail ?? "",
                                               subscribers: "", source: "search", plays: 0))
                }
                guard !Task.isCancelled else { return }
                searchResults = found
            } catch {
                guard !Task.isCancelled else { return }
                searchResults = []
            }
            searching = false
        }
    }

    // MARK: - Grid

    private func artistTile(_ artist: ExploreArtist) -> some View {
        let key = artist.name.lowercased()
        let isSelected = selected.contains(key)
        return Button(action: { toggle(artist) }) {
            VStack(spacing: 8) {
                ZStack(alignment: .topTrailing) {
                    artistImage(artist)
                        .frame(width: 96, height: 96)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(isSelected ? Theme.accent : Theme.hairline,
                                        lineWidth: isSelected ? 2 : 1)
                        )
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(Theme.accent)
                            .background(Circle().fill(Theme.bg))
                            .offset(x: 6, y: -6)
                    }
                }
                Text(artist.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isSelected ? Theme.text : Theme.dim)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(height: 32, alignment: .top)
            }
        }
        .buttonStyle(PlainHit())
        .opacity(!isSelected && selected.count >= Self.maxPicks ? 0.45 : 1)
    }

    @ViewBuilder
    private func artistImage(_ artist: ExploreArtist) -> some View {
        if let url = URL(string: artist.image), !artist.image.isEmpty {
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    initialTile(artist.name)
                }
            }
        } else {
            initialTile(artist.name)
        }
    }

    private func initialTile(_ name: String) -> some View {
        ZStack {
            Theme.surfaceHi
            Text(String(name.prefix(1)).uppercased())
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(Theme.dim)
        }
    }

    private func toggle(_ artist: ExploreArtist) {
        let key = artist.name.lowercased()
        if selected.contains(key) {
            selected.remove(key)
            displayNames.removeValue(forKey: key)
            pickOrder.removeAll { $0 == key }
            notice = nil
        } else if selected.count >= Self.maxPicks {
            notice = "Pick up to \(Self.maxPicks) artists."
        } else {
            selected.insert(key)
            displayNames[key] = artist.name
            pickOrder.append(key)
            notice = nil
        }
    }

    // MARK: - Load + save

    private func loadArtists() async {
        // Pre-fill from picks already saved on this device or on the
        // account, like the web grid pre-filling from me.artists.
        let saved = OnboardingStore.savedArtists + (session.me?.artists ?? [])
        for name in saved {
            let key = name.lowercased()
            if !selected.contains(key), selected.count < Self.maxPicks {
                selected.insert(key)
                displayNames[key] = name
                pickOrder.append(key)
            }
        }
        loading = true
        do {
            let items = try await API.shared.exploreArtists(limit: 30)
            artists = items.isEmpty
                ? Self.fallbackNames.map { ExploreArtist(name: $0, image: "", subscribers: "", source: "fallback", plays: 0) }
                : items
        } catch {
            // Offline on first launch: the bundled list still lets the
            // user pick; the save below retries the server when tapped.
            artists = Self.fallbackNames.map { ExploreArtist(name: $0, image: "", subscribers: "", source: "fallback", plays: 0) }
        }
        loading = false
    }

    private var pickedNames: [String] {
        // Tap order: the first pick is the radio seed.
        pickOrder.compactMap { displayNames[$0] }
    }

    private func finish() async {
        guard canContinue, !saving else { return }
        saving = true
        notice = nil
        let names = pickedNames
        // Persist locally first, then tell the server — the server flips
        // onboarded and follows each artist (POST /auth/onboarding).
        OnboardingStore.savedArtists = names
        do {
            try await API.shared.submitOnboarding(artists: names)
            OnboardingStore.done = true
        } catch {
            notice = error.localizedDescription
            saving = false
            return
        }
        await seedPlayback(from: names)
        await session.refreshMe()
        saving = false
    }

    /// Home must open with music, not an empty screen: build a queue from
    /// the first pick's artist radio (the same path as playing an artist
    /// shelf — the queue keeps topping up from that artist's world).
    /// Falls back to playing the first track found for the artist.
    private func seedPlayback(from names: [String]) async {
        guard let first = names.first else { return }
        let userId = await session.userId
        if let radio = try? await API.shared.artistRadio(artist: first, userId: userId),
           !radio.isEmpty {
            await MainActor.run { Player.shared.play(radio, artist: first) }
            return
        }
        if let found = try? await API.shared.search(first, similar: false),
           let track = (found.artistTracks + found.results).first(where: { $0.isPlayable }) {
            await MainActor.run { Player.shared.playSingle(track) }
        }
    }
}
