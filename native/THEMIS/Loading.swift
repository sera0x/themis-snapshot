import SwiftUI

/// The web player never shows a spinner in a list: it draws the shape of the
/// content and sweeps a highlight across it. That is what this reproduces, so
/// waiting looks like the app loading rather than a different app.
struct Shimmer: ViewModifier {
    @State private var phase: CGFloat = -0.4

    func body(content: Content) -> some View {
        content
            .overlay {
                GeometryReader { geo in
                    LinearGradient(
                        colors: [.clear, Color.white.opacity(0.075), .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: max(120, geo.size.width * 0.55))
                    .offset(x: phase * geo.size.width * 1.9)
                }
                .allowsHitTesting(false)
                .clipped()
            }
            .onAppear {
                phase = -0.4
                withAnimation(.linear(duration: 1.25).repeatForever(autoreverses: false)) {
                    phase = 1.1
                }
            }
    }
}

extension View {
    func shimmer() -> some View { modifier(Shimmer()) }
}

/// One grey placeholder shape.
struct SkeletonBlock: View {
    var width: CGFloat?
    var height: CGFloat = 12
    var radius: CGFloat = 5
    var fill: Color = Theme.surface

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(fill)
            .frame(width: width, height: height)
    }
}

/// A track row with its cover, title, artist and length still loading.
struct SkeletonTrackRow: View {
    var body: some View {
        HStack(spacing: 12) {
            SkeletonBlock(width: 48, height: 48, radius: 6, fill: Theme.surfaceHi)
            VStack(alignment: .leading, spacing: 7) {
                SkeletonBlock(width: 168, height: 12)
                SkeletonBlock(width: 104, height: 10)
            }
            Spacer(minLength: 8)
            SkeletonBlock(width: 30, height: 10)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 7)
    }
}

/// A stack of placeholder rows for a list that is still loading.
struct SkeletonTracks: View {
    var count: Int = 7

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { i in
                SkeletonTrackRow()
                    .opacity(1 - Double(i) * 0.07)
                if i < count - 1 {
                    Rectangle().fill(Theme.hairline)
                        .frame(height: 1)
                        .padding(.leading, 78)
                }
            }
        }
        .shimmer()
    }
}

/// Placeholder shelf: a header and three covers.
struct SkeletonShelf: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SkeletonBlock(width: 148, height: 16)
                .padding(.horizontal, 18)
            HStack(spacing: 14) {
                ForEach(0..<3, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 8) {
                        SkeletonBlock(width: 148, height: 148, radius: Theme.radius,
                                      fill: Theme.surfaceHi)
                        SkeletonBlock(width: 112, height: 11)
                        SkeletonBlock(width: 74, height: 10)
                    }
                }
            }
            .padding(.horizontal, 18)
        }
        .shimmer()
    }
}

/// Placeholder grid of playlist tiles.
struct SkeletonGrid: View {
    var count: Int = 6

    private let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

    var body: some View {
        LazyVGrid(columns: columns, spacing: 18) {
            ForEach(0..<count, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 8) {
                    SkeletonBlock(height: 158, radius: Theme.radius, fill: Theme.surfaceHi)
                    SkeletonBlock(width: 110, height: 11)
                    SkeletonBlock(width: 64, height: 10)
                }
            }
        }
        .padding(.horizontal, 18)
        .shimmer()
    }
}

/// The three little bars the web player animates on the row that is queued or
/// playing. Used where a spinner would look foreign: buffering a track.
struct EqBars: View {
    var color: Color = .white
    var height: CGFloat = 11
    var animated: Bool = true

    @State private var tall = false

    var body: some View {
        HStack(alignment: .bottom, spacing: 2.5) {
            ForEach(0..<3, id: \.self) { i in
                Capsule()
                    .fill(color)
                    .frame(width: 2.5,
                           height: animated
                               ? (tall ? height : height * (0.3 + 0.14 * CGFloat(i)))
                               : height * 0.45)
                    .animation(
                        animated
                            ? .easeInOut(duration: 0.34 + Double(i) * 0.11)
                                .repeatForever(autoreverses: true)
                            : nil,
                        value: tall
                    )
            }
        }
        .frame(height: height)
        .onAppear {
            guard animated else { return }
            tall = true
        }
    }
}

/// Small pill that says a track is ready offline.
struct OfflineBadge: View {
    var body: some View {
        WebIcon(name: .download_outline, size: 12)
            .foregroundStyle(Theme.dim)
            .accessibilityLabel("Downloaded")
    }
}
