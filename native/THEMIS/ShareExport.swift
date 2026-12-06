import SwiftUI
import UIKit
import CoreImage
import Photos
import MessageUI

/// Share / export — the two designs the user picked from Claude's seven
/// concepts (2026-11-30): Concept 3 "Ink Edition" for lyrics and Concept 7
/// "Spine" for artwork. One language: a warm paper poster, a condensed
/// Anton title, quietly spaced type, a vertical colour row on the right.
/// The colour row recolours the card in the preview only; the exported
/// PNG never carries the dots.
@MainActor
final class ShareCenter: ObservableObject {
    static let shared = ShareCenter()
    @Published var items: [Any]?
    @Published var preview: SharePreview?
    @Published var lyricsPicker: LyricsPickerData?
    @Published var busy = false
    @Published var notice: String?
    /// The colour theme each card is currently wearing. Lyrics default to
    /// Ink (Concept 3); artwork defaults to Paper (Concept 7).
    @Published var lyricsTheme: CardTheme = .ink
    @Published var artTheme: CardTheme = .paper
    /// The Wrapped card's current design (swipe the preview to change).
    @Published var wrappedDesign: WrappedDesign = .ink

    /// Plain lyrics text by video id, filled in the background when a
    /// track starts so Share lyrics opens at once instead of fetching.
    private var lyricsCache: [String: String] = [:]

    /// Fetch a track's lyrics in the background and cache them. Called
    /// when the track starts; cheap (a few KB) and makes the share picker
    /// instant. No-op when already cached.
    func prefetchLyrics(track: Track) {
        guard let videoId = track.videoId, lyricsCache[videoId] == nil else { return }
        Task {
            guard let payload = try? await API.shared.lyrics(
                videoId: videoId, title: track.title, artist: track.artist,
                durationMs: track.durationMs ?? 0),
                  payload.available,
                  let text = payload.plain?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { return }
            self.lyricsCache[videoId] = text
        }
    }

    /// The track's cover already on the device, if any. Tries the sizes
    /// the app already loads (1280 lockscreen, 768 share, 320 low-data,
    /// 240 Now Playing) and returns the first one in the image cache.
    /// Synchronous and network-free: a miss returns nil, never a download.
    func cachedArt(for track: Track) -> UIImage? {
        for size in [1280, 768, 320, 240] {
            if let url = track.artURL(size: size),
               let image = ImageStore.shared.cachedImage(for: url) {
                return image
            }
        }
        return nil
    }

    /// THEMIS peach, still used by the toast in MainTabs.
    nonisolated static var peachSwift: Color { Color(red: 1.0, green: 0.54, blue: 0.36) }

    private init() {}

    func shareArtwork(track: Track) {
        guard !busy else { return }
        // The cover is already on the device once Now Playing has shown
        // it: render from the cache and open the preview at once, with no
        // "making the card..." wait. Only a cold miss downloads.
        if let art = cachedArt(for: track),
           let card = Self.makeArtCard(track: track, art: art, theme: artTheme) {
            preview = SharePreview(image: card, text: nil, track: track, kind: .artwork, lines: [], art: art)
            ActionCenter.shared.track = nil
            return
        }
        busy = true
        Task {
            defer { busy = false }
            guard let url = track.artURL(size: 768),
                  let (data, _) = try? await URLSession.shared.data(from: url),
                  let art = UIImage(data: data) else {
                notice = "Could not load the artwork."
                return
            }
            guard let card = Self.makeArtCard(track: track, art: art, theme: artTheme) else {
                notice = "Could not make the artwork card."
                return
            }
            // The in-app preview page: the card first, then Save or Share
            // from there. The action sheet closes so the preview is the
            // thing on top.
            preview = SharePreview(image: card, text: nil, track: track, kind: .artwork, lines: [], art: art)
            ActionCenter.shared.track = nil
        }
    }

    /// Share an artist: the Spine card (cover art + name, readable on
    /// light and dark art) plus a YouTube Music artist search link,
    /// handed straight to the system share sheet. The art comes from the
    /// caller -- the artist page's already-loaded hero art -- and is
    /// only downloaded here when the cache missed.
    /// Presented directly with the shareToWhatsApp pattern (top view
    /// controller): the `items` publisher that shareFromPreview sets has
    /// no subscriber anywhere in the app, so setting it would show
    /// nothing. This presents the same UIActivityViewController the
    /// track share is documented to open.
    func shareArtist(name: String, art: UIImage?, artURL: URL?) {
        guard !busy else { return }
        if let art,
           let card = Self.makeArtistCard(artist: name, art: art, theme: artTheme) {
            presentArtistShare(card: card, name: name)
            return
        }
        busy = true
        Task {
            defer { busy = false }
            var fetched = art
            if fetched == nil, let url = artURL,
               let (data, _) = try? await URLSession.shared.data(from: url),
               let image = UIImage(data: data) {
                fetched = image
            }
            guard let card = Self.makeArtistCard(artist: name, art: fetched, theme: artTheme) else {
                notice = "Could not make the artist card."
                return
            }
            presentArtistShare(card: card, name: name)
        }
    }

    /// The artist share sheet: the card image plus the artist link as
    /// a first-class URL item. The link used to ride inside a plain
    /// String ("NAME on THEMIS\n<link>"), which receiving apps may
    /// drop or show as dead text -- the user reported the link never
    /// arrived. A URL activity item is treated as a tappable link by
    /// Messages, WhatsApp and Mail. The card itself carries the artist
    /// name. There is no artist deep-link scheme in the app (artists
    /// open in-app), so the link is the YouTube Music artist search --
    /// the same fallback copyLink uses when a track has no video id.
    private func presentArtistShare(card: UIImage, name: String) {
        guard let vc = topViewController() else { return }
        var items: [Any] = [card]
        if let link = URL(string: "https://music.youtube.com/search?q=\(name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")") {
            items.append(link)
        }
        let sheet = UIActivityViewController(
            activityItems: items,
            applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = vc.view
        sheet.popoverPresentationController?.sourceRect = CGRect(
            x: vc.view.bounds.midX, y: vc.view.bounds.midY, width: 0, height: 0)
        vc.present(sheet, animated: true)
    }

