import AppKit
import SwiftUI

/// The website's smoke, faint, drifting behind a window's content and clear
/// of `clears`. Drawn by `smokeScreen` in `Puff.metal` from the same source
/// as the smoke behind the website's panels; clear where there is no smoke,
/// so draw it over paper.
struct SmokeScreenView: View {
    /// Which smoke; screens side by side differ by seed.
    var seed: Double = 0
    /// Boxes in this view's space that the smoke thins to nothing around.
    var clears: [CGRect] = []
    /// Points from a box over which the smoke thins.
    var fade: Double = 56

    /// Points a second the smoke slides, in a direction picked at random
    /// each time it appears.
    private static let driftSpeed = 18.0

    @Environment(\.self) private var environment
    @State private var opened = Date()
    @State private var heading = Double.random(in: 0..<(2 * .pi))
    @State private var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    var body: some View {
        let boxes = clears.flatMap { [Float($0.minX), Float($0.minY), Float($0.width), Float($0.height)] }
        // The ink's own alpha is passed apart from the opaque ink, so the
        // shader need not know whether SwiftUI premultiplies colours.
        let opacity = DesignTokens.Colors.inkA08.resolve(in: environment).opacity
        // It moves slowly, so 30 frames a second is plenty.
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { ctx in
            let t = reduceMotion ? 0 : ctx.date.timeIntervalSince(opened)
            let flowed = Self.driftSpeed * t
            Color.white
                .colorEffect(ShaderLibrary.smokeScreen(
                    .float(Float(t)), .float2(flowed * cos(heading), flowed * sin(heading)), .float(Float(seed)), .float(Float(fade)),
                    .floatArray(boxes), .color(DesignTokens.Colors.ink), .float(opacity)))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The frames of the views marked `smokeClear()`.
private struct SmokeClearKey: PreferenceKey {
    static let defaultValue: [Anchor<CGRect>] = []
    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) { value += nextValue() }
}

extension View {
    /// Keeps the smoke of an enclosing `smokeBehind()` off this view.
    func smokeClear() -> some View {
        anchorPreference(key: SmokeClearKey.self, value: .bounds) { [$0] }
    }

    /// The website's smoke behind this view, clear of every view inside it
    /// marked `smokeClear()`: onboarding and the upgrade panel.
    func smokeBehind(seed: Double = 0) -> some View {
        backgroundPreferenceValue(SmokeClearKey.self) { anchors in
            GeometryReader { proxy in
                SmokeScreenView(seed: seed, clears: anchors.map { proxy[$0] })
            }
        }
    }
}

#if DEBUG
/// Smoke behind a box with words in it, drifting live and clear of them.
struct SquareSmokeScreenSpecimen: View {
    var body: some View {
        SquareSpecimen {
            SquareSpecimenLine(name: "behind words") {
                Text("words stay clear")
                    .font(DesignTokens.Fonts.body)
                    .foregroundStyle(DesignTokens.Colors.ink2)
                    .smokeClear()
                    .frame(width: 320, height: 200)
                    .smokeBehind()
                    .background(DesignTokens.Colors.paper)
            }
        }
    }
}

#Preview("smoke screen") { SquareSmokeScreenSpecimen() }
#endif
