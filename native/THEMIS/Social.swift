import SwiftUI
import UIKit
import PhotosUI

/// A code that arrived through a themis:// link, wrapped for `.sheet(item:)`.
struct SocialCode: Identifiable {
    let value: String
    var id: String { value }
}

/// The built-in covers shipped with the app. They are drawn, not fetched, so
/// a playlist has a real cover the moment it is created and no upload is
/// required. Uploaded art still wins when the listener chooses it.
enum CoverPreset: String, CaseIterable, Identifiable {
    case sunset, ocean, bloom, ember, midnight, citrus, candy, mono

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sunset: return "Sunset"
        case .ocean: return "Ocean"
        case .bloom: return "Bloom"
        case .ember: return "Ember"
        case .midnight: return "Midnight"
        case .citrus: return "Citrus"
        case .candy: return "Candy"
        case .mono: return "Mono"
        }
    }

    var colors: [Color] {
        switch self {
        case .sunset:
            return [Color(red: 0.98, green: 0.56, blue: 0.31),
                    Color(red: 0.64, green: 0.20, blue: 0.42)]
        case .ocean:
            return [Color(red: 0.15, green: 0.52, blue: 0.66),
                    Color(red: 0.05, green: 0.14, blue: 0.30)]
        case .bloom:
            return [Color(red: 0.85, green: 0.44, blue: 0.68),
                    Color(red: 0.36, green: 0.16, blue: 0.48)]
        case .ember:
            return [Color(red: 0.76, green: 0.22, blue: 0.16),
                    Color(red: 0.16, green: 0.09, blue: 0.10)]
        case .midnight:
            return [Color(red: 0.20, green: 0.24, blue: 0.38),
                    Color(red: 0.04, green: 0.05, blue: 0.10)]
        case .citrus:
            return [Color(red: 0.88, green: 0.78, blue: 0.22),
                    Color(red: 0.22, green: 0.42, blue: 0.18)]
        case .candy:
            return [Color(red: 0.42, green: 0.63, blue: 0.96),
                    Color(red: 0.75, green: 0.42, blue: 0.87)]
        case .mono:
            return [Color(red: 0.52, green: 0.52, blue: 0.56),
                    Color(red: 0.09, green: 0.09, blue: 0.11)]
        }
    }

    var symbol: WebIconName {
        switch self {
        case .sunset: return .sunny
        case .ocean: return .water
        case .bloom: return .image_outline
        case .ember: return .flame
        case .midnight: return .moon
        case .citrus: return .leaf
        case .candy: return .sparkles_outline
        case .mono: return .browsers_outline
        }
    }

    var gradient: LinearGradient {
        LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// One playlist cover, whether it is built in, uploaded or the first track's
/// art. Every surface that draws a playlist uses this so they agree.
struct PlaylistArt: View {
    let cover: String?
    let preset: String?
    var symbol: WebIconName = .musical_notes

    var body: some View {
        ZStack {
            if let value = preset, let builtIn = CoverPreset(rawValue: value) {
                builtIn.gradient
                WebIcon(name: builtIn.symbol, size: 30)
                    .foregroundStyle(Color.white.opacity(0.82))
                    .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
            } else if let url = API.mediaURL(cover) {
                Artwork(url: url)
            } else {
                Theme.surfaceHi
                WebIcon(name: symbol, size: 26)
                    .foregroundStyle(Theme.dim)
            }
        }
        .clipped()
    }
}

/// Small in-app confirmation line. The app never raises a system alert.
struct InAppNotice: View {
    let text: String
    var good: Bool = true

    var body: some View {
        HStack(spacing: 8) {
            WebIcon(name: good ? .checkmark_circle : .warning, size: 13)
            Text(text)
                .font(.system(size: 12.5))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(good ? Theme.text : Theme.dim)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
}

/// Compare libraries with a friend. A code (and a themis:// link) is all that
/// is shared; the server returns only the artists and songs both sides keep.
struct TasteMatchView: View {
    var initialCode: String? = nil
    var onLibraryChanged: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var link: TasteLinkPayload?
    @State private var match: TasteMatch?
    @State private var codeInput = ""
    @State private var busy = false
    @State private var notice: String?
    @State private var noticeGood = true

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    intro

                    if let match {
                        result(match)
                    }

                    codeCard
                    joinCard
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }
            .screenBackground()
            .navigationTitle("Taste match")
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
        .task {
            // Always load the viewer's own code, even when the screen opened
            // from a friend's link, so they can send one back.
            await loadLink()
            if let initialCode, !initialCode.isEmpty {
                codeInput = initialCode
                await compare(initialCode)
            }
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Find your overlap")
                .font(.system(size: 25, weight: .bold))
                .foregroundStyle(Theme.text)
            Text("Send a friend your code. When they open it in THEMIS, you both see the artists and songs you have in common — nothing else from either library.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var codeCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Your code")
            if let link {
                HStack(spacing: 12) {
                    Text(link.code)
                        .font(.system(size: 21, weight: .semibold, design: .monospaced))
                        .tracking(3)
                        .foregroundStyle(Theme.text)
                    Spacer()
                    Button {
                        UIPasteboard.general.string = link.url
                        flash("Link copied. Send it to a friend.", good: true)
                    } label: {
                        HStack(spacing: 6) {
                            WebIcon(name: .copy_outline, size: 12)
                            Text("Copy link")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .foregroundStyle(Theme.text)
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .background(Theme.surfaceHi, in: Capsule())
                    }
                    .buttonStyle(PlainHit())
                }
                Text(link.url)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Theme.dim)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                HStack(spacing: 10) {
                    EqBars(color: Theme.text, height: 11)
                    Text("Making your code…")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.dim)
                }
            }
            if let notice {
                InAppNotice(text: notice, good: noticeGood)
            }
        }
        .padding(16)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }

    private var joinCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Use a friend's code")
            HStack(spacing: 10) {
                TextField("Code", text: $codeInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(size: 16, design: .monospaced))
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 14)
                    .frame(height: 46)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                            .stroke(Theme.hairline, lineWidth: 1)
                    )
                    .submitLabel(.go)
                    .onSubmit { Task { await compare(codeInput) } }
                Button {
                    Task { await compare(codeInput) }
                } label: {
                    ZStack {
                        RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                            .fill(Theme.accent)
                        if busy {
                            EqBars(color: Theme.bg, height: 10)
                        } else {
                            Text("Compare")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Theme.bg)
                        }
                    }
                    .frame(width: 100, height: 46)
                }
                .buttonStyle(PlainHit())
                .disabled(busy || codeInput.trimmingCharacters(in: .whitespaces).isEmpty)
                .opacity(codeInput.trimmingCharacters(in: .whitespaces).isEmpty ? 0.45 : 1)
            }
        }
    }

    private func result(_ match: TasteMatch) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 18) {
                ZStack {
                    Circle()
                        .stroke(Color.white.opacity(0.13), lineWidth: 9)
                    Circle()
                        .trim(from: 0, to: CGFloat(match.score ?? 0) / 100)
                        .stroke(Color.white, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    VStack(spacing: 1) {
                        Text(match.sameUser ? "YOUR" : "\(match.score ?? 0)%")
                            .font(.system(size: match.sameUser ? 18 : 27, weight: .bold))
                            .foregroundStyle(Theme.text)
                        Text(match.sameUser ? "LINK" : "MATCH")
                            .font(.system(size: 9, weight: .semibold))
                            .tracking(1.1)
                            .foregroundStyle(Theme.dim)
                    }
                }
                .frame(width: 104, height: 104)

                VStack(alignment: .leading, spacing: 4) {
                    Text(match.label)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text(match.sameUser
                         ? "This is your own link. Send it to a friend to compare."
                         : "with \(match.with)")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                    if !match.sameUser {
                        Text("\(match.sharedArtistCount) artists · \(match.sharedTrackCount) songs in common")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.dim)
                    }
                }
                Spacer(minLength: 0)
            }

            if !match.sharedArtists.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    sectionTitle("Artists you both keep")
                    FlowText(items: match.sharedArtists)
                }
            }

            if !match.sharedTracks.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    sectionTitle("Shared songs")
                    ForEach(match.sharedTracks) { track in
                        HStack(spacing: 10) {
                            Artwork(url: track.artURL(size: 240))
                                .frame(width: 38, height: 38)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(track.title)
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(Theme.text)
                                    .lineLimit(1)
                                Text(track.artist)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Theme.dim)
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 10.5, weight: .semibold))
            .tracking(1.2)
            .foregroundStyle(Theme.dim)
    }

    private func loadLink() async {
        do {
            link = try await API.shared.tasteLink()
        } catch {
            flash(error.localizedDescription, good: false)
        }
    }

    private func compare(_ raw: String) async {
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty, !busy else { return }
        busy = true
        notice = nil
        defer { busy = false }
        do {
            let found = try await API.shared.tasteMatch(code: code)
            withAnimation(.easeOut(duration: 0.25)) { match = found }
            if found.sameUser {
                flash("Share this code with a friend — then open their code here.", good: true)
            }
        } catch {
            flash(error.localizedDescription, good: false)
        }
    }

    private func flash(_ text: String, good: Bool) {
        withAnimation(.easeOut(duration: 0.18)) {
            notice = text
            noticeGood = good
        }
    }
}

