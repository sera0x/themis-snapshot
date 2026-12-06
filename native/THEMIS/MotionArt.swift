import SwiftUI
import AVFoundation
import UIKit
import Observation

/// Whether moving covers are used. On by default: the artwork is already the
/// centre of the player, and one tap turns it off for anyone who would rather
/// keep the still or save data.
@Observable
final class AnimatedArt {
    static let shared = AnimatedArt()

    private static let key = "themis.animatedArt"

    var enabled: Bool {
        didSet { UserDefaults.standard.set(enabled, forKey: Self.key) }
    }

    /// (du/151) Diagnostic: use the tiny known-good mp4s bundled in the
    /// app instead of the server video. Takes the server pipeline out of
    /// the equation — if the bundled video animates, the pipeline was
    /// the problem; if it doesn't, the setup is.
    private static let diagKey = "themis.animatedArtDiag"
    var diagnostic: Bool {
        didSet { UserDefaults.standard.set(diagnostic, forKey: Self.diagKey) }
    }

    private init() {
        enabled = (UserDefaults.standard.object(forKey: Self.key) as? Bool) ?? true
        diagnostic = (UserDefaults.standard.object(forKey: Self.diagKey) as? Bool) ?? false
    }
}

/// Apple's animated cover for one release: the HLS stream plus the square
/// poster, which is 3840 px and therefore the sharpest lock-screen image.
struct MotionCover: Equatable {
    let hls: URL
    let poster: URL?
    /// The server-converted mp4 for the same asset, for MotionVideo to
    /// fall back to if this phone will not play the raw HLS.
    let mp4: URL?
}

/// Release-level cache. `/motion-art` is a per-artist lookup on the server, and
/// a queue often plays several songs from one album, so ask once.
actor MotionCache {
    static let shared = MotionCache()

    private var covers: [String: MotionCover] = [:]

    func cover(for track: Track) async -> MotionCover? {
        // Do not require an album: the server resolves it from the
        // track title when the track has none (see /motion-art).
        // Use a track-specific key so same-album tracks do not share art.
        let album = track.album ?? ""
        let key = track.videoId ?? "\(track.artist)|\(album)|\(track.title)"
        if let hit = covers[key] { return hit }
        guard let apiURL = API.motionArtURL(artist: track.artist, album: album, title: track.title) else {
            return nil
        }
        // Retry a failed fetch: a cold server scrape (Apple lookup)
        // routinely takes longer than one fetch timeout, and a failed
        // fetch is NOT "no animated cover" -- one bad fetch on 3G must
        // not leave a real cover static for the whole song. A
        // definitive "no animated cover" (available == false) is not
        // retried. Nothing is cached as a miss, so a transient "no"
        // never poisons the session either.
        for _ in 0..<3 {
            guard !Task.isCancelled else { return nil }
            if let payload = await MotionPayload.fetch(apiURL) {
                guard payload.available else { return nil }
                let asset = payload.square ?? payload.tall
                guard let hls = asset?.hls else { return nil }
                let poster = payload.square?.poster
                    .flatMap { API.artURL(src: $0.absoluteString, size: 1280) }
                    ?? asset?.poster
                // The mp4 for the asset actually picked: square's mp4
                // when the square asset was picked, else the tall one.
                let mp4 = payload.square != nil ? payload.mp4 : payload.mp4_tall
                let cover = MotionCover(hls: hls, poster: poster, mp4: mp4)
                covers[key] = cover
                return cover
            }
            guard !Task.isCancelled else { return nil }
            try? await Task.sleep(nanoseconds: 5_000_000_000)
        }
        return nil
    }
}

/// Muted, looping video. AVPlayerLayer is used instead of SwiftUI's VideoPlayer
/// because there is no transport UI and the cover has to fill its square
/// without letterboxing.
struct MotionVideo: UIViewRepresentable {
    let url: URL
    let fallback: URL?

    func makeUIView(context: Context) -> MotionLayerView {
        let view = MotionLayerView()
        view.play(url, fallback: fallback)
        return view
    }

    func updateUIView(_ uiView: MotionLayerView, context: Context) {
        uiView.play(url, fallback: fallback)
    }

    static func dismantleUIView(_ uiView: MotionLayerView, coordinator: ()) {
        uiView.stop()
    }

