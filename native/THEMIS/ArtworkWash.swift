import SwiftUI
import UIKit
import CoreImage

extension UIImage {
    /// The dominant colour of a cover, used as the soft wash behind the now
    /// playing screen and playlist headers. Downsampled first: averaging a
    /// 1200 px cover is wasted work for one colour.
    var averageColor: Color? {
        guard let input = CIImage(image: self) else { return nil }
        let filter = CIFilter(name: "CIAreaAverage", parameters: [
            kCIInputImageKey: input,
            kCIInputExtentKey: CIVector(cgRect: input.extent),
        ])
        guard let output = filter?.outputImage else { return nil }
        var bitmap = [UInt8](repeating: 0, count: 4)
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        context.render(output,
                       toBitmap: &bitmap,
                       rowBytes: 4,
                       bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8,
                       colorSpace: CGColorSpaceCreateDeviceRGB())
        let r = Double(bitmap[0]) / 255
        let g = Double(bitmap[1]) / 255
        let b = Double(bitmap[2]) / 255
        // Lift very dark covers so the wash reads as colour, not as mud.
        let lift = max(0.34, max(r, max(g, b)))
        let scale = lift > 0 ? min(1.6, 0.52 / max(0.001, (r + g + b) / 3)) : 1
        return Color(red: min(1, r * scale), green: min(1, g * scale), blue: min(1, b * scale))
    }
}

/// Vertical wash of cover colour into the black ground. It is the only place
/// the app takes colour from content instead of the single white accent, and it
/// stays under 30% so text contrast never depends on the artwork.
struct ArtworkWash: View {
    let color: Color?

    var body: some View {
        LinearGradient(
            colors: [
                (color ?? Theme.surface).opacity(0.42),
                (color ?? Theme.surface).opacity(0.16),
                // (1.17do) Restored 1.17dh: opaque at the bottom. The
                // dj 0.55 stop existed to let the blurred cover show
                // through where the transport dock sat -- both the
                // blurred backdrop and the dock are gone now, so the
                // wash fades into the background as it did before.
                Theme.bg,
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.45), value: color)
    }
}

/// Big square cover used by playlist headers and the now playing screen.
struct HeroArtwork: View {
    let url: URL?
    var size: CGFloat
    @Binding var color: Color?

    var body: some View {
        ZStack {
            Theme.surfaceHi
            if let image = loaded {
                // Day 1: fill the square (center-crop), the way Apple
                // Music and Spotify do. scaledToFit letterboxed wide
                // YouTube thumbnails with dark bands top and bottom
                // ("Art still like this"); barTrimmed already removed
                // the baked-in bars, so the fill crop only trims the
                // thumbnail's side edges.
                Image(uiImage: image).resizable().scaledToFill()
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        .shadow(color: .black.opacity(0.5), radius: 24, y: 14)
        .task(id: url) {
            guard let image = await ImageStore.shared.image(for: url) else { return }
            loaded = image
            color = image.averageColor
        }
    }

    @State private var loaded: UIImage?
}
