import SwiftUI
import UIKit

/// The palette the web player already uses: near-black ground, one white
/// accent, a dim grey for secondary text. No second accent colour anywhere.
/// One short confirmation, shown above the tab bar after the sheet
/// that started it has closed (Spotify's "Added to playlist" / "Downloaded").
@MainActor
@Observable
final class ToastCenter {
    static let shared = ToastCenter()
    var message: String?
    var icon: WebIconName?
    private var task: Task<Void, Never>?
    private init() {}
    func show(_ text: String, icon: WebIconName? = nil) {
        task?.cancel()
        message = text
        // An icon makes it read as iOS, not Android: a bare dark pill
        // with text is the Material toast. Infer one when the caller
        // did not pass one.
        if let icon {
            self.icon = icon
        } else if text.hasPrefix("Downloaded") {
            self.icon = .checkmark_circle
        } else if text.hasPrefix("Downloading") {
            self.icon = .download_outline
        } else if text.contains("queue") {
            self.icon = .list
        } else {
            self.icon = .checkmark
        }
        task = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled { message = nil; self.icon = nil }
        }
    }
}

enum Theme {
    static var glass: Bool { Appearance.shared.mode == .glass }

    static var bg: Color { Color(red: 0x0D / 255, green: 0x0D / 255, blue: 0x0F / 255) }
    static var surface: Color {
        glass ? Color.white.opacity(0.07)
              : Color(red: 0x16 / 255, green: 0x16 / 255, blue: 0x1A / 255)
    }
    static var surfaceHi: Color {
        glass ? Color.white.opacity(0.12)
              : Color(red: 0x1F / 255, green: 0x1F / 255, blue: 0x24 / 255)
    }
    static let accent = Color(red: 0xF5 / 255, green: 0xF5 / 255, blue: 0xF7 / 255)
    static let text = Color(red: 0xF4 / 255, green: 0xF4 / 255, blue: 0xF6 / 255)
    static let dim = Color(red: 0x8A / 255, green: 0x8A / 255, blue: 0x93 / 255)
    static var hairline: Color { Color.white.opacity(glass ? 0.08 : 0.07) }

    /// Web liquid glass: --glass rgba(24,24,27,.62), --glass-line
    /// rgba(255,255,255,.08), backdrop blur(24px) saturate(180%). SwiftUI
    /// has no saturate filter, so the material carries the blur and this
    /// tint carries the colour.
    static var glassTint: Color { Color(red: 0x18 / 255, green: 0x18 / 255, blue: 0x1B / 255).opacity(0.62) }
    static var glassLine: Color { Color.white.opacity(0.08) }

    static var radius: CGFloat { glass ? 16 : 10 }
    static var cardRadius: CGFloat { glass ? 18 : 12 }
}

/// Drop the keyboard from anywhere, including non-View code
/// (ActionCenter). Other apps drop the keyboard when you tap anywhere
/// else on the screen; the search field is global, so this has to
/// work from any tab, not just from the view that owns the field.
func hideKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

extension View {

