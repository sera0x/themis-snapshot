import SwiftUI
import UIKit

/// Importing a playlist should feel like finding it, not like pasting a link.
/// Deezer is the default: type a name, see real public playlists and albums
/// with their covers and counts, tap the one you want. Spotify and Apple stay
/// available as a pasted link for people who already have one.
struct ImportPlaylistsView: View {
    enum Source: String, CaseIterable, Identifiable {
        case deezer, spotify, apple, youtube

        var id: String { rawValue }

        var title: String {
            switch self {
            case .deezer: return "Deezer"
            case .spotify: return "Spotify"
            case .apple: return "Apple"
            case .youtube: return "Account"
            }
        }

        var hint: String {
            switch self {
            case .deezer: return "Search by name"
            case .spotify: return "open.spotify.com/playlist/…"
            case .apple: return "music.apple.com/…/playlist/…"
            case .youtube: return "Pick from your connected account"
            }
        }
    }

    enum DeezerKind: String, CaseIterable, Identifiable {
        case playlist, album

        var id: String { rawValue }
        var title: String { self == .playlist ? "Playlists" : "Albums" }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var source: Source = .deezer
    @State private var link = ""
    @State private var starting = false
    @State private var job: ImportJob?
    @State private var pollTask: Task<Void, Never>?
    @State private var error: String?

    @State private var deezerKind: DeezerKind = .playlist
    @State private var deezerQuery = ""
    @State private var deezerResults: [DeezerResult] = []
    @State private var searchingDeezer = false
    @State private var searchTask: Task<Void, Never>?
    @State private var picked: String?

    @State private var playlists: [YtPlaylist] = []
    @State private var loadingLists = false
    @State private var importing: String?
    @State private var imported: Set<String> = []
    @State private var showHelp = false
    @State private var services: [ImportService] = []

    var onImported: () -> Void = {}

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Picker("Source", selection: $source) {
                    ForEach(Source.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: source) { _, _ in
                    error = nil
                    job = nil
                    searchTask?.cancel()
                    if source == .youtube, playlists.isEmpty {
                        Task { await loadLists() }
                    }
                }

                transferHint

                if source == .deezer {
                    deezerImport
                } else if source == .youtube {
                    youtubePicker
                } else {
                    linkImport
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
        .screenBackground()
        .navigationTitle("Import playlists")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .sheet(isPresented: $showHelp) {
            TransferHelpView(services: services) { picked in
                showHelp = false
                source = picked
            }
            .preferredColorScheme(.dark)
        }
        .task {
            if source == .youtube, playlists.isEmpty { await loadLists() }
            if services.isEmpty {
                services = (try? await API.shared.importServices()) ?? []
            }
        }
        .onDisappear {
            pollTask?.cancel()
            searchTask?.cancel()
        }
    }

    /// The Soundiiz / TuneMyMusic path, stated where the choice is made: sign
    /// in over there, move the library to a public playlist, then bring that
    /// link here. No password is ever typed into THEMIS.
    private var transferHint: some View {
        Button {
            showHelp = true
        } label: {
            HStack(alignment: .top, spacing: 12) {
                WebIcon(name: .swap_horizontal, size: 15)
                    .foregroundStyle(Theme.text)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Coming from another app?")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text("Transfer with Soundiiz or TuneMyMusic, or paste a public link. THEMIS never asks for another app's password.")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                WebIcon(name: .chevron_forward, size: 12)
                    .foregroundStyle(Theme.dim)
                    .padding(.top, 2)
            }
            .padding(14)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainHit())
    }

    // MARK: - Deezer search

    private var deezerImport: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Search Deezer and tap a playlist or album. Every song is matched to a playable recording here — no link and nothing linked to an account on the other service.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.dim)

            Picker("Format", selection: $deezerKind) {
                ForEach(DeezerKind.allCases) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: deezerKind) { _, _ in
                schedule(deezerQuery, immediate: true)
            }

