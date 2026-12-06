import SwiftUI

/// Discover, the way the web does it: a feed shaped by what you play here,
/// plus the Daily Mix and a genre browse.
struct DiscoverView: View {
    @State private var session = Session.shared
    @State private var player = Player.shared
    @State private var nav = Navigation.shared
    @State private var feed: [Track] = []
    @State private var dailyMix: [Track] = []
    @State private var genres: [GenreBrowseItem] = []
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Discover")
                            .font(.system(size: 30, weight: .bold))
                            .foregroundStyle(Theme.text)
                        Text("From the catalogue · shaped by what you play here")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.dim)
                    }
                    .padding(.horizontal, 18)

                    if !dailyMix.isEmpty {
                        // HERO — the Daily Mix as the big card at the top,
                        // the way Apple Music's browse page leads with one
                        // large featured card. The art is a 2x2 collage of
                        // the mix itself (THEMIS's own content, not a
                        // stock image), with the tagline over it.
                        Button {
                            player.play(dailyMix)
                        } label: {
                            ZStack(alignment: .bottomLeading) {
                                // One full-bleed cover, not a 2x2 collage:
                                // square covers stretched into a wide card
                                // came out out of proportion.
                                Artwork(url: dailyMix.first?.artURL(size: 1280))
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
                                HStack(alignment: .bottom, spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("DAILY MIX")
                                            .font(.system(size: 11, weight: .semibold))
                                            .tracking(1)
                                            .foregroundStyle(.white.opacity(0.85))
                                        Text("Made for you today")
                                            .font(.system(size: 22, weight: .bold))
                                            .foregroundStyle(.white)
                                        Text("\(dailyMix.count) tracks")
                                            .font(.system(size: 13))
                                            .foregroundStyle(.white.opacity(0.8))
                                    }
                                    Spacer()
                                    ZStack {
                                        Circle().fill(Color.white)
                                        WebIcon(name: .play, size: 20)
                                            .foregroundStyle(Color.black)
                                    }
                                    .frame(width: 48, height: 48)
                                    .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
                                }
                                .padding(16)
                            }
                            .frame(height: 220)
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        }
                        .buttonStyle(PlainHit())
                        .padding(.horizontal, 18)
                    }

                    if !genres.isEmpty {
                        // GENRES — a horizontal row of Apple Music-style
                        // browse cards (edge-to-edge art, name at the
                        // bottom), instead of the old two-column list of
                        // small rows. Tapping a card opens that genre's
                        // station, the same destination as Search.
                        VStack(alignment: .leading, spacing: 10) {
                            sectionHeader("Browse genres") { nav.tab = .search }
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 10) {
                                    ForEach(genres, id: \.genre) { item in
                                        Button {
                                            nav.tab = .search
                                            nav.searchPath.append(GenreRoute(genre: item.genre))
                                        } label: {
                                            Artwork(url: API.hiResThumb(item.covers.first ?? item.cover),
                                                    fallbacks: [(item.covers.first ?? item.cover).flatMap(URL.init(string:))])
                                                .frame(width: 150, height: 108)
                                                .overlay(
                                                    LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .center, endPoint: .bottom)
                                                )
                                                .overlay(alignment: .bottomLeading) {
                                                    VStack(alignment: .leading, spacing: 1) {
                                                        Text(item.genre)
                                                            .font(.system(size: 16, weight: .bold))
                                                            .foregroundStyle(.white)
                                                            .lineLimit(1)
                                                        Text("\(item.count) tracks")
                                                            .font(.system(size: 11.5))
                                                            .foregroundStyle(.white.opacity(0.75))
                                                            .lineLimit(1)
                                                    }
                                                    .padding(10)
                                                }
                                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                        }
                                        .buttonStyle(PlainHit())
                                    }
                                }
                                .padding(.horizontal, 18)
                            }
                        }
                    }

                    if loading {
                        SkeletonTracks(count: 6)
                            .padding(.horizontal, 18)
                    } else if let error {
                        ErrorNote(message: error) { Task { await load() } }
                            .padding(.horizontal, 18)
                    } else if !feed.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            sectionHeader("For you")
                            ForEach(Array(feed.enumerated()), id: \.element.id) { index, track in
                                DiscoverRow(track: track) {
                                    player.play(feed, startAt: index)
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, 12)
            }
            .screenBackground()
            .scrollDismissesKeyboard(.interactively)
            .contentMargins(.top, 58, for: .scrollContent)
            .contentMargins(.bottom, 145, for: .scrollContent)
            .toolbar(.hidden, for: .navigationBar)
            .refreshable { await load() }
        }
        .task { await load() }
    }

    /// A section header with a chevron, like Apple Music's browse page.
    /// The action is where the section leads (nil = no destination, plain text).
    private func sectionHeader(_ title: String, action: (() -> Void)? = nil) -> some View {
        Group {
            if let action {
                Button(action: action) {
                    HStack(spacing: 4) {
                        Text(title)
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(Theme.text)
                        WebIcon(name: .chevron_forward, size: 14)
                            .foregroundStyle(Theme.dim)
                    }
                }
                .buttonStyle(PlainHit())
            } else {
                Text(title)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Theme.text)
            }
        }
        .padding(.horizontal, 18)
    }

    private func load() async {
        loading = feed.isEmpty && dailyMix.isEmpty
        error = nil
        do {
            async let f = API.shared.feed(userId: session.userId, section: "discover")
            async let m = API.shared.feed(userId: session.userId, section: "daily-mix")
            async let g = API.shared.genres()
            feed = try await f
            dailyMix = try await m
            genres = try await g
        } catch {
            if feed.isEmpty { self.error = error.localizedDescription }
        }
        loading = false
    }
}

private /// Safe subscript so the hero collage can ask for up to four covers
/// without crashing on a short mix (it falls back to the first cover).
extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

struct DiscoverRow: View {
    let track: Track
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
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
    }
}
