import SwiftUI

/// The Liquid Glass rim for THEMIS's glass surfaces: almost nothing.
/// The white top specular from 1.17db is gone -- the user could still
/// see the white edge on every glass surface, so the stroke is deleted,
/// not dimmed. What remains is a near-invisible top wash (white 0.02,
/// lens only, behind the content) so the lens still has a hint of light
/// from above without any visible line. No colour anywhere; the glass
/// itself is clear (glassEffect .clear).
///
/// It only draws in glass mode (Theme.glass); classic mode is untouched.
/// The overlay never takes touches, so the rim can never cover a button
/// again. `wash` is true only where the rim sits behind the content
/// (the tab lens); on bars and pills the wash would veil the text and
/// icons, so those pass `wash: false` and get nothing at all now.
struct PrismWarpGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    var wash: Bool = true

    func body(content: Content) -> some View {
        content
            // Near-invisible top wash: a soft white wash spreading from
            // the top across the surface. Only where the rim is behind
            // the content; elsewhere it would veil text and icons.
            // 0.02 is a hint of light, not an edge -- there is no
            // stroke anywhere in this modifier any more. (1.17dg: the
            // 0.04 wash was still part of the gloss the user reported.)
            .overlay {
                if Theme.glass, wash {
                    shape
                        .fill(
                            LinearGradient(
                                gradient: Gradient(colors: [
                                    Color.white.opacity(0.02),
                                    Color.white.opacity(0.0)
                                ]),
                                startPoint: .top,
                                endPoint: .center
                            )
                        )
                        .allowsHitTesting(false)
                }
            }
    }
}
