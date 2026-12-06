import WidgetKit
import SwiftUI
import UIKit

struct NowPlayingEntry: TimelineEntry {
    let date: Date
    let snapshot: NowPlayingSnapshot?
    let artwork: UIImage?
}

struct NowPlayingProvider: TimelineProvider {
    func placeholder(in context: Context) -> NowPlayingEntry {
        NowPlayingEntry(date: Date(),
                        snapshot: NowPlayingSnapshot(title: "Nothing playing",
                                                     artist: "THEMIS",
                                                     album: nil,
                                                     isPlaying: false,
                                                     position: 0,
                                                     duration: 0,
                                                     updatedAt: Date()),
                        artwork: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (NowPlayingEntry) -> Void) {
        completion(entry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NowPlayingEntry>) -> Void) {
        // Read the keychain first: it is local, synchronous, and needs no
        // network, DNS, or device id -- the channel that actually works
        // for a sideloaded app. The server is only a fallback, and the
        // App Group snapshot after that. Never force-unwrap here: a
        // crash or a timeout in getTimeline is what produced the pure
        // white placeholder tile.
        // Refresh discipline: WidgetKit gives ~40-70 timeline reloads a
        // day. A 60s poll burned the whole budget in about an hour and
        // iOS then froze the last snapshot. So the timeline refreshes at
        // the track's expected end when playing (one reload per track at
        // most), and once an hour when paused. The app calls
        // reloadTimelines itself on a real track change / play-pause.
        Task {
            // Fast path first: the Keychain snapshot is local and instant.
            // The provider must NEVER wait on the network to complete a
            // timeline -- on 3G a stalled fetch is what left the widget a
            // pure white placeholder. When there is no snapshot, return
            // the "Nothing playing" entry immediately; the server is only
            // a background refresh for the next timeline.
            let current: NowPlayingEntry
            if let snap = NowPlayingSnapshot.load() {
                current = keychainEntry(snapshot: snap)
            } else {
                current = entry()
                Task { _ = await serverEntry() }
            }
            let refresh: Date
            if let snap = current.snapshot, snap.isPlaying, snap.duration > 5 {
                let remaining = max(30, snap.duration - snap.estimatedPosition)
                refresh = Date().addingTimeInterval(remaining)
            } else {
                refresh = Date().addingTimeInterval(3600)
            }
            completion(Timeline(entries: [current], policy: .after(refresh)))
        }
    }

    /// Build an entry from a keychain snapshot. Keychain-ONLY: the
    /// cover the app wrote into the keychain with the snapshot, local
    /// and instant, no network. The old server /artwork fallback here
    /// stalled getTimeline on 3G and left the widget a white
    /// placeholder; the App Group file is the only other local source.
    private func keychainEntry(snapshot: NowPlayingSnapshot) -> NowPlayingEntry {
        var image: UIImage?
        if let data = ThemisKeychain.loadArtwork(), let img = UIImage(data: data) {
            image = img
        }
        if image == nil, let url = ThemisGroup.artworkURL {
            image = UIImage(contentsOfFile: url.path)
        }
        return NowPlayingEntry(date: Date(), snapshot: snapshot, artwork: image)
    }

    /// Fetch the now-playing state the app reported to the server.
    /// Returns nil when the server has nothing (or the fetch fails),
    /// so the caller falls back to the App Group snapshot.
    private func serverEntry() async -> NowPlayingEntry? {
        guard let deviceId = UIDevice.current.identifierForVendor?.uuidString,
              let url = URL(string: "\(ThemisServer.baseURL.absoluteString)/nowplaying?device=\(deviceId)") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["playing"] as? Bool == true,
              let title = json["title"] as? String, !title.isEmpty else { return nil }
        let snapshot = NowPlayingSnapshot(
            title: title,
            artist: json["artist"] as? String ?? "",
            album: json["album"] as? String,
            isPlaying: json["is_playing"] as? Bool ?? true,
            position: (json["position"] as? Double) ?? 0,
            duration: (json["duration"] as? Double) ?? 0,
            updatedAt: Date())
        var image: UIImage?
        // The cover rides inside the payload now: decode it straight
        // out of the JSON, no download. URL fetch is only a fallback.
        if let b64 = json["artwork_b64"] as? String,
           let data = Data(base64Encoded: b64),
           let img = UIImage(data: data) {
            image = img
        } else if let artStr = json["artwork"] as? String, let artURL = URL(string: artStr) {
            // Try the reported art first. The app reports the THEMIS
            // server /artwork URL (the widget reaches the server but
            // not YouTube's CDN reliably). If that fails, fall back to
            // the YouTube CDN sizes for the same video id.
            var candidates: [URL] = [artURL]
            if let vid = URLComponents(url: artURL, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "video_id" })?.value,
               !vid.isEmpty {
                for size in ["hqdefault.jpg", "mqdefault.jpg", "default.jpg"] {
                    if let u = URL(string: "https://i.ytimg.com/vi/\(vid)/\(size)") {
                        candidates.append(u)
                    }
                }
            } else {
                // A raw YouTube URL: try the other sizes for the same video.
                let base = artURL.deletingLastPathComponent()
                for size in ["hqdefault.jpg", "mqdefault.jpg", "default.jpg"] {
                    let u = base.appendingPathComponent(size)
                    if u != artURL { candidates.append(u) }
                }
            }
            for candidate in candidates {
                var req = URLRequest(url: candidate)
                req.timeoutInterval = 8
                guard let (imgData, resp) = try? await URLSession.shared.data(for: req),
                      (resp as? HTTPURLResponse)?.statusCode == 200,
                      let img = UIImage(data: imgData) else { continue }
                image = img
                break
            }
        }
        return NowPlayingEntry(date: Date(), snapshot: snapshot, artwork: image)
    }

