import SwiftUI
import PhotosUI

/// Your profile, the way the web does it: avatar, Recap card, stats, top
/// artists, following, listening history, sign out.
struct ProfileView: View {
    @State private var session = Session.shared
    @State private var player = Player.shared
    @State private var wrapped: WrappedPayload?
    @State private var history: [HistoryDay] = []
    @State private var follows: [FollowSummary] = []
    @State private var showRecap = false
    @State private var loading = true
    @State private var avatarItem: PhotosPickerItem?
    @State private var avatarBusy = false
    @State private var avatarNotice: String?

    private var displayName: String { session.me?.displayName ?? session.me?.username ?? "Listener" }
    private var initial: String { String(displayName.prefix(1)).uppercased() }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 14) {
                        // Tap the avatar to change your profile picture.
                        PhotosPicker(selection: $avatarItem, matching: .images) {
                            ZStack {
                                Circle().fill(Theme.surfaceHi).frame(width: 64, height: 64)
                                if let pic = session.me?.picture, !pic.isEmpty,
                                   let url = API.mediaURL(pic) {
                                    AsyncImage(url: url) { phase in
                                        if let image = phase.image {
                                            image.resizable().scaledToFill()
                                        } else {
                                            Text(initial)
                                                .font(.system(size: 26, weight: .bold))
                                                .foregroundStyle(Theme.text)
                                        }
                                    }
                                    .frame(width: 64, height: 64)
                                    .clipShape(Circle())
                                } else {
                                    Text(initial)
                                        .font(.system(size: 26, weight: .bold))
                                        .foregroundStyle(Theme.text)
                                }
                                if avatarBusy {
                                    ProgressView()
                                        .tint(.white)
                                        .frame(width: 64, height: 64)
                                        .background(Circle().fill(Color.black.opacity(0.4)))
                                }
                            }
                        }
                        .buttonStyle(PlainHit())
                        .disabled(avatarBusy)
                        .onChange(of: avatarItem) { _, item in
                            guard let item else { return }
                            avatarBusy = true
                            Task {
                                defer { avatarBusy = false; avatarItem = nil }
                                do {
                                    guard let data = try await item.loadTransferable(type: Data.self) else {
                                        avatarNotice = "Could not read that photo."
                                        return
                                    }
                                    _ = try await API.shared.uploadAvatar(image: data)
                                    await session.refreshMe()
                                    avatarNotice = "Profile picture updated."
                                    ToastCenter.shared.show("Profile picture updated.")
                                } catch {
                                    avatarNotice = error.localizedDescription
                                }
                            }
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(displayName)
                                .font(.system(size: 27, weight: .semibold))
                                .tracking(-1.1)
                                .foregroundStyle(Theme.text)
                            Text("SIGNED IN")
                                .font(.system(size: 9.5, design: .monospaced))
                                .tracking(1.3)
                                .foregroundStyle(Theme.dim)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 16)

                    Button { showRecap = true } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("YOUR DAY IN MUSIC")
                                .font(.system(size: 9, design: .monospaced))
                                .tracking(1.4)
                                .foregroundStyle(Theme.dim)
                            Text("Daily recap")
                                .font(.system(size: 26, weight: .bold))
                                .tracking(-0.8)
                                .foregroundStyle(.white)
                            HStack {
                                Text("Top artists, tracks, genres and minutes")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(Theme.dim)
                                Spacer()
                                WebIcon(name: .chevron_forward, size: 14)
                                    .foregroundStyle(Theme.dim)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(LinearGradient(colors: [Color.white.opacity(0.09), Color.white.opacity(0.02)], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.white.opacity(0.14), lineWidth: 1))
                    }
                    .buttonStyle(PlainHit())
                    .padding(.horizontal, 16)

                    if let wrapped, !wrapped.topArtists.isEmpty {
                        sectionTitle("Top artists")
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                ForEach(wrapped.topArtists, id: \.name) { artist in
                                    Button {
                                        ActionCenter.shared.openArtist(artist.name)
                                    } label: {
                                        VStack(spacing: 6) {
                                            AsyncImage(url: URL(string: artist.thumbnail ?? "")) { phase in
                                                if let image = phase.image {
                                                    image.resizable().scaledToFill()
                                                } else {
                                                    Circle().fill(Theme.surfaceHi)
                                                }
                                            }
                                            .frame(width: 64, height: 64)
                                            .clipShape(Circle())
                                            Text(artist.name)
                                                .font(.system(size: 12, weight: .medium))
                                                .foregroundStyle(Theme.text)
                                                .lineLimit(1)
                                                .frame(width: 72)
                                            Text("\(artist.plays) plays")
                                                .font(.system(size: 11))
                                                .foregroundStyle(Theme.dim)
                                        }
                                    }
                                    .buttonStyle(PlainHit())
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }

                    if !follows.isEmpty {
                        sectionTitle("Following")
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(follows, id: \.name) { follow in
                                    Button {
                                        ActionCenter.shared.openArtist(follow.name)
                                    } label: {
                                        Text(follow.name)
                                            .font(.system(size: 14, weight: .medium))
                                            .foregroundStyle(Theme.text)
                                            .padding(.horizontal, 14)
                                            .frame(height: 36)
                                            .background(Theme.surface, in: Capsule())
                                    }
                                    .buttonStyle(PlainHit())
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }

                    if !history.isEmpty {
                        sectionTitle("Listening history")
                        ForEach(history.prefix(3), id: \.date) { day in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(day.date)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Theme.dim)
                                    .padding(.horizontal, 16)
                                ForEach(day.tracks.prefix(4), id: \.track.id) { entry in
                                    Button {
                                        player.play([entry.track])
                                    } label: {
                                        HStack(spacing: 12) {
                                            AsyncImage(url: entry.track.artURL(size: 160)) { phase in
                                                if let image = phase.image {
                                                    image.resizable().scaledToFill()
                                                } else {
                                                    RoundedRectangle(cornerRadius: 8).fill(Theme.surfaceHi)
                                                }
                                            }
                                            .frame(width: 44, height: 44)
                                            .clipShape(RoundedRectangle(cornerRadius: 8))
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(entry.track.title)
                                                    .font(.system(size: 14, weight: .semibold))
                                                    .foregroundStyle(Theme.text)
                                                    .lineLimit(1)
                                                Text(entry.track.artist)
                                                    .font(.system(size: 12))
                                                    .foregroundStyle(Theme.dim)
                                                    .lineLimit(1)
                                            }
                                            Spacer()
                                            Text(entry.plays > 1 ? "×\(entry.plays)" : "")
                                                .font(.system(size: 10, design: .monospaced))
                                                .foregroundStyle(Theme.dim)
                                        }
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 5)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(PlainHit())
                                    .trackMenu(entry.track)
                                }
                            }
                        }
                    }

                    Button {
                        session.signOut()
                    } label: {
                        Text("SIGN OUT")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .tracking(1.5)
                            .foregroundStyle(Theme.text)
                            .frame(maxWidth: .infinity)
                            .frame(height: 48)
                            .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 1))
                    }
                    .buttonStyle(PlainHit())
                    .padding(.horizontal, 16)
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
        .sheet(isPresented: $showRecap) {
            RecapView(wrapped: wrapped)
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(Theme.dim)
            .padding(.horizontal, 16)
    }

    private func load() async {
        loading = true
        async let w = API.shared.wrapped(days: 1)
        async let h = API.shared.history()
        async let l = API.shared.library()
        wrapped = try? await w
        history = (try? await h) ?? []
        follows = (try? await l)?.follows ?? []
        loading = false
    }
}