/// Small wrapping chip row for shared artists.
private struct FlowText: View {
    let items: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(stride(from: 0, to: items.count, by: 2).map { $0 }, id: \.self) { index in
                HStack(spacing: 8) {
                    ForEach(Array(items[index..<min(index + 2, items.count)]), id: \.self) { name in
                        Text(name)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                            .padding(.horizontal, 11)
                            .frame(height: 30)
                            .background(Theme.surfaceHi, in: Capsule())
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }
}

/// Enter someone's invite code, see which playlist it is, then join.
struct CollabJoinView: View {
    var initialCode: String? = nil
    var onJoined: (PlaylistSummary) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var preview: CollabPreview?
    @State private var busy = false
    @State private var notice: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("A collaborative playlist lets everyone you invite add songs to the same list. Paste the code a friend sent you.")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 10) {
                        TextField("Invite code", text: $code)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.system(size: 16, design: .monospaced))
                            .foregroundStyle(Theme.text)
                            .padding(.horizontal, 14)
                            .frame(height: 46)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                                    .stroke(Theme.hairline, lineWidth: 1)
                            )
                            .submitLabel(.go)
                            .onSubmit { Task { await look() } }
                        Button {
                            Task { await look() }
                        } label: {
                            ZStack {
                                RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                                    .fill(Theme.surfaceHi)
                                if busy {
                                    EqBars(color: Theme.text, height: 10)
                                } else {
                                    Text("Find")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(Theme.text)
                                }
                            }
                            .frame(width: 82, height: 46)
                        }
                        .buttonStyle(PlainHit())
                        .disabled(busy || code.trimmingCharacters(in: .whitespaces).isEmpty)
                    }

                    if let preview {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(preview.name)
                                .font(.system(size: 19, weight: .semibold))
                                .foregroundStyle(Theme.text)
                            Text("\(preview.count) songs · by \(preview.curator)")
                                .font(.system(size: 12.5))
                                .foregroundStyle(Theme.dim)
                            if preview.joined {
                                Text("Already in this playlist")
                                    .font(.system(size: 13))
                                    .foregroundStyle(Theme.dim)
                            } else {
                                Button {
                                    Task { await join() }
                                } label: {
                                    Text("Join playlist")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(Theme.bg)
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 44)
                                        .background(Theme.accent, in: Capsule())
                                }
                                .buttonStyle(PlainHit())
                                .disabled(busy)
                            }
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
                    }

                    if let notice {
                        InAppNotice(text: notice, good: false)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
            }
            .screenBackground()
            .navigationTitle("Join a playlist")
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
        .task {
            if let initialCode, !initialCode.isEmpty {
                code = initialCode
                await look()
            }
        }
    }

    private func look() async {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !busy else { return }
        busy = true
        notice = nil
        defer { busy = false }
        do {
            preview = try await API.shared.collabPreview(code: trimmed)
        } catch {
            preview = nil
            notice = error.localizedDescription
        }
    }

    private func join() async {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        busy = true
        defer { busy = false }
        do {
            let playlist = try await API.shared.joinCollab(code: trimmed)
            onJoined(playlist)
            dismiss()
        } catch {
            notice = error.localizedDescription
        }
    }
}

