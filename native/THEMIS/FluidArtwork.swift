import CoreGraphics
import UIKit

/// Fluid artwork, STATIC ONLY (1.17dm): when a song has no Apple animated
/// cover, the Fluid look comes back as one still image rendered from its
/// static cover -- no video, no motion, no looping render. The old Fluid
/// (deleted in 1.17dg) rendered this same draw into a 30-frame looping
/// mp4 (breathing zoom + drift); the user does not want motion for
/// tracks without a real cover, so only the mid-breath frame is rendered
/// now, once per track, in memory only.
///
/// The still is the cover drawn to fill a square (1:1) frame, centred,
/// at the old loop's mid-breath zoom: the frame the lock screen shows,
/// and the in-app stage art for tracks without a real cover. One
/// CoreGraphics draw of an already-downloaded cover, so there is
/// nothing to cache on disk and nothing to re-render.
enum FluidArtwork {
    /// One still Fluid frame for this cover, or nil when it cannot be
    /// built. `aspect` is width/height (1.0 square, the pre-1.17dg
    /// sizing; 0.75 tall 3:4 for the lock screen).
    static func still(for image: UIImage, aspect: CGFloat = 1.0) -> UIImage? {
        let longSide: CGFloat = 1080
        let width = aspect >= 1 ? Int(longSide) : Int(longSide * aspect)
        let height = aspect >= 1 ? Int(longSide / aspect) : Int(longSide)
        guard let cg = image.cgImage else { return nil }
        // Mid-breath frame of the old loop: scale 1.00 -> 1.12 -> 1.00
        // with the drift back to zero, so the frame is centred and at
        // the most zoomed point of the breath.
        let scale: CGFloat = 1.12
        let imgAspect = CGFloat(cg.width) / CGFloat(cg.height)
        let frameAspect = CGFloat(width) / CGFloat(height)
        var drawW: CGFloat, drawH: CGFloat
        if imgAspect > frameAspect {
            drawH = CGFloat(height) * scale
            drawW = drawH * imgAspect
        } else {
            drawW = CGFloat(width) * scale
            drawH = drawW / imgAspect
        }
        let x = (CGFloat(width) - drawW) / 2
        let y = (CGFloat(height) - drawH) / 2
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        return renderer.image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            // Orientation-aware UIImage draw (1.17dn): the raw cgImage
            // draw flipped the still 180 deg -- the square HeroArtwork
            // renders the UIImage and is upright, the still must match.
            image.draw(in: CGRect(x: x, y: y, width: drawW, height: drawH))
        }
    }
}