/// A small badge chip for a Replay milestone.
private func milestoneChip(_ title: String, systemImage: String) -> some View {
    HStack(spacing: 5) {
        Image(systemName: systemImage)
            .font(.system(size: 11, weight: .semibold))
        Text(title)
            .font(.system(size: 12, weight: .semibold))
    }
    .foregroundStyle(Theme.text)
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .background(Theme.surfaceHi, in: Capsule())
}

/// Wrapped-style recap, built from this listener's own plays.
/// Daily / weekly / yearly roundups, Airbuds-style: the same Wrapped
/// data, just a different window. The profile loads "today" by default.
enum RecapPeriod: Int, CaseIterable, Identifiable {
    case today = 1
    case week = 7
    case month = 30
    case year = 365

    var id: Int { rawValue }
    var label: String {
        switch self {
        case .today: return "Today"
        case .week: return "This Week"
        case .month: return "This Month"
        case .year: return "This Year"
        }
    }
    var subtitle: String {
        switch self {
        case .today: return "Your day in music"
        case .week: return "Your week in music"
        case .month: return "Your month in music"
        case .year: return "Your year in music"
        }
    }
}

struct RecapView: View {
    @State private var wrapped: WrappedPayload?
    @State private var loading = false
    @State private var loadFailed = false
    @State private var period: RecapPeriod = .today
    @State private var player = Player.shared
    @Environment(\.dismiss) private var dismiss

    init(wrapped: WrappedPayload?) {
        _wrapped = State(initialValue: wrapped)
    }