    /// One shared treatment for every control disc/pill (top buttons,
    /// 1x pill, videocam badge) -- the 1.17do glass fix. The old
    /// liquidGlass is a fixed white 0.18 fill under clear glass, so on
    /// light art the disc went near-white with a white glyph on top.
    /// controlGlass puts a translucent dark fill underneath instead,
    /// so the glyph reads on light AND dark art; the clear-glass layer
    /// still applies when Glass is ON, so it reads as glass, not as a
    /// solid disc.
    @ViewBuilder
    func controlGlass<S: Shape>(_ shape: S) -> some View {
        Group {
            if #available(iOS 26.0, *), Theme.glass {
                self
                    .background(shape.fill(Color.black.opacity(0.45)))
                    .glassEffect(.clear, in: shape)
            } else {
                self
                    .background(shape.fill(Color.black.opacity(0.45)))
            }
        }
        .overlay(shape.stroke(Color.white.opacity(0.25), lineWidth: 1))
    }

    /// Real iOS 26 Liquid Glass. The old "glass mode" was just a dark
    /// translucent fill on a dark background, which is why it looked
    /// identical to classic — no refraction, no specular edge, only a
    /// hairline and a rounder corner. On iOS 26 in glass mode this uses
    /// the system's glass material, so glass finally reads as glass.
    /// On older iOS, or in classic mode, it falls back to the material
    /// + tint + hairline that was already there (glass) or the flat
    /// surface (classic).
    @ViewBuilder
    func liquidGlass<S: Shape>(_ shape: S) -> some View {
        Group {
            if #available(iOS 26.0, *), Theme.glass {
                // Clear native Liquid Glass with a white body underneath:
                // 1.17dd's 0.08 fill still read as too glossy and too
                // see-through. The 0.18 fill gives the glass real
                // substance -- frosted, not shiny -- without blur
                // (.regular / .ultraThinMaterial stay out; the user
                // still wants clear glass, just not a bare window).
                self
                    .background(shape.fill(Color.white.opacity(0.18)))
                    .glassEffect(.clear, in: shape)
            } else if Theme.glass {
                // No glassEffect here (older iOS): no material at all,
                // just a white fill and the hairline, so the surface
                // reads frosted instead of see-through.
                self
                    .background(shape.fill(Color.white.opacity(0.18)))
                    .overlay(shape.stroke(Theme.glassLine, lineWidth: 1))
            } else {
                self
                    .background(shape.fill(Theme.surface))
                    .overlay(shape.stroke(Theme.hairline, lineWidth: 1))
            }
        }
        // Prism Warp is only a near-invisible top wash on the lens
        // now: the white edge stroke is gone (1.17dd, the user could
        // still see the white line). No painted overlay on top -- an
        // overlay both fakes the effect and eats touches (it covered
        // the tab bar, so Home/Discover/Search/Library/You stopped
        // tapping). The glass is clear; the system does the prism.
    }

    /// Dimmer glass for the bottom bars only (1.17dp, retuned dt/150):
    /// the mini player and the tab bar sit over content, and the clear
    /// glass (ds) left their text washed out — too glossy, too
    /// see-through. The full player uses controlGlass and is untouched.
    /// (dt/150) Dark translucent fill (black 0.5) under clear glass:
    /// dimmed glass, readable text. Not a solid black pill (the dj black
    /// pill was rejected) and not clear glass (the ds clear glass was
    /// rejected). Same dark treatment on older iOS / classic mode.
    @ViewBuilder
    func barGlass<S: Shape>(_ shape: S) -> some View {
        Group {
            if #available(iOS 26.0, *), Theme.glass {
                self
                    .background(shape.fill(Color.black.opacity(0.5)))
                    .glassEffect(.clear, in: shape)
            } else if Theme.glass {
                self
                    .background(shape.fill(Color.black.opacity(0.5)))
                    .overlay(shape.stroke(Theme.glassLine, lineWidth: 1))
            } else {
                self
                    .background(shape.fill(Theme.surface))
                    .overlay(shape.stroke(Theme.hairline, lineWidth: 1))
            }
        }
    }

    func screenBackground() -> some View {
        background(
            ZStack {
                Theme.bg
                if Theme.glass {
                    // A soft top wash is what makes the translucent panels
                    // read as glass instead of flat grey. Kept faint
                    // (0.04): the wash itself is part of the gloss the
                    // user is pushing back on.
                    RadialGradient(colors: [Color.white.opacity(0.04), .clear],
                                   center: .top, startRadius: 10, endRadius: 620)
                }
            }
            .ignoresSafeArea()
        )
    }
}

/// Row of a horizontally scrolling shelf.
struct TrackCard: View {
    let track: Track
    var width: CGFloat = 148
    var onPlay: () -> Void

    var body: some View {
        Button(action: onPlay) {
            VStack(alignment: .leading, spacing: 8) {
                Artwork(url: track.artURL(size: 640), fallbacks: track.artFallbacks)
                    .frame(width: width, height: width)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                Text(track.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text(track.artist)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.dim)
                    .lineLimit(1)
            }
            .frame(width: width, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainHit())
        .trackMenu(track)
        .onAppear { API.shared.warm(track) }
    }
}

/// Track row used in queues, search results and playlists. Tapping plays; the
/// trailing ellipsis and a long press both open the same actions the web
/// player offers, so a song never has to be opened full-screen to be queued,
/// liked or downloaded.
/// The long-press song menu, shared by every track row and card in
/// the app (1.17dr). TrackRow had the only copy; Downloads,
/// SmartPlaylist, PlaylistRow, ArtistRow, TrackCard, the
/// recently-played cards, Profile history / top tracks and the
/// queue all had none, so a track could only be queued, liked or
/// downloaded from some screens. One menu everywhere: a native
/// context menu, not a custom onLongPressGesture -- the system
/// handles it, so it fires reliably even in a ScrollView and feels
/// like every other app.
struct TrackMenuModifier: ViewModifier {
    let track: Track
    @State private var downloads = DownloadStore.shared
    @State private var library = LibraryState.shared
    @State private var connectivity = Connectivity.shared
    @StateObject private var share = ShareCenter.shared