/// Pick an artist and let the server build a playlist from their catalogue.
struct ArtistMixView: View {
    var initialArtist: String = ""
    var onCreated: (PlaylistSummary) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @State private var artist = ""
    @State private var busy = false
    @State private var notice: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Name an artist and THEMIS builds a playlist from their catalogue — the songs are matched to playable recordings and saved straight into your library.")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)

                    TextField("Artist name", text: $artist)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Theme.text)
                        .padding(.horizontal, 14)
                        .frame(height: 50)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                                .stroke(Theme.hairline, lineWidth: 1)
                        )
                        .submitLabel(.go)
                        .onSubmit { Task { await create() } }

                    Button {
                        Task { await create() }
                    } label: {
                        ZStack {
                            RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                                .fill(Theme.accent)
                            if busy {
                                EqBars(color: Theme.bg, height: 10)
                            } else {
                                Text("Make playlist")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(Theme.bg)
                            }
                        }
                        .frame(height: 48)
                    }
                    .buttonStyle(PlainHit())
                    .disabled(!canCreate || busy)
                    .opacity(canCreate ? 1 : 0.45)

                    if let notice {
                        InAppNotice(text: notice, good: false)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
            }
            .screenBackground()
            .navigationTitle("Playlist from an artist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close") { dismiss() }
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.text)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { if artist.isEmpty { artist = initialArtist } }
    }

    private var canCreate: Bool {
        !artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func create() async {
        let name = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !busy else { return }
        busy = true
        notice = nil
        defer { busy = false }
        do {
            let playlist = try await API.shared.playlistFromArtist(name)
            onCreated(playlist)
            dismiss()
        } catch {
            notice = error.localizedDescription
        }
    }
}