    /// A shareable Wrapped card, built from this listener's own plays
    /// (the Recap in Profile). Rendered once, then shown in the same
    /// preview + Save / Share flow as the other cards.
    func shareWrapped(wrapped: WrappedPayload) {
        guard !busy else { return }
        wrappedDesign = .ink
        lyricsTheme = WrappedDesign.ink.defaultTheme
        guard let card = Self.makeWrappedCard(wrapped: wrapped, theme: lyricsTheme, design: wrappedDesign) else {
            notice = "Could not make the Wrapped card."
            return
        }
        preview = SharePreview(image: card, text: nil, track: nil, kind: .wrapped, lines: [], art: nil, wrapped: wrapped)
    }

    func shareLyrics(track: Track) {
        guard !busy else { return }
        // Prefetched when the track started: open the picker at once.
        if let videoId = track.videoId, let text = lyricsCache[videoId] {
            lyricsPicker = LyricsPickerData(track: track, text: text)
            ActionCenter.shared.track = nil
            // Fetch the cover into the cache while the user picks lines,
            // so Continue finds it and renders at once.
            if let url = track.artURL(size: 768) { ImageStore.shared.warm(url) }
            return
        }
        busy = true
        Task {
            defer { busy = false }
            guard let videoId = track.videoId else { notice = "No lyrics for this one."; return }
            do {
                let payload = try await API.shared.lyrics(
                    videoId: videoId, title: track.title, artist: track.artist,
                    durationMs: track.durationMs ?? 0)
                let text = (payload.plain ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard payload.available, !text.isEmpty else {
                    notice = "No lyrics for this one."
                    return
                }
                lyricsCache[videoId] = text
                // Pick the lines first, then build the card from only the
                // lines chosen. No art is downloaded here, so the picker
                // opens at once.
                lyricsPicker = LyricsPickerData(track: track, text: text)
                ActionCenter.shared.track = nil
                if let url = track.artURL(size: 768) { ImageStore.shared.warm(url) }
            } catch {
                notice = "Could not load the lyrics."
            }
        }
    }

    /// Re-render the open preview in a new colour theme (a colour dot was
    /// tapped). The dots live in the preview only; the exported PNG never
    /// carries them.
    func recolourPreview(theme: CardTheme) {
        guard let p = preview else { return }
        let image: UIImage?
        switch p.kind {
        case .lyrics:
            guard let track = p.track else { return }
            lyricsTheme = theme
            image = Self.makeLyricsCard(track: track, lines: p.lines, art: p.art, theme: theme)
        case .artwork:
            guard let track = p.track else { return }
            artTheme = theme
            image = Self.makeArtCard(track: track, art: p.art, theme: theme)
        case .wrapped:
            lyricsTheme = theme
            image = p.wrapped.flatMap { Self.makeWrappedCard(wrapped: $0, theme: theme, design: wrappedDesign) }
        }
        guard let image else { return }
        preview = SharePreview(image: image, text: p.text, track: p.track, kind: p.kind, lines: p.lines, art: p.art, wrapped: p.wrapped)
    }

    /// Swipe the Wrapped preview to change its design: forward cycles
    /// to the next design, backward to the previous one. The design
    /// brings its own default colours; the dots can still recolour it.
    func cycleWrappedDesign(forward: Bool) {
        guard let p = preview, p.kind == .wrapped, let wrapped = p.wrapped else { return }
        let all = WrappedDesign.allCases
        guard let idx = all.firstIndex(of: wrappedDesign) else { return }
        let next = all[(idx + (forward ? 1 : all.count - 1)) % all.count]
        wrappedDesign = next
        // Keep the user's chosen colour: the design and the colour are
        // independent. Resetting to the design's default here is what
        // made the Wrapped card only ever show black or cream.
        guard let image = Self.makeWrappedCard(wrapped: wrapped, theme: lyricsTheme, design: next) else { return }
        preview = SharePreview(image: image, text: p.text, track: p.track, kind: p.kind, lines: p.lines, art: p.art, wrapped: wrapped)
    }

    /// The top view controller, for presenting a UIKit share controller.
    private func topViewController() -> UIViewController? {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let window = scene.windows.first(where: { $0.isKeyWindow }) else { return nil }
        var vc = window.rootViewController
        while let presented = vc?.presentedViewController { vc = presented }
        return vc
    }

    /// Copy a link to the song (its YouTube page) to the clipboard.
    /// A track with no video id used to do nothing at all (the guard
    /// returned silently), so Copy felt broken half the time. Fall back
    /// to a YouTube Music search for the song, and always confirm.
    func copyLink() {
        guard let track = preview?.track else { return }
        if let videoId = track.videoId {
            UIPasteboard.general.string = "https://www.youtube.com/watch?v=\(videoId)"
        } else {
            let q = "\(track.title) \(track.artist)".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            UIPasteboard.general.string = "https://music.youtube.com/search?q=\(q)"
        }
        notice = "Link copied."
    }

    /// The document controller must be held strongly while it is on
    /// screen, or it is deallocated and the menu vanishes.
    /// Hand the card image to WhatsApp through the system share sheet.
    /// The UIDocumentInteractionController route (net.whatsapp.image UTI)
    /// showed a sheet, but tapping WhatsApp in it did nothing -- the
    /// handoff never reached WhatsApp. The system share sheet with the
    /// image is how Photos hands an image to WhatsApp: tapping WhatsApp
    /// opens WhatsApp to its contact picker with the image attached.
    func shareToWhatsApp() {
        guard let image = preview?.image else { return }
        guard let vc = topViewController() else { return }
        let sheet = UIActivityViewController(activityItems: [image], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = vc.view
        sheet.popoverPresentationController?.sourceRect = CGRect(
            x: vc.view.bounds.midX, y: vc.view.bounds.midY, width: 0, height: 0)
        vc.present(sheet, animated: true)
    }


    /// Hand the card to Instagram Stories directly (no system share menu).
    func shareToInstagramStories() {
        guard let image = preview?.image,
              let data = image.jpegData(compressionQuality: 0.92) else { return }
        var item: [String: Any] = ["com.instagram.sharedSticker.backgroundImage": data]
        if let videoId = preview?.track?.videoId {
            item["com.instagram.sharedSticker.contentURL"] =
                "https://www.youtube.com/watch?v=\(videoId)"
        }
        UIPasteboard.general.items = [item]
        if let url = URL(string: "instagram-stories://share"),
           UIApplication.shared.canOpenURL(url) {
            UIApplication.shared.open(url)
        } else {
            notice = "Instagram is not installed."
        }
    }

    /// From the preview page: hand the card (and the lyrics text) to the
    /// system share sheet.
    func shareFromPreview() {
        guard let preview else { return }
        var shareItems: [Any] = [preview.image]
        if let text = preview.text { shareItems.append(text) }
        items = shareItems
    }

    /// From the preview page: write the card to Photos.
    func savePreviewImage() {
        guard let image = preview?.image else { return }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in
                    self.notice = "Allow photo access in Settings to save."
                }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }) { success, _ in
                Task { @MainActor in
                    self.notice = success ? "Saved to Photos." : "Could not save."
                }
            }
        }
    }
}