            HStack(spacing: 9) {
                WebIcon(name: .search, size: 13)
                    .foregroundStyle(Theme.dim)
                TextField(deezerKind == .playlist ? "Search Deezer playlists" : "Search Deezer albums",
                          text: $deezerQuery)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.text)
                    .submitLabel(.search)
                    .onSubmit { schedule(deezerQuery, immediate: true) }
                if !deezerQuery.isEmpty {
                    Button {
                        deezerQuery = ""
                        deezerResults = []
                        error = nil
                    } label: {
                        WebIcon(name: .close_circle_outline, size: 13)
                            .foregroundStyle(Theme.dim)
                    }
                    .buttonStyle(PlainHit())
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 46)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                    .stroke(Theme.hairline, lineWidth: 1)
            )
            .onChange(of: deezerQuery) { _, text in
                schedule(text, immediate: false)
            }

            if let error {
                Text(error)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.dim)
            }

            if searchingDeezer {
                SkeletonTracks(count: 5)
            } else if deezerResults.isEmpty {
                Text(deezerQuery.trimmingCharacters(in: .whitespaces).count < 2
                     ? "Type at least two letters to search."
                     : "Nothing matched that search.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.dim)
                    .padding(.top, 4)
            } else {
                VStack(spacing: 0) {
                    ForEach(deezerResults) { item in
                        deezerRow(item)
                        Rectangle()
                            .fill(Theme.hairline)
                            .frame(height: 1)
                            .padding(.leading, 62)
                    }
                }
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            }

            if let job {
                jobCard(job)
            }
        }
    }

    private func deezerRow(_ item: DeezerResult) -> some View {
        Button {
            startDeezer(item)
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    Theme.surfaceHi
                    if let art = item.art, let url = URL(string: art) {
                        Artwork(url: url)
                    } else {
                        WebIcon(name: item.kind == "album" ? .albums : .musical_notes, size: 18)
                            .foregroundStyle(Theme.dim)
                    }
                }
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text(subtitle(for: item))
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.dim)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)

                if picked == item.id {
                    EqBars(color: Theme.text, height: 11)
                } else {
                    WebIcon(name: .download_outline, size: 18)
                        .foregroundStyle(Theme.dim)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 66)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainHit())
        .disabled(picked != nil)
    }

    private func subtitle(for item: DeezerResult) -> String {
        var parts: [String] = []
        if !item.subtitle.isEmpty { parts.append(item.subtitle) }
        if item.count > 0 { parts.append("\(item.count) song\(item.count == 1 ? "" : "s")") }
        return parts.isEmpty ? (item.kind == "album" ? "Album" : "Playlist") : parts.joined(separator: " · ")
    }

    private func schedule(_ text: String, immediate: Bool) {
        searchTask?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            deezerResults = []
            searchingDeezer = false
            return
        }
        error = nil
        searchTask = Task {
            if !immediate {
                // One request per pause in typing, not one per keystroke.
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
            guard !Task.isCancelled else { return }
            searchingDeezer = true
            defer { if !Task.isCancelled { searchingDeezer = false } }
            do {
                let found = try await API.shared.deezerSearch(trimmed, kind: deezerKind.rawValue)
                guard !Task.isCancelled else { return }
                deezerResults = found
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func startDeezer(_ item: DeezerResult) {
        guard picked == nil else { return }
        picked = item.id
        error = nil
        job = nil
        Task {
            defer { picked = nil }
            do {
                let started = try await API.shared.importDeezer(kind: item.kind,
                                                               id: item.id,
                                                               name: item.title)
                job = started
                guard let id = started.jobId else {
                    error = "The server did not start that import."
                    return
                }
                poll(id)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    // MARK: - Link import (Spotify / Apple Music)

    private var linkImport: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Paste a public playlist link from \(source == .apple ? "Apple Music" : source.title). Every song is matched to a playable recording here — nothing is linked to your account on the other service.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.dim)

            VStack(alignment: .leading, spacing: 10) {
                TextField(source.hint, text: $link)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 14)
                    .frame(height: 46)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                            .stroke(Theme.hairline, lineWidth: 1)
                    )

                HStack(spacing: 10) {
                    Button {
                        if let text = UIPasteboard.general.string { link = text }
                    } label: {
                        Text("Paste")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(Theme.surfaceHi, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                    }
                    .buttonStyle(PlainHit())

                    Button(action: start) {
                        ZStack {
                            RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                                .fill(Theme.accent)
                            if starting {
                                EqBars(color: Theme.bg, height: 10)
                            } else {
                                Text("Import")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(Theme.bg)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                    }
                    .buttonStyle(PlainHit())
                    .disabled(starting || link.trimmingCharacters(in: .whitespaces).isEmpty)
                    .opacity(link.trimmingCharacters(in: .whitespaces).isEmpty ? 0.45 : 1)
                }
            }

            if let error {
                Text(error)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.dim)
            }

            if let job {
                jobCard(job)
            }
        }
    }

    private func jobCard(_ job: ImportJob) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(job.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text(statusLine(job))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.dim)
                }
                Spacer(minLength: 8)
                if job.isRunning {
                    EqBars(color: Theme.text, height: 12)
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12)).frame(height: 3)
                    Capsule().fill(Color.white)
                        .frame(width: max(2, geo.size.width * job.progress), height: 3)
                }
            }
            .frame(height: 3)

            if !job.isRunning {
                if job.state == "error" {
                    Text(job.detail ?? "The import stopped.")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.dim)
                } else {
                    Text(job.imported > 0
                         ? "Imported \(job.imported) new songs into your library."
                         : "Everything in that playlist was already in your library.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.text)
                    if !job.unmatched.isEmpty {
                        Text("\(job.unmatched.count) song\(job.unmatched.count == 1 ? "" : "s") could not be matched.")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.dim)
                    }
                }
            }
        }
        .padding(14)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }

    private func statusLine(_ job: ImportJob) -> String {
        if job.state == "error" { return "Import failed" }
        if job.isRunning { return "Matching \(job.done) of \(job.total) songs" }
        return "\(job.total) songs · \(job.sourceName)"
    }

    private func start() {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !starting else { return }
        starting = true
        error = nil
        job = nil
        Task {
            defer { starting = false }
            do {
                let started = try await API.shared.importLink(url: trimmed)
                job = started
                guard let id = started.jobId else {
                    error = "The server did not start that import."
                    return
                }
                poll(id)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func poll(_ id: String) {
        pollTask?.cancel()
        pollTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let fresh = try? await API.shared.importStatus(jobId: id) else { continue }
                job = fresh
                if !fresh.isRunning {
                    onImported()
                    link = ""
                    return
                }
            }
        }
    }

    // MARK: - YouTube Music account

    private var youtubePicker: some View {
        VStack(alignment: .leading, spacing: 0) {
            if loadingLists {
                SkeletonTracks(count: 6)
            } else if playlists.isEmpty {
                Text("No playlists found in the connected account.")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.dim)
                    .padding(.top, 10)
            } else {
                ForEach(playlists) { playlist in
                    row(playlist)
                    Rectangle()
                        .fill(Theme.hairline)
                        .frame(height: 1)
                        .padding(.leading, 62)
                }
            }
        }
    }

    private func row(_ playlist: YtPlaylist) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Theme.surfaceHi
                if let thumb = playlist.thumbnail, let url = URL(string: thumb) {
                    Artwork(url: url)
                } else {
                    WebIcon(name: .musical_notes, size: 18)
                        .foregroundStyle(Theme.dim)
                }
            }
            .frame(width: 48, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(playlist.title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text(playlist.count > 0 ? "\(playlist.count) songs" : "Playlist")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.dim)
            }
            Spacer(minLength: 8)

            if imported.contains(playlist.id) {
                WebIcon(name: .checkmark, size: 14)
                    .foregroundStyle(Theme.text)
            } else if importing == playlist.id {
                EqBars(color: Theme.text, height: 11)
            } else {
                Button("Import") { Task { await importPlaylist(playlist) } }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .buttonStyle(PlainHit())
                    .disabled(importing != nil)
            }
        }
        .padding(.horizontal, 2)
        .frame(height: 66)
    }

    private func loadLists() async {
        loadingLists = true
        error = nil
        do {
            let payload = try await API.shared.ytmusicPlaylists()
            playlists = payload.available ? payload.items : []
            if !payload.available {
                error = "The connected YouTube Music account is not reachable right now."
            }
        } catch {
            self.error = error.localizedDescription
        }
        loadingLists = false
    }

    private func importPlaylist(_ playlist: YtPlaylist) async {
        importing = playlist.id
        error = nil
        defer { importing = nil }
        do {
            let payload = try await API.shared.importYtPlaylist(id: playlist.id)
            imported.insert(playlist.id)
            onImported()
            if payload.imported == 0 {
                error = "\(payload.playlist.title) was already in your library."
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// How a library moves from another service. The third-party transfer tools
/// are the ones that can authorize both sides; THEMIS then reads the public
/// destination playlist, which needs no password and no OAuth app.
struct TransferHelpView: View {
    let services: [ImportService]
    var pick: (ImportPlaylistsView.Source) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @State private var notice: String?

    private var direct: [ImportService] {
        services.filter { $0.method == "search" || $0.method == "link" || $0.method == "account" }
    }

    private var guides: [ImportService] {
        services.filter { $0.method == "guide" }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Three steps, no password sharing")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(Theme.text)
                        Text("THEMIS does not ask you to sign in to another music service. Use a transfer tool to move the playlist to a public one, then import that link.")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.dim)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    VStack(spacing: 10) {
                        step(1, "Connect your old service",
                             "Open Soundiiz or TuneMyMusic and sign in to the service you are leaving. Those tools talk to the service directly.")
                        step(2, "Send the playlist somewhere public",
                             "Transfer it to Spotify, Apple Music or Deezer and make the playlist public. This is the copy THEMIS can read.")
                        step(3, "Bring the link to THEMIS",
                             "Copy the public playlist link and paste it here, or search for it on Deezer. Every song is matched to a playable recording.")
                    }

                    if !direct.isEmpty {
                        section("Import directly")
                        VStack(spacing: 0) {
                            ForEach(direct) { service in
                                Button {
                                    if let source = source(for: service) { pick(source) }
                                } label: {
                                    HStack(spacing: 12) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(service.name)
                                                .font(.system(size: 14.5, weight: .medium))
                                                .foregroundStyle(Theme.text)
                                            Text(service.detail)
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
                                if service.id != direct.last?.id {
                                    Rectangle().fill(Theme.hairline).frame(height: 1)
                                        .padding(.leading, 14)
                                }
                            }
                        }
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                    }

                    if !guides.isEmpty {
                        section("Transfer tools")
                        VStack(spacing: 0) {
                            ForEach(guides) { service in
                                Button {
                                    if let url = service.guideUrl {
                                        UIPasteboard.general.string = url
                                        notice = "\(service.name) link copied. Open it in your browser."
                                    }
                                } label: {
                                    HStack(spacing: 12) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(service.name)
                                                .font(.system(size: 14.5, weight: .medium))
                                                .foregroundStyle(Theme.text)
                                            Text("\(service.detail) · copy link")
                                                .font(.system(size: 12))
                                                .foregroundStyle(Theme.dim)
                                                .lineLimit(2)
                                        }
                                        Spacer(minLength: 8)
                                        WebIcon(name: .link, size: 13)
                                            .foregroundStyle(Theme.dim)
                                    }
                                    .padding(.horizontal, 14)
                                    .frame(minHeight: 58)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(PlainHit())
                                if service.id != guides.last?.id {
                                    Rectangle().fill(Theme.hairline).frame(height: 1)
                                        .padding(.leading, 14)
                                }
                            }
                        }
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                    }

                    if let notice {
                        InAppNotice(text: notice)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
            }
            .screenBackground()
            .navigationTitle("Transfer music")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.text)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func section(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 10.5, weight: .semibold))
            .tracking(1.2)
            .foregroundStyle(Theme.dim)
    }

    private func step(_ number: Int, _ title: String, _ body: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(Theme.bg)
                .frame(width: 24, height: 24)
                .background(Color.white, in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(body)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    private func source(for service: ImportService) -> ImportPlaylistsView.Source? {
        switch service.id {
        case "deezer": return .deezer
        case "spotify": return .spotify
        case "apple": return .apple
        case "youtube": return .youtube
        default: return nil
        }
    }
}