/// Choose built-in art or upload a square photo. No system alert is used; the
/// result is confirmed inline.
struct CoverPickerView: View {
    let playlistId: String
    let currentPreset: String?
    var onSaved: (PlaylistSummary) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var notice: String?
    @State private var noticeGood = true
    @State private var photo: PhotosPickerItem?
    @State private var usingPhoto = false

    private let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10),
                           GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    sectionTitle("Built-in covers")
                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(CoverPreset.allCases) { preset in
                            Button {
                                Task { await choose(preset) }
                            } label: {
                                ZStack(alignment: .topTrailing) {
                                    preset.gradient
                                        .aspectRatio(1, contentMode: .fit)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    if currentPreset == preset.rawValue {
                                        WebIcon(name: .checkmark_circle, size: 16)
                                            .foregroundStyle(.white)
                                            .shadow(radius: 4)
                                            .padding(6)
                                    }
                                }
                            }
                            .buttonStyle(PlainHit())
                            .disabled(busy)
                            .accessibilityLabel(preset.title)
                        }
                    }

                    sectionTitle("Your photo")
                    HStack(spacing: 10) {
                        PhotosPicker(selection: $photo, matching: .images) {
                            HStack(spacing: 7) {
                                WebIcon(name: .image_outline, size: 13)
                                Text("Choose photo")
                                    .font(.system(size: 14, weight: .semibold))
                            }
                            .foregroundStyle(Theme.text)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(Theme.surfaceHi, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                        }
                        .disabled(busy)

                        Button {
                            Task { await clear() }
                        } label: {
                            Text("First song's art")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.text)
                                .frame(maxWidth: .infinity)
                                .frame(height: 46)
                                .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
                        }
                        .buttonStyle(PlainHit())
                        .disabled(busy)
                    }

                    if usingPhoto {
                        HStack(spacing: 10) {
                            EqBars(color: Theme.text, height: 11)
                            Text("Uploading photo…")
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.dim)
                        }
                    }
                    if let notice {
                        InAppNotice(text: notice, good: noticeGood)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
            }
            .screenBackground()
            .navigationTitle("Playlist cover")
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
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task { await upload(item) }
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 10.5, weight: .semibold))
            .tracking(1.2)
            .foregroundStyle(Theme.dim)
    }

    private func choose(_ preset: CoverPreset) async {
        guard !busy else { return }
        busy = true
        notice = nil
        defer { busy = false }
        do {
            let summary = try await API.shared.setCoverPreset(playlistId: playlistId, preset: preset.rawValue)
            onSaved(summary)
            flash("Cover set to \(preset.title).", good: true)
        } catch {
            flash(error.localizedDescription, good: false)
        }
    }

    private func upload(_ item: PhotosPickerItem) async {
        guard !busy else { return }
        busy = true
        usingPhoto = true
        notice = nil
        defer { busy = false; usingPhoto = false; photo = nil }
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: data),
                  let jpeg = image.jpegData(compressionQuality: 0.86) else {
                flash("That photo could not be read.", good: false)
                return
            }
            let summary = try await API.shared.uploadCover(playlistId: playlistId, image: jpeg)
            onSaved(summary)
            flash("Cover photo saved.", good: true)
        } catch {
            flash(error.localizedDescription, good: false)
        }
    }

    private func clear() async {
        guard !busy else { return }
        busy = true
        notice = nil
        defer { busy = false }
        do {
            let summary = try await API.shared.clearCover(playlistId: playlistId)
            onSaved(summary)
            flash("Using the first song's art.", good: true)
        } catch {
            flash(error.localizedDescription, good: false)
        }
    }

    private func flash(_ text: String, good: Bool) {
        withAnimation(.easeOut(duration: 0.18)) {
            notice = text
            noticeGood = good
        }
    }
}