/// A card colour pair. The palette is the build spec's six pairs; the
/// first colour is the background, the second the ink.
struct CardTheme: Equatable {
    let name: String
    let bg: UIColor
    let fg: UIColor
    var bgColor: Color { Color(bg) }
    var fgColor: Color { Color(fg) }
    static let paper = CardTheme(name: "Paper",
        bg: UIColor(red: 0xF1 / 255, green: 0xEA / 255, blue: 0xDA / 255, alpha: 1),
        fg: UIColor(red: 0x11 / 255, green: 0x11 / 255, blue: 0x11 / 255, alpha: 1))
    static let ink = CardTheme(name: "Ink",
        bg: UIColor(red: 0x11 / 255, green: 0x11 / 255, blue: 0x11 / 255, alpha: 1),
        fg: UIColor(red: 0xF1 / 255, green: 0xEA / 255, blue: 0xDA / 255, alpha: 1))
    static let terracotta = CardTheme(name: "Terracotta",
        bg: UIColor(red: 0xC8 / 255, green: 0x45 / 255, blue: 0x2B / 255, alpha: 1),
        fg: UIColor(red: 0xF6 / 255, green: 0xEE / 255, blue: 0xDF / 255, alpha: 1))
    static let cobalt = CardTheme(name: "Cobalt",
        bg: UIColor(red: 0x2B / 255, green: 0x4B / 255, blue: 0xC9 / 255, alpha: 1),
        fg: UIColor(red: 0xF1 / 255, green: 0xEA / 255, blue: 0xDA / 255, alpha: 1))
    static let sage = CardTheme(name: "Sage",
        bg: UIColor(red: 0xA9 / 255, green: 0xB7 / 255, blue: 0x9A / 255, alpha: 1),
        fg: UIColor(red: 0x14 / 255, green: 0x21 / 255, blue: 0x0F / 255, alpha: 1))
    static let blush = CardTheme(name: "Blush",
        bg: UIColor(red: 0xE7 / 255, green: 0xC3 / 255, blue: 0xC0 / 255, alpha: 1),
        fg: UIColor(red: 0x2A / 255, green: 0x12 / 255, blue: 0x10 / 255, alpha: 1))
    static let all: [CardTheme] = [.paper, .ink, .terracotta, .cobalt, .sage, .blush]
}

extension ShareCenter {
    /// Anton, the condensed display font, bundled in the app. Falls back
    /// to a condensed system bold if the bundled font is ever missing.
    nonisolated static func antonFont(size: CGFloat) -> UIFont {
        if let f = UIFont(name: "Anton-Regular", size: size) { return f }
        if let f = UIFont(name: "HelveticaNeue-CondensedBold", size: size) { return f }
        return UIFont.systemFont(ofSize: size, weight: .black)
    }

    /// Concept 7 "Spine": 1080 square. The artwork fills the left 78%
    /// edge to edge; the title runs vertically down the right spine in
    /// Anton, the artist caption vertical at the bottom-right, the
    /// THEMIS wordmark vertical in white over the art at the bottom-left.
    /// 1080x1350 Wrapped card, Ink style: plays / minutes / artists,
    /// top 5 artists, top 5 tracks, THEMIS wordmark.
    /// The six card designs from the share-export HTML, for the Wrapped
    /// card only (Concept 1 is the picker, not a card). Swiping the
    /// Wrapped preview cycles these; each brings its own default colours.
    enum WrappedDesign: CaseIterable {
        case cream, ink, fullBleed, framed, minimal, spine
        var name: String {
            switch self {
            case .cream: return "Cream"
            case .ink: return "Ink"
            case .fullBleed: return "Full-bleed"
            case .framed: return "Framed"
            case .minimal: return "Minimal"
            case .spine: return "Spine"
            }
        }
        var defaultTheme: CardTheme {
            switch self {
            case .cream: return .paper
            case .ink: return .ink
            case .fullBleed: return .ink
            case .framed: return .paper
            case .minimal: return .paper
            case .spine: return .ink
            }
        }
    }

