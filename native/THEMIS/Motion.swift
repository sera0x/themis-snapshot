import SwiftUI
import UIKit

/// The web's small motions, ported by their CSS values (app.css):
///   .np-like:active   transform: scale(.86)
///   heartPop          .34s  scale .7 -> 1.22 (55%) -> 1
///   viewIn            .34s  opacity 0 + translateY(12px) -> rest
///   rowIn             .3s   opacity 0 + translateY(7px) -> rest, 18ms stagger
/// All of them stand still when Reduce Motion is on, like the web's
/// prefers-reduced-motion rules.

/// Haptics, one place: a light tap when a control is pressed, so the
/// app answers the finger even before the screen changes.
enum Haptics {
    static func light() {
        let g = UIImpactFeedbackGenerator(style: .light)
        g.prepare()
        g.impactOccurred()
    }
    static func medium() {
        let g = UIImpactFeedbackGenerator(style: .medium)
        g.prepare()
        g.impactOccurred()
    }
    static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}

/// Press feedback: the control shrinks while the finger is down, and gives
/// a light haptic so the tap is felt instantly.
struct PressScale: ButtonStyle {
    var scale: CGFloat = 0.86
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            // The icons are thin strokes inside a 40-44pt frame. Without a
            // content shape only the stroke itself was tappable, so a press
            // that landed beside the glyph did nothing: "press several times".
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.72), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, pressed in
                if pressed { Haptics.light() }
            }
    }
}

/// The heart pops each time `trigger` flips to liked.
struct HeartPop: ViewModifier {
    var trigger: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            content.keyframeAnimator(initialValue: 1.0, trigger: trigger) { view, scale in
                view.scaleEffect(scale)
            } keyframes: { _ in
                KeyframeTrack {
                    LinearKeyframe(0.7, duration: 0.001)
                    CubicKeyframe(1.22, duration: 0.19)
                    CubicKeyframe(1.0, duration: 0.15)
                }
            }
        }
    }
}

/// The full-player like: the heart SPINS once (a full turn) as it
/// fills, with a small SPLASH -- a thin ring that bursts outwards
/// from the heart and fades as it fills. Full player only (the mini
/// player and track rows keep heartPop). Stands still when Reduce
/// Motion is on, like every other motion here.
struct HeartSpinSplash: ViewModifier {
    var trigger: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    struct Values {
        var rotation: Double
        var scale: CGFloat
        var splashScale: CGFloat
        var splashOpacity: Double
    }

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            content.keyframeAnimator(
                initialValue: Values(rotation: 0, scale: 1, splashScale: 0.6, splashOpacity: 0),
                trigger: trigger
            ) { view, v in
                view
                    .rotationEffect(.degrees(v.rotation))
                    .scaleEffect(v.scale)
                    .overlay {
                        Circle()
                            .stroke(Color.white.opacity(0.9), lineWidth: 1.5)
                            .scaleEffect(v.splashScale)
                            .opacity(v.splashOpacity)
                    }
            } keyframes: { _ in
                KeyframeTrack(\.rotation) {
                    CubicKeyframe(360, duration: 0.45)
                }
                KeyframeTrack(\.scale) {
                    LinearKeyframe(0.7, duration: 0.001)
                    CubicKeyframe(1.25, duration: 0.2)
                    CubicKeyframe(1.0, duration: 0.25)
                }
                KeyframeTrack(\.splashScale) {
                    LinearKeyframe(0.6, duration: 0.001)
                    CubicKeyframe(1.7, duration: 0.4)
                }
                KeyframeTrack(\.splashOpacity) {
                    LinearKeyframe(0.9, duration: 0.001)
                    CubicKeyframe(0.9, duration: 0.12)
                    CubicKeyframe(0, duration: 0.28)
                }
            }
        }
    }
}

/// A screen settles in when its tab appears: fade + 12pt rise over .34s.
struct ViewEnter<T: Equatable>: ViewModifier {
    var trigger: T
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            content.keyframeAnimator(initialValue: Enter(opacity: 1, offset: 0), trigger: trigger) { view, v in
                view.opacity(v.opacity).offset(y: v.offset)
            } keyframes: { _ in
                KeyframeTrack(\.opacity) {
                    LinearKeyframe(0, duration: 0.001)
                    CubicKeyframe(1, duration: 0.34)
                }
                KeyframeTrack(\.offset) {
                    LinearKeyframe(12, duration: 0.001)
                    CubicKeyframe(0, duration: 0.34)
                }
            }
        }
    }

    struct Enter { var opacity: Double; var offset: CGFloat }
}

/// A list row settles in once when its screen opens, staggered 18ms a row
/// (capped, like a human would notice, at the first 12 rows).
struct RowIn: ViewModifier {
    var index: Int
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(reduceMotion || shown ? 1 : 0)
            .offset(y: reduceMotion || shown ? 0 : 7)
            .onAppear {
                guard !shown else { return }
                withAnimation(.timingCurve(0.32, 0.72, 0, 1, duration: 0.3)
                    .delay(Double(min(index, 12)) * 0.018)) { shown = true }
            }
    }
}

extension View {
    func heartPop(_ liked: Bool) -> some View { modifier(HeartPop(trigger: liked)) }
    /// Full-player like only: spin + splash as the heart fills.
    func heartSpinSplash(_ liked: Bool) -> some View { modifier(HeartSpinSplash(trigger: liked)) }
    func viewEnter<T: Equatable>(on trigger: T) -> some View { modifier(ViewEnter(trigger: trigger)) }
    func rowIn(_ index: Int) -> some View { modifier(RowIn(index: index)) }
}


/// The web's swipe-right-to-queue (bindSwipe with `visual: true`): the row
/// follows the finger at 0.6x up to 88pt, a "+ Queue" tag shows on the left
/// edge, and releasing after 30pt of mostly-horizontal travel within 0.8s
/// adds the track. Vertical drags are left alone so lists still scroll.


/// SwiftUI's `.plain` button style only hit-tests the drawn pixels of its
/// label, so thin icon strokes and padded text were hard to hit. This is the
/// same look with the whole label frame tappable.
struct PlainHit: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle())
    }
}


extension UIImage {
    /// A centred crop to width/height = `aspect`. Apple requires an animated
    /// artwork's preview image to match the aspect ratio of its key.
    func centerCropped(toAspect aspect: CGFloat) -> UIImage {
        guard let cg = cgImage, aspect > 0 else { return self }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        var rect = CGRect(x: 0, y: 0, width: w, height: h)
        if w / h > aspect {
            let nw = h * aspect
            rect = CGRect(x: (w - nw) / 2, y: 0, width: nw, height: h)
        } else {
            let nh = w / aspect
            rect = CGRect(x: 0, y: (h - nh) / 2, width: w, height: nh)
        }
        guard let out = cg.cropping(to: rect.integral) else { return self }
        return UIImage(cgImage: out, scale: scale, orientation: imageOrientation)
    }

    /// A solid-colour image of the given size. (du/151) The diagnostic
    /// animated-art preview: a solid blue matching the bundled test
    /// video's first frame.
    static func solid(color: UIColor, size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
    }
}