/// Sheet that shows a playlist's invite code and lets the owner turn sharing
/// on. Copying is confirmed in-app.
struct CollabInviteView: View {
    let playlistId: String
    let playlistName: String
    var existingCode: String?
    var onCode: (String) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @State private var code: String?
    @State private var busy = false
    @State private var notice: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Anyone with this code can add songs to \(playlistName). Your other playlists stay private.")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)

                    if let code {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("INVITE CODE")
                                .font(.system(size: 10.5, weight: .semibold))
                                .tracking(1.2)
                                .foregroundStyle(Theme.dim)
                            Text(code)
                                .font(.system(size: 24, weight: .semibold, design: .monospaced))
                                .tracking(3)
                                .foregroundStyle(Theme.text)
                            Button {
                                UIPasteboard.general.string = "https://162-35-186-116.sslip.io/collab?c=\(code)"
                                notice = "Invite copied. Send it to a friend."
                            } label: {
                                Text("Copy invite link")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(Theme.bg)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 44)
                                    .background(Theme.accent, in: Capsule())
                            }
                            .buttonStyle(PlainHit())
                        }
                        .padding(16)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
                    } else {
                        Button {
                            Task { await enable() }
                        } label: {
                            ZStack {
                                RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                                    .fill(Theme.accent)
                                if busy {
                                    EqBars(color: Theme.bg, height: 10)
                                } else {
                                    Text("Turn on sharing")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(Theme.bg)
                                }
                            }
                            .frame(height: 48)
                        }
                        .buttonStyle(PlainHit())
                        .disabled(busy)
                    }

                    if let notice {
                        InAppNotice(text: notice, good: true)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
            }
            .screenBackground()
            .navigationTitle("Collaborate")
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
        .onAppear { if code == nil { code = existingCode } }
    }

    private func enable() async {
        busy = true
        notice = nil
        defer { busy = false }
        do {
            let invite = try await API.shared.collabInvite(playlistId: playlistId)
            code = invite.code
            onCode(invite.code)
        } catch {
            notice = error.localizedDescription
        }
    }
}