    nonisolated static func makeWrappedCard(wrapped: WrappedPayload, theme: CardTheme, design: WrappedDesign = .ink) -> UIImage? {
        let W: CGFloat = 1080, H: CGFloat = 1350
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: W, height: H))
        return renderer.image { ctx in
            let cg = ctx.cgContext
            cg.setFillColor(theme.bg.cgColor)
            cg.fill(CGRect(x: 0, y: 0, width: W, height: H))
            let fg = theme.fg
            // Full-bleed: a huge low-opacity watermark behind the content.
            if design == .fullBleed {
                let wm = "WRAPPED" as NSString
                let wmFont = antonFont(size: 300)
                let wmAttrs: [NSAttributedString.Key: Any] = [
                    .font: wmFont,
                    .foregroundColor: fg.withAlphaComponent(0.08)]
                let wmW = wm.size(withAttributes: wmAttrs).width
                cg.saveGState()
                cg.translateBy(x: W / 2, y: H / 2)
                cg.rotate(by: -.pi / 2)
                wm.draw(at: CGPoint(x: -wmW / 2, y: -90), withAttributes: wmAttrs)
                cg.restoreGState()
            }
            // Framed: a dark hairline frame inset from the edges.
            if design == .framed {
                cg.setStrokeColor(fg.cgColor)
                cg.setLineWidth(3)
                cg.stroke(CGRect(x: 40, y: 40, width: W - 80, height: H - 80))
            }
            let title = "YOUR WRAPPED"
            var titleSize: CGFloat = design == .minimal ? 140 : 190
            var titleFont = antonFont(size: titleSize)
            if design == .framed {
                titleFont = UIFont(name: "Georgia", size: titleSize) ?? antonFont(size: titleSize)
            }
            while titleSize > 120,
                  (title as NSString).size(withAttributes: [.font: titleFont]).width > 920 {
                titleSize -= 4
                titleFont = antonFont(size: titleSize)
            }
            if design == .spine {
                cg.saveGState()
                cg.translateBy(x: W - 110, y: 70)
                cg.rotate(by: .pi / 2)
                (title as NSString).draw(at: CGPoint(x: 0, y: 0),
                                        withAttributes: [.font: titleFont, .foregroundColor: fg])
                cg.restoreGState()
            } else {
                (title as NSString).draw(
                    in: CGRect(x: 76, y: 70, width: 928, height: 210),
                    withAttributes: [.font: titleFont, .foregroundColor: fg])
            }
            let sub = "YOUR \(wrapped.days) DAYS IN MUSIC"
            (sub as NSString).draw(
                in: CGRect(x: 80, y: 300, width: 920, height: 30),
                withAttributes: [.font: UIFont.systemFont(ofSize: 22, weight: .medium),
                                 .foregroundColor: fg, .kern: 22 * 0.3])
            // Stats: plays / minutes / artists.
            let stats: [(String, String)] = [
                ("\(wrapped.plays)", "PLAYS"),
                ("\(wrapped.minutes)", "MINUTES"),
                ("\(wrapped.uniqueArtists)", "ARTISTS"),
            ]
            for (i, stat) in stats.enumerated() {
                let x = CGFloat(80 + i * 330)
                (stat.0 as NSString).draw(
                    in: CGRect(x: x, y: 360, width: 300, height: 80),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 64, weight: .bold),
                                     .foregroundColor: fg])
                (stat.1 as NSString).draw(
                    in: CGRect(x: x, y: 440, width: 300, height: 26),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 20, weight: .semibold),
                                     .foregroundColor: fg, .kern: 20 * 0.25])
            }
            // Top artists.
            ("TOP ARTISTS" as NSString).draw(
                in: CGRect(x: 80, y: 520, width: 920, height: 28),
                withAttributes: [.font: UIFont.systemFont(ofSize: 22, weight: .bold),
                                 .foregroundColor: fg, .kern: 22 * 0.2])
            for (i, artist) in wrapped.topArtists.prefix(5).enumerated() {
                let y = CGFloat(560 + i * 50)
                let line = "\(i + 1).  \(artist.name)"
                (line as NSString).draw(
                    in: CGRect(x: 80, y: y, width: 700, height: 40),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 30, weight: .semibold),
                                     .foregroundColor: fg])
                ("\(artist.plays) plays" as NSString).draw(
                    in: CGRect(x: 800, y: y + 4, width: 200, height: 32),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 24, weight: .regular),
                                     .foregroundColor: fg])
            }
            // Top tracks.
            ("TOP TRACKS" as NSString).draw(
                in: CGRect(x: 80, y: 830, width: 920, height: 28),
                withAttributes: [.font: UIFont.systemFont(ofSize: 22, weight: .bold),
                                 .foregroundColor: fg, .kern: 22 * 0.2])
            for (i, track) in wrapped.topTracks.prefix(5).enumerated() {
                let y = CGFloat(870 + i * 50)
                let line = "\(i + 1).  \(track.title)"
                (line as NSString).draw(
                    in: CGRect(x: 80, y: y, width: 920, height: 40),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 30, weight: .semibold),
                                     .foregroundColor: fg])
            }
            // Wordmark.
            ("THEMIS" as NSString).draw(
                in: CGRect(x: 80, y: 1280, width: 300, height: 30),
                withAttributes: [.font: UIFont.systemFont(ofSize: 24, weight: .bold),
                                 .foregroundColor: fg, .kern: 24 * 0.3])
        }
    }

    /// Relative luminance of a colour (WCAG), 0 = black, 1 = white.
    nonisolated static func relativeLuminance(of color: UIColor) -> CGFloat {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return 0 }
        func lin(_ c: CGFloat) -> CGFloat { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    /// WCAG contrast ratio between two luminances.
    nonisolated static func contrastRatio(_ l1: CGFloat, _ l2: CGFloat) -> CGFloat {
        let hi = max(l1, l2), lo = min(l1, l2)
        return (hi + 0.05) / (lo + 0.05)
    }

    /// The preferred colour when it reads on the background (contrast
    /// >= 3, the large-text bar), else whichever of black / white
    /// contrasts best against it.
    nonisolated static func readableColor(preferred: UIColor, on background: UIColor) -> UIColor {
        readableColor(preferred: preferred, onLuminance: relativeLuminance(of: background))
    }

    nonisolated static func readableColor(preferred: UIColor, onLuminance bgLum: CGFloat) -> UIColor {
        if contrastRatio(relativeLuminance(of: preferred), bgLum) >= 3 { return preferred }
        return contrastRatio(1, bgLum) >= contrastRatio(0, bgLum) ? .white : .black
    }

    /// Average brightness (0..1) of the artwork behind `region` (card
    /// coordinates). The art is rendered aspect-fill into a 42x54
    /// thumbnail with the same math the card uses, then the pixels under
    /// the region are averaged. The mean of the three colour bytes is
    /// channel-order free, so it cannot misread a BGRA bitmap. Cheap
    /// and exact enough to tell a cream cover from a black one.
    nonisolated static func sampledLuminance(of art: UIImage, artRect: CGRect,
                                             drawRect: CGRect, region: CGRect) -> CGFloat {
        let bw = 42, bh = 54
        let k = CGFloat(bw) / artRect.width
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let thumb = UIGraphicsImageRenderer(size: CGSize(width: bw, height: bh), format: format).image { _ in
            art.draw(in: CGRect(x: drawRect.minX * k, y: drawRect.minY * k,
                                width: drawRect.width * k, height: drawRect.height * k))
        }
        guard let cg = thumb.cgImage,
              let providerData = cg.dataProvider?.data as Data?,
              cg.bitsPerComponent == 8, cg.bitsPerPixel >= 24 else { return 0.5 }
        let bytesPerPixel = cg.bitsPerPixel / 8
        let bytesPerRow = cg.bytesPerRow
        let x0 = max(0, Int((region.minX * k).rounded(.down)))
        let x1 = min(bw, Int((region.maxX * k).rounded(.up)))
        let y0 = max(0, Int((region.minY * k).rounded(.down)))
        let y1 = min(bh, Int((region.maxY * k).rounded(.up)))
        guard x1 > x0, y1 > y0 else { return 0.5 }
        var total: CGFloat = 0
        var count: CGFloat = 0
        providerData.withUnsafeBytes { (ptr: UnsafeRawBufferPointer) in
            guard let base = ptr.baseAddress else { return }
            for y in y0..<y1 {
                for x in x0..<x1 {
                    let off = y * bytesPerRow + x * bytesPerPixel
                    let r = CGFloat(base.load(fromByteOffset: off, as: UInt8.self))
                    let g = CGFloat(base.load(fromByteOffset: off + 1, as: UInt8.self))
                    let b = CGFloat(base.load(fromByteOffset: off + 2, as: UInt8.self))
                    total += (r + g + b) / 3 / 255
                    count += 1
                }
            }
        }
        guard count > 0 else { return 0.5 }
        return total / count
    }

    /// The track card: the Spine card with the track title as the
    /// vertical title and the artist as the caption.
    nonisolated static func makeArtCard(track: Track, art: UIImage?, theme: CardTheme) -> UIImage? {
        makeSpineCard(title: track.title, caption: track.artist, art: art, theme: theme)
    }

    /// The artist card: the same Spine card, with the artist's name as
    /// the vertical title and "ON THEMIS" as the caption. Same art,
    /// same luminance-aware wordmark, so it reads on light and dark art
    /// exactly like the track card.
    nonisolated static func makeArtistCard(artist: String, art: UIImage?, theme: CardTheme) -> UIImage? {
        makeSpineCard(title: artist, caption: "ON THEMIS", art: art, theme: theme)
    }

    /// The shared "Spine" renderer (Concept 7): artwork left 78%, full
    /// height, aspect fill; vertical Anton title on the spine; vertical
    /// caption bottom-right; THEMIS wordmark over the art, coloured by
    /// sampling the art behind it so it reads on light AND dark art.
    /// makeArtCard and makeArtistCard both render through here, so the
    /// two cards can never drift apart.
    nonisolated static func makeSpineCard(title: String, caption: String, art: UIImage?, theme: CardTheme) -> UIImage? {
        let S: CGFloat = 1080
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: S, height: S))
        return renderer.image { ctx in
            let cg = ctx.cgContext
            cg.setFillColor(theme.bg.cgColor)
            cg.fill(CGRect(x: 0, y: 0, width: S, height: S))
            let fg = theme.fg
            // Artwork: left 78%, full height, aspect fill, no radius.
            let artW: CGFloat = S * 0.78
            let artRect = CGRect(x: 0, y: 0, width: artW, height: S)
            // The rect the art is actually drawn into (aspect fill can
            // overflow artRect): the readability sampling below maps
            // card coordinates through this rect.
            let artDrawRect: CGRect
            if let art {
                let scale = max(artRect.width / art.size.width, artRect.height / art.size.height)
                let w = art.size.width * scale, h = art.size.height * scale
                let x = artRect.minX + (artRect.width - w) / 2
                let y = artRect.minY + (artRect.height - h) / 2
                artDrawRect = CGRect(x: x, y: y, width: w, height: h)
                // (1.17dn) Clip to the art rect: aspect fill used to
                // overflow into the spine, so the spine title sat on
                // black art instead of the cream spine (black on
                // black). The spine stays the theme background now.
                cg.saveGState()
                cg.clip(to: artRect)
                art.draw(in: artDrawRect)
                cg.restoreGState()
            } else {
                artDrawRect = artRect
                // (the else body below still fills the dark placeholder)
                cg.setFillColor(UIColor(white: 0.1, alpha: 1).cgColor)
                cg.fill(artRect)
            }
            // Title, vertical (top to bottom), Anton. Fit it into the
            // height: shrink in 4 px steps if longer than 950 px.
            let displayTitle = (title.isEmpty ? "Untitled" : title).uppercased()
            var titleSize: CGFloat = 119
            var titleFont = antonFont(size: titleSize)
            while titleSize > 60,
                  (displayTitle as NSString).size(withAttributes: [.font: titleFont]).width > 950 {
                titleSize -= 4
                titleFont = antonFont(size: titleSize)
            }
            // The spine runs sit on the flat theme background: the
            // theme ink, unless that pair does not contrast -- then the
            // colour that does. All six shipped pairs pass, so this
            // changes nothing today; it is the guarantee for any
            // future theme.
            let spineFG = Self.readableColor(preferred: fg, on: theme.bg)
            cg.saveGState()
            cg.translateBy(x: 875, y: 65)
            cg.rotate(by: .pi / 2)
            (displayTitle as NSString).draw(at: CGPoint(x: 0, y: 0),
                                     withAttributes: [.font: titleFont, .foregroundColor: spineFG])
            cg.restoreGState()
            // Artist caption, vertical, bottom-right.
            let displayCaption = (caption.isEmpty ? "Unknown artist" : caption).uppercased()
            let capAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 19, weight: .medium),
                .foregroundColor: spineFG,
                .kern: 19 * 0.3,
            ]
            let capW = (displayCaption as NSString).size(withAttributes: capAttrs).width
            cg.saveGState()
            cg.translateBy(x: 875, y: S - 65)
            cg.rotate(by: .pi / 2)
            (displayCaption as NSString).draw(at: CGPoint(x: -capW, y: 0), withAttributes: capAttrs)
            cg.restoreGState()
            // Wordmark, vertical, bottom-left OVER the art -- the one
            // run on this card that sits on the artwork, not on the flat
            // spine. Hardcoded white on a light cover (Moody Orange's
            // cream art) was unreadable, so sample the art behind the
            // run and take whichever of black / white contrasts with
            // it. The rotated run occupies x 37...65, y (S-54-wmW)...(S-54).
            let wm = "THEMIS" as NSString
            let wmFont = UIFont.systemFont(ofSize: 24, weight: .bold)
            let wmW = wm.size(withAttributes: [.font: wmFont, .kern: 24 * 0.5]).width
            let wmRegion = CGRect(x: 33, y: S - 54 - wmW - 8, width: 36, height: wmW + 16)
            // No art: the dark placeholder underneath, so white reads.
            let wmLum = art.map { Self.sampledLuminance(of: $0, artRect: artRect,
                                                        drawRect: artDrawRect, region: wmRegion) } ?? 0.1
            let wmColor = Self.readableColor(preferred: .white, onLuminance: wmLum)
            let wmAttrs: [NSAttributedString.Key: Any] = [
                .font: wmFont,
                .foregroundColor: wmColor,
                .kern: 24 * 0.5,
            ]
            // (1.17dn) Scrim behind the run, in the tone opposite
            // the sampled colour, so the run reads even if the
            // sampled patch was the wrong part of the art. The run
            // occupies x 37...65, y (S-54-wmW)...(S-54).
            let wmScrim = wmColor == .white
                ? UIColor.black.withAlphaComponent(0.5)
                : UIColor.white.withAlphaComponent(0.55)
            cg.saveGState()
            cg.setFillColor(wmScrim.cgColor)
            cg.fill(CGRect(x: 33, y: S - 54 - wmW - 10, width: 36, height: wmW + 20))
            cg.restoreGState()
            cg.saveGState()
            cg.translateBy(x: 65, y: S - 54)
            cg.rotate(by: .pi / 2)
            wm.draw(at: CGPoint(x: -wmW, y: 0), withAttributes: wmAttrs)
            cg.restoreGState()
        }
    }

    /// Concept 3 "Ink Edition": 1080x1350. The theme background (Ink
    /// black by default), a huge Anton title, the artist in spaced caps,
    /// the chosen lyric lines in spaced semibold caps, the artwork small
    /// at the bottom-left with title and artist beside it, the THEMIS
    /// wordmark bottom-right. The colour row is preview-only; the
    /// exported PNG never carries it.
    nonisolated static func makeLyricsCard(track: Track, lines: [String], art: UIImage?, theme: CardTheme) -> UIImage? {
        let W: CGFloat = 1080, H: CGFloat = 1350
        // The body rect fits ~4 lyric lines (each wraps to ~2 visual
        // lines at 36px / 2.05 line-height in 700px). Cap here too so a
        // card can never overflow into the artwork, whatever the caller
        // passes.
        let clean = Array(lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.prefix(4))
        guard !clean.isEmpty else { return nil }
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: W, height: H))
        return renderer.image { ctx in
            let cg = ctx.cgContext
            cg.setFillColor(theme.bg.cgColor)
            cg.fill(CGRect(x: 0, y: 0, width: W, height: H))
            let fg = theme.fg
            // Title: Anton, 259 px, fit-to-width (shrink 4 px steps if
            // wider than 760 px, min 150 px).
            let title = (track.title.isEmpty ? "Untitled" : track.title).uppercased()
            var titleSize: CGFloat = 259
            var titleFont = antonFont(size: titleSize)
            while titleSize > 150,
                  (title as NSString).size(withAttributes: [.font: titleFont]).width > 760 {
                titleSize -= 4
                titleFont = antonFont(size: titleSize)
            }
            (title as NSString).draw(
                in: CGRect(x: 76, y: 70, width: 928, height: 260),
                withAttributes: [.font: titleFont, .foregroundColor: fg])
            // Artist caption: 22 px medium, tracking +0.3 em, uppercase.
            let artist = (track.artist.isEmpty ? "Unknown artist" : track.artist).uppercased()
            (artist as NSString).draw(
                in: CGRect(x: 80, y: 313, width: 920, height: 30),
                withAttributes: [.font: UIFont.systemFont(ofSize: 22, weight: .medium),
                                 .foregroundColor: fg,
                                 .kern: 22 * 0.3])
            // Lyric lines: 36 px semibold, uppercase, tracking +0.24 em,
            // line-height 2.05, left aligned, max width 700 px.
            let body = clean.map { $0.uppercased() }.joined(separator: "\n")
            let para = NSMutableParagraphStyle()
            para.alignment = .left
            para.lineBreakMode = .byWordWrapping
            para.lineHeightMultiple = 2.05
            (body as NSString).draw(
                in: CGRect(x: 80, y: 497, width: 700, height: 600),
                withAttributes: [.font: UIFont.systemFont(ofSize: 36, weight: .semibold),
                                 .foregroundColor: fg,
                                 .kern: 36 * 0.24,
                                 .paragraphStyle: para])
            // Artwork, 130x130, bottom-left, radius 9.
            let artRect = CGRect(x: 80, y: H - 76 - 130, width: 130, height: 130)
            let artClip = UIBezierPath(roundedRect: artRect, cornerRadius: 9)
            cg.saveGState()
            artClip.addClip()
            if let art {
                art.draw(in: artRect)
            } else {
                cg.setFillColor(fg.withAlphaComponent(0.25).cgColor)
                cg.fill(artRect)
            }
            cg.restoreGState()
            // Meta beside the art: title and artist, 22 px medium,
            // tracking +0.24 em, uppercase, vertically centred with it.
            let metaAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 22, weight: .medium),
                .foregroundColor: fg,
                .kern: 22 * 0.24,
            ]
            let blockTop = H - 76 - 130
            (title as NSString).draw(in: CGRect(x: 243, y: blockTop + 28, width: 700, height: 30),
                                     withAttributes: metaAttrs)
            (artist as NSString).draw(in: CGRect(x: 243, y: blockTop + 65, width: 700, height: 30),
                                      withAttributes: metaAttrs)
            // Wordmark, bottom-right.
            let wm = "THEMIS" as NSString
            let wmAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 24, weight: .bold),
                .foregroundColor: fg,
                .kern: 24 * 0.5,
            ]
            let wmW = wm.size(withAttributes: wmAttrs).width
            wm.draw(in: CGRect(x: W - 65 - wmW, y: H - 76 - 24, width: wmW, height: 30),
                    withAttributes: wmAttrs)
        }
    }
}