    final class MotionLayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }

        private var player: AVPlayer?
        private var loadedURL: URL?
        private var fallbackURL: URL?
        private var failedURL: URL?
        private var endObserver: NSObjectProtocol?
        private var failObserver: NSObjectProtocol?

        func play(_ url: URL, fallback: URL? = nil) {
            // A URL that already failed on this view goes straight to
            // its fallback: without this, a later SwiftUI update would
            // restart the broken stream and loop forever.
            let target = (url == failedURL && fallback != nil && fallback != url) ? fallback! : url
            let targetFallback = target == url ? fallback : nil
            guard loadedURL != target else {
                player?.play()
                return
            }
            stop()
            loadedURL = target
            fallbackURL = targetFallback
            let item = AVPlayerItem(url: target)
            let player = AVPlayer(playerItem: item)
            player.isMuted = true
            player.actionAtItemEnd = .none
            player.preventsDisplaySleepDuringVideoPlayback = false
            (layer as? AVPlayerLayer)?.player = player
            (layer as? AVPlayerLayer)?.videoGravity = .resizeAspect
            self.player = player
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
            ) { [weak player] _ in
                player?.seek(to: .zero)
                player?.play()
            }
            // The raw Apple HLS is a standard stream and normally plays,
            // but if this phone will not play it, the server-converted
            // mp4 for the same release plays instead of a frozen frame.
            failObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                self.failedURL = self.loadedURL
                if let fallback = self.fallbackURL {
                    self.play(fallback)
                }
            }
            player.play()
        }

        func stop() {
            if let endObserver {
                NotificationCenter.default.removeObserver(endObserver)
                self.endObserver = nil
            }
            if let failObserver {
                NotificationCenter.default.removeObserver(failObserver)
                self.failObserver = nil
            }
            player?.pause()
            player = nil
            (layer as? AVPlayerLayer)?.player = nil
            loadedURL = nil
            fallbackURL = nil
        }

        deinit {
            if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
            if let failObserver { NotificationCenter.default.removeObserver(failObserver) }
        }
    }
}

/// The player's artwork: the still cover, small -- and, for a track
/// with a real animated cover, the motion plays INSIDE this square
/// (1.17dn). Full-screen animated is lockscreen only; in-app the
/// video is the square's content, layered over the static cover so
/// a slow/failed video still shows the art. The small badge in the
/// corner is the one-tap way to turn the animation on or off, so it
/// is never buried in Settings. It only appears when a real cover
/// exists (cover != nil).
struct NowPlayingArtwork: View {
    let track: Track?
    var size: CGFloat
    @Binding var color: Color?
    var cover: MotionCover?
    @State private var connectivity = Connectivity.shared
    /// Motion plays in the square (== NowPlayingView.bigAnimated:
    /// a real cover, animation on, Low Data off, Reduce Motion off).
    var motionActive: Bool = false
    @State private var art = AnimatedArt.shared

    /// The in-app motion source: HLS first on Wi-Fi, server mp4 only
    /// on cellular (1.17dr). Nil when there is no playable source on
    /// this connection (cellular with no mp4).
    private func motionSource(for cover: MotionCover) -> (URL, URL?)? {
        if connectivity.isExpensive {
            guard let mp4 = cover.mp4 else { return nil }
            return (mp4, nil)
        }
        return (cover.hls, cover.mp4)
    }

    var body: some View {
        ZStack {
            HeroArtwork(url: track?.artURL(size: 1280), size: size, color: $color)

            // (1.17dn) Motion in the square: the video fills the
            // square over the static cover. Same source the
            // full-screen background used (hls, mp4 fallback).
            // (1.17dr) Never play raw HLS on cellular: on a metered
            // connection the server mp4 is the only source (HLS is
            // Wi-Fi only). Without an mp4 there is no motion, and
            // the static cover underneath shows instead.
            if motionActive, let cover, let motion = motionSource(for: cover) {
                MotionVideo(url: motion.0, fallback: motion.1)
                    .frame(width: size, height: size)
            }

            if cover != nil {
                VStack {
                    Spacer(minLength: 0)
                    HStack {
                        Spacer(minLength: 0)
                        Button {
                            art.enabled.toggle()
                        } label: {
                            WebIcon(name: .videocam_outline, size: 14)
                                .foregroundStyle(Theme.text)
                                .opacity(art.enabled ? 1 : 0.45)
                                .frame(width: 34, height: 34)
                                .controlGlass(Circle())
                        }
                        .buttonStyle(PlainHit())
                        .accessibilityLabel(art.enabled ? "Turn off animated artwork" : "Turn on animated artwork")
                    }
                }
                .padding(10)
            }
        }
        .frame(width: size, height: size)
        // (1.17dp) The frame is 312pt, exactly the 1.17dh size -- but
        // the motion layer was never clipped to the rounded rect, so
        // on animated tracks (RKS) its square corners stuck out past
        // the still beneath and the art read as bigger than the
        // square. Same corner radius as the still.
        .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .shadow(color: .black.opacity(0.5), radius: 24, y: 14)
    }
}