    private func entry() -> NowPlayingEntry {
        let snapshot = NowPlayingSnapshot.load()
        var image: UIImage?
        if let url = ThemisGroup.artworkURL {
            image = UIImage(contentsOfFile: url.path)
        }
        return NowPlayingEntry(date: Date(), snapshot: snapshot, artwork: image)
    }
}

extension Image {
    /// Keep the cover in colour under tinted / clear Home Screen styles
    /// (iOS 18+). Without it the opaque JPEG becomes a white rectangle.
    /// widgetAccentedRenderingMode is an Image modifier that returns
    /// some View, so this goes between resizable() and scaledToFill().
    func keepFullColor() -> some View {
        if #available(iOS 18.0, *) { return self.widgetAccentedRenderingMode(.fullColor) }
        return self
    }
}

struct NowPlayingWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    let entry: NowPlayingEntry

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular: circular
            case .accessoryRectangular: rectangular
            case .accessoryInline: inline
            case .systemMedium: medium
            default: small
            }
        }
        .containerBackground(for: .widget) {
            if family == .accessoryCircular || family == .accessoryRectangular || family == .accessoryInline {
                AccessoryWidgetBackground()
            } else {
                Color(red: 0x0D / 255, green: 0x0D / 255, blue: 0x0F / 255)
            }
        }
    }

    // MARK: - Home screen

    private var small: some View {
        ZStack(alignment: .bottomLeading) {
            artworkBackground
            LinearGradient(colors: [.clear, .black.opacity(0.82)],
                           startPoint: .center, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(artist)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
                HStack(spacing: 14) {
                    Button(intent: PreviousTrackIntent()) {
                        Image(systemName: "backward.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .widgetAccentable()
                    }
                    Button(intent: TogglePlayIntent()) {
                        playGlyph(size: 11, box: 26)
                    }
                    Button(intent: NextTrackIntent()) {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .widgetAccentable()
                    }
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
            .padding(12)
            .widgetURL(URL(string: "themis://nowplaying"))
        }
    }

    private var medium: some View {
        HStack(spacing: 14) {
            artwork
                .frame(width: 104, height: 104)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Image(systemName: isPlaying ? "waveform" : "pause.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.55))
                    Text(isPlaying ? "PLAYING" : "PAUSED")
                        .font(.system(size: 9, weight: .semibold))
                        .tracking(1.2)
                        .foregroundStyle(.white.opacity(0.55))
                }
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                Text(artist)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)
                Spacer(minLength: 0)
                HStack(spacing: 18) {
                    Button(intent: PreviousTrackIntent()) {
                        Image(systemName: "backward.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .widgetAccentable()
                    }
                    Button(intent: TogglePlayIntent()) {
                        playGlyph(size: 16, box: 40)
                    }
                    Button(intent: NextTrackIntent()) {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .widgetAccentable()
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .widgetURL(URL(string: "themis://nowplaying"))
    }

    // MARK: - Lock screen

    private var circular: some View {
        Button(intent: TogglePlayIntent()) {
            ZStack {
                filledArtwork
                Color.black.opacity(0.28)
                Image(systemName: isPlaying ? "waveform" : "play.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .buttonStyle(.plain)
    }

    private var rectangular: some View {
        HStack(spacing: 8) {
            filledArtwork
                .frame(width: 38, height: 38)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(artist)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Button(intent: TogglePlayIntent()) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
        }
        .widgetURL(URL(string: "themis://nowplaying"))
    }

    private var inline: some View {
        Label("\(title) — \(artist)", systemImage: isPlaying ? "waveform" : "pause.fill")
            .widgetURL(URL(string: "themis://nowplaying"))
    }

    // MARK: - Pieces

    /// Play / pause, in place. An AppIntent (Button(intent:)), not a
    /// Link: it writes a command to the shared Keychain and the app
    /// toggles playback without opening. The rest of the widget opens
    /// the player on tap; this button acts instead.
    private var playButton: some View {
        Button(intent: TogglePlayIntent()) {
            playGlyph(size: 18, box: 44)
        }
        .buttonStyle(.plain)
    }

    /// Tinted / clear Home Screen styles (iOS 18+/26) re-colour every
    /// widget to one accent: a black glyph on a white circle turns into
    /// a plain white circle. Use an outline ring there so the glyph
    /// stays visible.
    @ViewBuilder private func playGlyph(size: CGFloat, box: CGFloat) -> some View {
        let name = isPlaying ? "pause.fill" : "play.fill"
        if renderingMode == .fullColor {
            Image(systemName: name)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.black)
                .frame(width: box, height: box)
                .background(.white, in: Circle())
        } else {
            Image(systemName: name)
                .font(.system(size: size, weight: .semibold))
                .widgetAccentable()
                .frame(width: box, height: box)
                .overlay(Circle().strokeBorder(.primary, lineWidth: 1.5))
        }
    }

    private var placeholderFill: Color {
        renderingMode == .fullColor ? Color(red: 0.11, green: 0.11, blue: 0.13)
                                    : Color.white.opacity(0.14)
    }

    @ViewBuilder private var artwork: some View {
        if let image = entry.artwork {
            Image(uiImage: image).resizable().keepFullColor().scaledToFill()
        } else {
            placeholderFill
        }
    }

    /// A square, filled cover that also has a placeholder note, for the small
    /// shapes where the art is not merely a background.
    private var filledArtwork: some View {
        ZStack {
            placeholderFill
            if let image = entry.artwork {
                Image(uiImage: image).resizable().keepFullColor().scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: 28))
                    .foregroundStyle(.white.opacity(0.35))
            }
        }
    }

    private var artworkBackground: some View {
        ZStack {
            Color(red: 0x0D / 255, green: 0x0D / 255, blue: 0x0F / 255)
            artwork
        }
    }

    private var title: String { entry.snapshot?.title ?? "Nothing playing" }
    private var artist: String { entry.snapshot?.artist ?? "Open THEMIS" }
    private var isPlaying: Bool { entry.snapshot?.isPlaying ?? false }
}

struct THEMISNowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "THEMISNowPlaying", provider: NowPlayingProvider()) { entry in
            NowPlayingWidgetView(entry: entry)
        }
        .configurationDisplayName("Now Playing")
        .description("What THEMIS is playing, on the Home Screen and the Lock Screen.")
        .supportedFamilies([.systemSmall, .systemMedium,
                            .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

/// Tap-to-resume lockscreen widget: just the THEMIS logo. Tapping it
/// plays the last track (ResumeLastIntent -> "resume-last" -> the app
/// resumes, or restores the last played song when nothing is loaded).
/// Spotify's lock screen shows just the Spotify logo as its art; this
/// is the same idea in THEMIS's own black-and-white identity -- the
/// waveform mark, no cover, no text. The home widget is untouched;
/// the Live Activity was removed in 1.17dg, this widget is separate.
struct THEMISResumeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "THEMISResume", provider: NowPlayingProvider()) { entry in
            THEMISResumeWidgetView(entry: entry)
        }
        .configurationDisplayName("THEMIS Resume")
        .description("Tap the THEMIS logo on the Lock Screen to play the last track.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular])
    }
}

struct THEMISResumeWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: NowPlayingEntry

    var body: some View {
        Group {
            switch family {
            case .accessoryRectangular: rectangular
            default: circular
            }
        }
        .containerBackground(for: .widget) {
            AccessoryWidgetBackground()
        }
    }

    /// Circular: just the logo, nothing else.
    private var circular: some View {
        Button(intent: ResumeLastIntent()) {
            Image("ThemisLogo")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .padding(8)
                .widgetAccentable()
        }
        .buttonStyle(.plain)
    }

    /// Rectangular: logo + THEMIS + the last track, tap anywhere to resume.
    private var rectangular: some View {
        Button(intent: ResumeLastIntent()) {
            HStack(spacing: 10) {
                Image("ThemisLogo")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 30, height: 30)
                    .widgetAccentable()
                VStack(alignment: .leading, spacing: 1) {
                    Text("THEMIS")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                    Text(entry.snapshot?.title ?? "Tap to play")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "play.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .buttonStyle(.plain)
    }
}

@main
struct THEMISWidgets: WidgetBundle {
    var body: some Widget {
        THEMISNowPlayingWidget()
        THEMISResumeWidget()
    }
}
