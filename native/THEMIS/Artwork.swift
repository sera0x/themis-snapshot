import SwiftUI
import UIKit

/// Small memory + disk cache for cover art. Covers are the heaviest thing the
/// app draws and the server already renders them square and cached, so a miss
/// costs one request and a hit costs nothing.
final class ImageStore: @unchecked Sendable {
    static let shared = ImageStore()

    private let memory = NSCache<NSURL, UIImage>()
    private let session: URLSession
    private let directory: URL

    private init() {
        memory.countLimit = 220
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = .shared
        config.httpShouldSetCookies = true
        config.timeoutIntervalForRequest = 20
        session = URLSession(configuration: config)
        // Caches/ is purged by iOS when storage is tight, so covers
        // kept re-downloading on every app launch. Application Support
        // is not purged: once a cover is saved it stays saved.
        directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("art", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// The image already on the device for this URL, if any. Checks
    /// memory then disk and never touches the network, so it is safe to
    /// call on the tap path: a miss returns nil instead of a download.
    func cachedImage(for url: URL?) -> UIImage? {
        guard let url else { return nil }
        if let cached = memory.object(forKey: url as NSURL) { return cached }
        let file = directory.appendingPathComponent(Self.key(url))
        guard let data = try? Data(contentsOf: file), let image = UIImage(data: data) else { return nil }
        memory.setObject(image, forKey: url as NSURL)
        return image
    }

    /// Fetch a URL into the cache in the background, for a screen that is
    /// about to need it (the lyrics picker warming the cover while the
    /// user picks lines). Fire and forget.
    func warm(_ url: URL?) {
        guard let url else { return }
        Task { _ = await self.image(for: url) }
    }

    /// Trim near-black borders (the letterbox bars baked into YouTube
    /// thumbnails) and center-crop to square. A cover that is already
    /// square with no black border comes back unchanged.
    nonisolated static func barTrimmed(_ image: UIImage) -> UIImage {
        guard let cg = image.cgImage else { return image }
        let w = cg.width, h = cg.height
        guard w > 0, h > 0 else { return image }
        guard let ctx = CGContext(data: nil, width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let raw = ctx.data else { return image }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let bytes = raw.bindMemory(to: UInt8.self, capacity: w * h * 4)
        // A pixel is "content" when it is neither near-black nor
        // near-white. Sample across each row/column: a letterbox bar or
        // a white frame is one flat colour across its whole span, so
        // trimming both colours removes black bars and white frames.
        // Real artwork has non-border pixels in every row/column, so
        // it is never trimmed away.
        let samples = 16
        func isContent(_ o: Int) -> Bool {
            let r = bytes[o], g = bytes[o + 1], b = bytes[o + 2]
            let nearBlack = r <= 24 && g <= 24 && b <= 24
            let nearWhite = r >= 231 && g >= 231 && b >= 231
            return !nearBlack && !nearWhite
        }
        func rowHasContent(_ y: Int) -> Bool {
            for i in 0..<samples {
                let x = min(w - 1, i * w / samples)
                if isContent((y * w + x) * 4) { return true }
            }
            return false
        }
        func colHasContent(_ x: Int) -> Bool {
            for i in 0..<samples {
                let y = min(h - 1, i * h / samples)
                if isContent((y * w + x) * 4) { return true }
            }
            return false
        }
        var top = 0
        while top < h && !rowHasContent(top) { top += 1 }
        var bottom = h - 1
        while bottom > top && !rowHasContent(bottom) { bottom -= 1 }
        var left = 0
        while left < w && !colHasContent(left) { left += 1 }
        var right = w - 1
        while right > left && !colHasContent(right) { right -= 1 }
        // Nothing but black: leave it alone rather than cropping to nothing.
        guard bottom > top, right > left else { return image }
        // (du/155) Trim the bars only — do NOT force a square. The old
        // code took min(w,h) and cut a centered square, so a wide cover
        // lost its edges (the "still art is cropped" report). Keep the
        // natural aspect; the player letterboxes with scaledToFit.
        let cw = right - left + 1, ch = bottom - top + 1
        guard cw != w || ch != h || left != 0 || top != 0,
              let cropped = cg.cropping(to: CGRect(x: left, y: top, width: cw, height: ch)) else {
            return image
        }
        return UIImage(cgImage: cropped, scale: image.scale, orientation: image.imageOrientation)
    }

    func image(for url: URL?) async -> UIImage? {
        guard let url else { return nil }
        if let cached = memory.object(forKey: url as NSURL) { return cached }
        let file = directory.appendingPathComponent(Self.key(url))
        if let data = try? Data(contentsOf: file), let raw = UIImage(data: data) {
            // An old disk copy may be the raw letterboxed thumbnail: repair
            // it once and re-save the bar-trimmed copy.
            let image = Self.barTrimmed(raw)
            memory.setObject(image, forKey: url as NSURL)
            if image !== raw, let fixed = image.jpegData(compressionQuality: 0.92) {
                try? fixed.write(to: file, options: .atomic)
            }
            return image
        }
        // (du/155) maxresdefault.jpg 404s for some videos (Limerence);
        // hqdefault.jpg usually exists for the same video. Retry once
        // with hqdefault before giving up, so the art isn't a grey square.
        var fetchURL = url
        var fetched: (Data, URLResponse)? = try? await session.data(from: fetchURL)
        if fetched == nil || !((fetched!.1 as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true) {
            let abs = url.absoluteString
            if abs.contains("/maxresdefault.jpg"),
               let hq = URL(string: abs.replacingOccurrences(of: "/maxresdefault.jpg", with: "/hqdefault.jpg")) {
                fetchURL = hq
                fetched = try? await session.data(from: fetchURL)
            }
        }
        guard let (data, response) = fetched,
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
              let raw = UIImage(data: data) else { return nil }
        let image = Self.barTrimmed(raw)
        memory.setObject(image, forKey: url as NSURL)
        if let fixed = image.jpegData(compressionQuality: 0.92) {
            try? fixed.write(to: file, options: .atomic)
        } else {
            try? data.write(to: file, options: .atomic)
        }
        return image
    }

    private static func key(_ url: URL) -> String {
        // (du/155) v2: pre-v2 entries were saved square-cropped by
        // squareTrimmed, and the cropped edges are unrecoverable from the
        // file. Bump the version so they re-download full-frame once.
        let raw = "v2:" + url.absoluteString
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in raw.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }
}

/// Cover image with a flat placeholder, so a shelf never reflows while art
/// arrives and never shows a spinner over a track.
struct Artwork: View {
    let url: URL?
    /// Tried in order when `url` fails: the server's /artwork 404s for some
    /// videos, which left a flat black square instead of the cover.
    var fallbacks: [URL?] = []
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Theme.surfaceHi
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            }
        }
        .clipped()
        .task(id: url) {
            var loaded: UIImage?
            for candidate in [url] + fallbacks {
                if Task.isCancelled { return }
                if let found = await ImageStore.shared.image(for: candidate) { loaded = found; break }
            }
            if !Task.isCancelled { withAnimation(.easeOut(duration: 0.26)) { image = loaded } }
        }
    }
}