    func body(content: Content) -> some View {
        content.contextMenu {
            Button {
                Player.shared.playNext(track)
                ToastCenter.shared.show("Playing next.")
            } label: { Label("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") }
            Button {
                Player.shared.addToQueue(track)
                ToastCenter.shared.show("Added to queue.")
            } label: { Label("Add to queue", systemImage: "plus") }
            Button {
                Task { await library.toggleLike(track) }
            } label: {
                Label(library.isLiked(track) ? "Remove from Liked Songs" : "Like",
                      systemImage: library.isLiked(track) ? "heart.fill" : "heart")
            }
            Button {
                downloads.download(track)
                ToastCenter.shared.show("Downloading…")
            } label: { Label("Download", systemImage: "arrow.down") }
                .disabled(connectivity.isOffline)
            Button {
                share.shareArtwork(track: track)
            } label: { Label("Share artwork", systemImage: "photo") }
            Button {
                share.shareLyrics(track: track)
            } label: { Label("Share lyrics", systemImage: "doc.text") }
            Button {
                ActionCenter.shared.openArtist(track.artist)
            } label: { Label("Go to artist", systemImage: "person") }
            Button {
                ActionCenter.shared.present(track)
            } label: { Label("More…", systemImage: "ellipsis") }
        }
    }
}

extension View {
    /// Long-press a track anywhere to open its menu (the same menu
    /// TrackRow has always shown).
    func trackMenu(_ track: Track) -> some View {
        modifier(TrackMenuModifier(track: track))
    }
}

struct TrackRow: View {
    let track: Track
    var playing: Bool = false
    /// Search rows show only the heart and the '...' -- no duration.
    var showDuration: Bool = true
    var onPlay: () -> Void
    @State private var downloads = DownloadStore.shared
    @State private var library = LibraryState.shared
    @State private var connectivity = Connectivity.shared
    @StateObject private var share = ShareCenter.shared
    /// How far the row has been dragged right (swipe to queue). The row
    /// slides with the finger and a Queue pill fades in, so the swipe
    /// feels like it does something instead of firing silently.
    @State private var dragX: CGFloat = 0
    /// Set the moment a rightward swipe is recognised, before the
    /// finger lifts: the row slides with the finger, so at lift the
    /// touch is still inside the play Button and the Button fires --
    /// the swiped song started playing instead of queueing. The
    /// Button action consumes this flag and does nothing.
    @State private var swipeQueued = false

    /// The mod labels a row "Single" when the release is named after the
    /// song itself, and "Song" otherwise.
    private var kindLabel: String {
        if let album = track.album, !album.isEmpty,
           album.lowercased() == track.title.lowercased() {
            return "Single"
        }
        return "Song"
    }

    var body: some View {
        HStack(spacing: 6) {
            Button {
                // A swipe-to-queue must never fall through to play:
                // the row slides with the finger, so at lift the touch
                // is still inside this Button. The gesture sets
                // swipeQueued mid-drag; consume it here and stay put.
                if swipeQueued {
                    swipeQueued = false
                    return
                }
                onPlay()
            } label: {
                HStack(spacing: 12) {
                    Artwork(url: track.artURL(size: 240), fallbacks: track.artFallbacks)
                        .frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(alignment: .bottomTrailing) {
                            if downloads.isDownloaded(track.videoId) {
                                WebIcon(name: .download_outline, size: 12)
                                    .foregroundStyle(Theme.text)
                                    .background(Circle().fill(Theme.bg).padding(-1))
                                    .offset(x: 3, y: 3)
                            }
                        }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.title)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(playing ? Theme.accent : Theme.text)
                            .lineLimit(1)
                        Text("\(kindLabel) • \(track.artist)")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.dim)
                            .lineLimit(1)
                    }
                }
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainHit())

            Spacer(minLength: 8)