    /// Fetch the Recap for the current period. A failed fetch leaves
    /// `wrapped` untouched (so a previous period's data stays visible)
    /// and surfaces a retry instead of the "No plays yet" empty state,
    /// which wrongly implies the user has never listened.
    private func loadRecap() async {
        loading = true
        loadFailed = false
        do {
            let fresh = try await API.shared.wrapped(days: period.rawValue)
            wrapped = fresh
        } catch {
            loadFailed = true
        }
        loading = false
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    // Airbuds-style roundups: today, this week, this year.
                    // Switching re-fetches the same /wrapped endpoint with
                    // a different window. A failed fetch keeps the data
                    // already on screen instead of blanking the recap.
                    Picker("Roundup", selection: $period) {
                        ForEach(RecapPeriod.allCases) { p in
                            Text(p.label).tag(p)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .task(id: period) {
                        await loadRecap()
                    }
                    if let wrapped {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(period.subtitle)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.dim)
                            Text("Recap")
                                .font(.system(size: 30, weight: .bold))
                                .foregroundStyle(Theme.text)
                            Text("\(wrapped.plays) plays · \(wrapped.minutes) minutes · \(wrapped.uniqueArtists) artists")
                                .font(.system(size: 14))
                                .foregroundStyle(Theme.dim)
                            // MILESTONES -- badges for the month/year, the
                            // way Apple Music's Replay shows them. Only the
                            // ones earned are shown.
                            if wrapped.uniqueArtists >= 500 || wrapped.minutes >= 10000 {
                                HStack(spacing: 8) {
                                    if wrapped.uniqueArtists >= 500 {
                                        milestoneChip("500 Artists Played", systemImage: "person.3.fill")
                                    }
                                    if wrapped.minutes >= 10000 {
                                        milestoneChip("10,000 Minutes", systemImage: "clock.fill")
                                    }
                                }
                                .padding(.top, 6)
                            }
                            Button {
                                // The share preview overlay lives under
                                // this sheet, so dismiss first and render
                                // the card once the sheet is gone.
                                dismiss()
                                Task {
                                    try? await Task.sleep(nanoseconds: 400_000_000)
                                    ShareCenter.shared.shareWrapped(wrapped: wrapped)
                                }
                            } label: {
                                Label("Share your Wrapped", systemImage: "square.and.arrow.up")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(Theme.text)
                                    .padding(.horizontal, 14)
                                    .frame(height: 40)
                                    .background(Theme.surface, in: Capsule())
                            }
                            .padding(.top, 10)
                            if let busiest = wrapped.busiestDay {
                                Text("Busiest day: \(busiest.date) — \(busiest.plays) plays")
                                    .font(.system(size: 14))
                                    .foregroundStyle(Theme.dim)
                            }
                        }
                        .padding(.horizontal, 16)

                        if !wrapped.topGenres.isEmpty {
                            Text("Top genres")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(Theme.text)
                                .padding(.horizontal, 16)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(wrapped.topGenres, id: \.label) { genre in
                                        Text("\(genre.label) · \(genre.plays)")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(Theme.text)
                                            .padding(.horizontal, 12)
                                            .frame(height: 32)
                                            .background(Theme.surface, in: Capsule())
                                    }
                                }
                                .padding(.horizontal, 16)
                            }
                        }

                        if !wrapped.topArtists.isEmpty {
                            Text("Top artists")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(Theme.text)
                                .padding(.horizontal, 16)
                            ForEach(Array(wrapped.topArtists.enumerated()), id: \.element.name) { index, artist in
                                Button {
                                    dismiss()
                                    ActionCenter.shared.openArtist(artist.name)
                                } label: {
                                    HStack(spacing: 12) {
                                        Text("\(index + 1)")
                                            .font(.system(size: 16, weight: .bold))
                                            .foregroundStyle(Theme.dim)
                                            .frame(width: 24)
                                        AsyncImage(url: URL(string: artist.thumbnail ?? "")) { phase in
                                            if let image = phase.image {
                                                image.resizable().scaledToFill()
                                            } else {
                                                Circle().fill(Theme.surfaceHi)
                                            }
                                        }
                                        .frame(width: 48, height: 48)
                                        .clipShape(Circle())
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(artist.name)
                                                .font(.system(size: 15, weight: .medium))
                                                .foregroundStyle(Theme.text)
                                            Text("\(artist.plays) plays · \(artist.minutes) min")
                                                .font(.system(size: 13))
                                                .foregroundStyle(Theme.dim)
                                        }
                                        Spacer()
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 5)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(PlainHit())
                            }
                        }

                        if !wrapped.topTracks.isEmpty {
                            Text("Top tracks")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(Theme.text)
                                .padding(.horizontal, 16)
                            ForEach(Array(wrapped.topTracks.enumerated()), id: \.element.id) { index, track in
                                Button {
                                    player.play(wrapped.topTracks, startAt: index)
                                } label: {
                                    HStack(spacing: 12) {
                                        Text("\(index + 1)")
                                            .font(.system(size: 16, weight: .bold))
                                            .foregroundStyle(Theme.dim)
                                            .frame(width: 24)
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
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 5)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(PlainHit())
                                .trackMenu(track)
                            }
                        }
                    } else if loading {
                        HStack(spacing: 10) {
                            ProgressView()
                                .tint(.white)
                            Text("Loading your Recap…")
                                .font(.system(size: 15))
                                .foregroundStyle(Theme.dim)
                        }
                        .padding(18)
                    } else if loadFailed {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Couldn’t load your Recap — check your connection and try again.")
                                .font(.system(size: 15))
                                .foregroundStyle(Theme.dim)
                            Button("Try again") {
                                Task { await loadRecap() }
                            }
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Theme.surfaceHi, in: Capsule())
                            .buttonStyle(.plain)
                        }
                        .padding(18)
                    } else {
                        Text("No plays yet — listen a little and your Recap will build itself.")
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.dim)
                            .padding(18)
                    }
                }
                .padding(.vertical, 12)
            }
            .screenBackground()
            .navigationTitle("Recap")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