/// One card to preview, on the in-app share page. `lines` and `art` are
/// kept so a colour-dot tap can re-render the card in the new theme.
struct SharePreview: Identifiable {
    enum Kind { case artwork, lyrics, wrapped }
    let id = UUID()
    var image: UIImage
    let text: String?
    let track: Track?
    let kind: Kind
    let lines: [String]
    let art: UIImage?
    let wrapped: WrappedPayload?

    init(image: UIImage, text: String?, track: Track?, kind: Kind,
         lines: [String], art: UIImage?, wrapped: WrappedPayload? = nil) {
        self.image = image
        self.text = text
        self.track = track
        self.kind = kind
        self.lines = lines
        self.art = art
        self.wrapped = wrapped
    }
}

/// The data for the lyrics picker: the track and its lines.
struct LyricsPickerData: Identifiable {
    let id = UUID()
    let track: Track
    let lines: [String]
    init(track: Track, text: String) {
        self.track = track
        self.lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

/// Concept 1 picker: a clean iOS sheet, not the old peach one. Cancel
/// top-left, "Share lyrics" centred, "Choose lines" with a subtitle,
/// tap lines to select (primary with a 4 pt left bar and a 16% grey
/// fill), Continue in system blue, disabled until a line is picked.
/// A light haptic fires on each tap.
struct LyricsPickerView: View {
    let data: LyricsPickerData
    @StateObject private var share = ShareCenter.shared
    @State private var selected: Set<Int> = []

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                Text("Choose lines")
                    .font(.system(size: 26, weight: .bold, design: .default))
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                Text("Tap to select — up to 4 lines fit the card. \(data.track.title) · \(data.track.artist)")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(data.lines.enumerated()), id: \.offset) { idx, line in
                            Button {
                                Haptics.light()
                                if selected.contains(idx) { selected.remove(idx) }
                                else if selected.count < 4 { selected.insert(idx) }
                            } label: {
                                HStack(spacing: 0) {
                                    if selected.contains(idx) {
                                        Color.primary
                                            .frame(width: 4)
                                            .clipShape(RoundedRectangle(cornerRadius: 2))
                                            .padding(.trailing, 10)
                                    }
                                    Text(line)
                                        .font(.system(size: 18, weight: .semibold))
                                        .foregroundStyle(selected.contains(idx) ? .primary : .secondary)
                                        .multilineTextAlignment(.leading)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 11)
                                .background(selected.contains(idx) ? Color.primary.opacity(0.16) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(PlainHit())
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
                    .padding(.bottom, 24)
                }
                Button {
                    let chosen = selected.sorted().map { data.lines[$0] }
                    guard !chosen.isEmpty else { return }
                    // The cover was warmed into the image cache when the
                    // picker opened, so this is a cache hit and the card
                    // renders at once. No download, no "Making the card...".
                    let art = share.cachedArt(for: data.track)
                    if let card = ShareCenter.makeLyricsCard(track: data.track, lines: chosen, art: art, theme: share.lyricsTheme) {
                        let header = "\(data.track.title)\n\(data.track.artist)\n\n"
                        share.preview = SharePreview(image: card, text: header + chosen.joined(separator: "\n"),
                                                     track: data.track, kind: .lyrics, lines: chosen, art: art)
                    }
                    share.lyricsPicker = nil
                } label: {
                    Text("Continue")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .background(selected.isEmpty ? Color.secondary.opacity(0.35) : Color(red: 0.039, green: 0.518, blue: 1.0),
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(PlainHit())
                .disabled(selected.isEmpty)
                .padding(.horizontal, 20)
                .padding(.bottom, 28)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { share.lyricsPicker = nil }
                }
                ToolbarItem(placement: .principal) {
                    Text("Share lyrics").font(.system(size: 17, weight: .semibold))
                }
            }
        }
        // (1.17do) Same finite width cap as the queue and "..."
        // sheets: the picker is a custom overlay, so the system does
        // not cap its width and long titles stretched it past the
        // screen.
        .frame(maxWidth: UIScreen.main.bounds.width)
    }
}

struct SharePreviewView: View {
    let preview: SharePreview
    @StateObject private var share = ShareCenter.shared
    @State private var showMessages = false