            // Trailing controls on one line: heart, duration, more.
            HStack(spacing: 10) {
                Button {
                    Task { await library.toggleLike(track) }
                } label: {
                    Image(systemName: library.isLiked(track) ? "heart.fill" : "heart")
                        .font(.system(size: 20))
                        .foregroundStyle(library.isLiked(track) ? Color.white : Color.white.opacity(0.55))
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PlainHit())
                .accessibilityLabel(library.isLiked(track) ? "In Liked Songs" : "Add to Liked Songs")

                if playing {
                    EqBars(color: Theme.accent)
                        .frame(width: 34, alignment: .center)
                } else if showDuration {
                    Text(track.durationMs.flatMap { $0 > 0 ? Self.clock(Double($0) / 1000) : nil } ?? "")
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(Theme.dim)
                        .frame(minWidth: 34, alignment: .trailing)
                }

                Button {
                    ActionCenter.shared.present(track)
                } label: {
                    WebIcon(name: .ellipsis_horizontal, size: 20)
                        .foregroundStyle(Theme.dim)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScale())
                .accessibilityLabel("More options")
            }
        }
        // The whole row -- art, name, the empty middle, the heart and
        // the '...' -- answers a press-and-hold. Without a content
        // shape the Spacer and the gaps between the trailing buttons
        // were not hittable, so the menu only opened on the art-to-name
        // stretch and nowhere else on the line.
        .contentShape(Rectangle())
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                Player.shared.addToQueue(track)
                ToastCenter.shared.show("Added to queue.")
            } label: {
                Label("Queue", systemImage: "text.line.first.and.arrowtriangle.forward")
            }
            .tint(Theme.accent)
        }
        // Long-press the row for the song menu -- the shared
        // .trackMenu (same menu on every track row/card in the app).
        .trackMenu(track)
        // Swipe right to add to queue. swipeActions only fires inside
        // a List, and every screen here is a ScrollView, so the swipe
        // has to be a gesture: simultaneous with the ScrollView so
        // vertical scrolling is untouched. The row slides with the
        // finger and a Queue pill fades in; past 80pt it queues and
        // snaps back.
        .offset(x: dragX)
        .overlay(alignment: .leading) {
            if dragX > 12 {
                HStack(spacing: 5) {
                    Image(systemName: "text.line.first.and.arrowtriangle.forward")
                    Text("Queue")
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Theme.surfaceHi, in: Capsule())
                .opacity(min(1, dragX / 60))
                .offset(x: -dragX + 8)
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onChanged { value in
                    // Only a rightward, mostly horizontal drag moves the row.
                    if value.translation.width > 0,
                       abs(value.translation.height) < 50 {
                        dragX = min(110, value.translation.width)
                        // The swipe is recognised mid-drag, before the
                        // finger lifts -- the Button guard needs the
                        // flag set by then, not only at onEnded.
                        if value.translation.width > 24 { swipeQueued = true }
                    }
                }
                .onEnded { value in
                    if value.translation.width > 80,
                       abs(value.translation.height) < 50 {
                        Player.shared.addToQueue(track)
                        ToastCenter.shared.show("Added to queue.")
                    }
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { dragX = 0 }
                    // The Button action consumes swipeQueued when it
                    // fires; if it never fires (lift outside the
                    // button), clear it shortly after so the next tap
                    // still plays.
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 400_000_000)
                        swipeQueued = false
                    }
                }
        )
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button {
                // A track with no video id used to do nothing at all
                // (the guard returned silently), so Copy felt broken
                // half the time. Fall back to a YouTube Music search
                // for the song, and always confirm with a toast.
                if let videoId = track.videoId {
                    UIPasteboard.general.string = "https://www.youtube.com/watch?v=\(videoId)"
                } else {
                    let q = "\(track.title) \(track.artist)".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                    UIPasteboard.general.string = "https://music.youtube.com/search?q=\(q)"
                }
                ToastCenter.shared.show("Link copied.")
            } label: {
                Label("Copy link", systemImage: "link")
            }
            .tint(Theme.accent)
        }
        .onAppear { API.shared.warm(track) }
    }

    // MARK: - Genre art

    /// A genre tile's cover that rotates through the genre's art every few
    /// seconds, so the browse grid does not show one image forever.
    struct GenreTileArt: View {
        let item: GenreBrowseItem
        @State private var idx = 0

        private var urls: [String] {
            item.covers.isEmpty ? [item.cover].compactMap { $0 } : item.covers
        }

        var body: some View {
            ZStack {
                if let url = urls.isEmpty ? nil : urls[idx % urls.count],
                   let u = URL(string: url) {
                    AsyncImage(url: u) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        } else {
                            RoundedRectangle(cornerRadius: 8).fill(Theme.surfaceHi)
                        }
                    }
                    .id(idx)
                    .transition(.opacity)
                } else {
                    RoundedRectangle(cornerRadius: 8).fill(Theme.surfaceHi)
                }
            }
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .task {
                guard urls.count > 1 else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 6_000_000_000)
                    withAnimation(.easeInOut(duration: 0.6)) { idx += 1 }
                }
            }
        }
    }

    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