    /// The theme the open card is wearing, and the one a dot tap sets.
    private var theme: CardTheme {
        // Lyrics and Wrapped both store their colour in lyricsTheme;
        // only the artwork card uses artTheme.
        preview.kind == .artwork ? share.artTheme : share.lyricsTheme
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.6)
                .ignoresSafeArea()
                .onTapGesture { share.preview = nil }
            VStack {
                Spacer()
                VStack(spacing: 0) {
                    Capsule()
                        .fill(Theme.hairline)
                        .frame(width: 36, height: 4)
                        .padding(.top, 10)
                    // The card, with the vertical colour row on its right
                    // edge (preview only — the exported PNG never has it).
                    ZStack(alignment: .trailing) {
                        Image(uiImage: preview.image)
                            .resizable()
                            .scaledToFit()
                            .frame(width: min(UIScreen.main.bounds.width - 120, 300))
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .shadow(color: .black.opacity(0.5), radius: 20, y: 8)
                            // Wrapped only: swipe left/right to change the
                            // design, like flipping through the concepts.
                            .gesture(
                                DragGesture(minimumDistance: 30)
                                    .onEnded { value in
                                        guard preview.kind == .wrapped else { return }
                                        if abs(value.translation.width) > 30 {
                                            share.cycleWrappedDesign(forward: value.translation.width < 0)
                                        }
                                    }
                            )
                        VStack(spacing: 14) {
                            ForEach(CardTheme.all, id: \.name) { t in
                                Button { share.recolourPreview(theme: t) } label: {
                                    Circle()
                                        .fill(t.bgColor)
                                        .frame(width: 20, height: 20)
                                        .frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                        .overlay(Circle().stroke(Color.primary.opacity(0.35), lineWidth: 1))
                                        .overlay(
                                            Circle()
                                                .stroke(Color.primary, lineWidth: 2)
                                                .padding(-3)
                                                .opacity(t == theme ? 1 : 0)
                                        )
                                }
                                .buttonStyle(PlainHit())
                                .accessibilityLabel(t.name)
                            }
                        }
                        .padding(.trailing, 10)
                    }
                    .padding(.top, 16)
                    if preview.kind == .wrapped {
                        Text("Design · \(share.wrappedDesign.name) — swipe the card to change")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.dim)
                            .padding(.top, 14)
                    }
                    Text(preview.track?.title ?? "Your Wrapped")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .padding(.top, 14)
                    Text(preview.track?.artist ?? "THEMIS")
                        .font(.system(size: 13.5))
                        .foregroundStyle(Theme.dim)
                        .lineLimit(1)
                        .padding(.top, 2)
                    // The share targets. Brand targets wear their real
                    // colours: WhatsApp green, the Instagram gradient,
                    // iMessage green — the white brand glyph on top is
                    // the real logo, not a handmade outline.
                    HStack(spacing: 18) {
                        target("Copy link", .link) { share.copyLink() }
                        target("Save image", .download_outline) { share.savePreviewImage() }
                        brandTarget("WhatsApp", "WhatsAppGlyph",
                               background: AnyView(Circle().fill(Color(red: 0.145, green: 0.827, blue: 0.400))),
                               foreground: .white) { share.shareToWhatsApp() }
                        brandTarget("Stories", "InstagramGlyph",
                               background: AnyView(Circle().fill(instagramGradient)),
                               foreground: .white) { share.shareToInstagramStories() }
                        target("Messages", .chatbubble_outline,
                               background: AnyView(Circle().fill(Color(red: 0.204, green: 0.780, blue: 0.349))),
                               foreground: .white) { showMessages = true }
                    }
                    .padding(.top, 20)
                    if let notice = share.notice {
                        Text(notice)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.dim)
                            .padding(.top, 12)
                    }
                    Button("Close") { share.preview = nil }
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .padding(.top, 6)
                        .padding(.bottom, 8)
                }
                .frame(maxWidth: UIScreen.main.bounds.width - 24)
                .background(Theme.bg, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
        }
        .sheet(isPresented: $showMessages) {
            if MFMessageComposeViewController.canSendText() {
                MessageComposer(image: preview.image)
            }
        }
    }

    /// The real Instagram brand gradient (yellow-orange-pink-purple-blue).
    private var instagramGradient: LinearGradient {
        LinearGradient(colors: [
            Color(red: 0.980, green: 0.851, blue: 0.459),
            Color(red: 0.980, green: 0.494, blue: 0.118),
            Color(red: 0.839, green: 0.161, blue: 0.463),
            Color(red: 0.588, green: 0.184, blue: 0.749),
            Color(red: 0.310, green: 0.357, blue: 0.839),
        ], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// A share target whose glyph is a real brand asset image (the
    /// official Instagram / WhatsApp glyph in Assets.xcassets), not a
    /// hand-drawn WebIcon path. Same layout as target() below.
    private func brandTarget(_ label: String, _ imageName: String,
                             background: AnyView = AnyView(Circle().fill(Theme.surface)),
                             foreground: Color = Theme.text,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(imageName)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 22, height: 22)
                    .foregroundStyle(foreground)
                    .frame(width: 52, height: 52)
                    .background(background)
                Text(label)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
            }
        }
        .buttonStyle(PressScale())
    }

    private func target(_ label: String, _ icon: WebIconName,
                        background: AnyView = AnyView(Circle().fill(Theme.surface)),
                        foreground: Color = Theme.text,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                WebIcon(name: icon, size: 22)
                    .foregroundStyle(foreground)
                    .frame(width: 52, height: 52)
                    .background(background)
                Text(label)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
            }
        }
        .buttonStyle(PressScale())
    }
}

/// The in-app Messages composer, with the card attached.
struct MessageComposer: UIViewControllerRepresentable {
    let image: UIImage

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> MFMessageComposeViewController {
        let vc = MFMessageComposeViewController()
        vc.messageComposeDelegate = context.coordinator
        if let data = image.jpegData(compressionQuality: 0.92) {
            vc.addAttachmentData(data, typeIdentifier: "public.jpeg", filename: "themis-card.jpg")
        }
        return vc
    }

    func updateUIViewController(_ uiViewController: MFMessageComposeViewController, context: Context) {}

    final class Coordinator: NSObject, MFMessageComposeViewControllerDelegate {
        func messageComposeViewController(_ controller: MFMessageComposeViewController,
                                          didFinishWith result: MessageComposeResult) {
            controller.dismiss(animated: true)
        }
    }
}

/// The system share sheet, presented from SwiftUI.
struct ActivitySheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
