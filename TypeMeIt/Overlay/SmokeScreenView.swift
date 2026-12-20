import AppKit
import SwiftUI

/// The website's smoke, faint, drifting behind a window's content and clear
/// of `clears`. Drawn by `smokeScreen` in `Puff.metal` from the same source
/// as the smoke behind the website's panels; clear where there is no smoke,
/// so draw it over paper. When `clears` change, as on the next onboarding
/// step, the clearing fades over to them and the smoke keeps drifting.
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
    /// Seconds the clearing takes to fade over to new `clears`.
    private static let settle = DesignTokens.Duration.n4

    /// A layout of boxes to keep clear, and when it arrived.
    private struct Layout {
        var boxes: [CGRect]
        var since: Date
    }

    @Environment(\.self) private var environment
    @State private var opened = Date()
    @State private var heading = Double.random(in: 0..<(2 * .pi))
    @State private var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    /// The layouts the clearing is fading between, oldest first; empty until
    /// `clears` first change.
    @State private var fading: [Layout] = []

    var body: some View {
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
                    .floatArray(layouts(at: ctx.date)), .color(DesignTokens.Colors.ink), .float(opacity)))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: clears) { was, now in
            let date = Date()
            var kept = (fading.isEmpty ? [Layout(boxes: was, since: .distantPast)] : fading) + [Layout(boxes: now, since: date)]
            // Layouts before the newest fully faded-in one no longer show.
            if let settled = kept.lastIndex(where: { Self.progress(since: $0.since, at: date) == 1 }) { kept.removeFirst(settled) }
            fading = kept
        }
    }

    /// How far a layout that arrived at `since` has faded in at `date`, eased:
    /// 0 on arrival, exactly 1 once `settle` has passed.
    private static func progress(since: Date, at date: Date) -> Double {
        let elapsed = date.timeIntervalSince(since) / settle
        return elapsed >= 1 ? 1 : UnitCurve.easeInOut.value(at: max(0, elapsed))
    }

    /// The layouts as `smokeScreen` reads them: each layout's share of the
    /// clearing at `date`, its box count, then its boxes. The newest takes
    /// its progress and leaves the rest to those before it, so the shares
    /// sum to 1 and the clearing never jumps, however often `clears` change.
    private func layouts(at date: Date) -> [Float] {
        var unclaimed = 1.0
        var packed: [Float] = []
        for layout in (fading.isEmpty ? [Layout(boxes: clears, since: .distantPast)] : fading).reversed() where unclaimed > 0 {
            let share = unclaimed * (reduceMotion ? 1 : Self.progress(since: layout.since, at: date))
            packed += [Float(share), Float(layout.boxes.count)] + layout.boxes.flatMap { [Float($0.minX), Float($0.minY), Float($0.width), Float($0.height)] }
            unclaimed -= share
        }
        return packed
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
/// A click moves the words to the other corner, and the clearing follows.
struct SquareSmokeScreenSpecimen: View {
    @State private var moved = false

    var body: some View {
        SquareSpecimen {
            SquareSpecimenLine(name: "behind words") {
                Text("words stay clear")
                    .font(DesignTokens.Fonts.body)
                    .foregroundStyle(DesignTokens.Colors.ink2)
                    .smokeClear()
                    .padding(24)
                    .frame(width: 320, height: 200, alignment: moved ? .bottomTrailing : .topLeading)
                    .smokeBehind()
                    .background(DesignTokens.Colors.paper)
                    .contentShape(Rectangle())
                    .onTapGesture { moved.toggle() }
            }
        }
    }
}

#Preview("smoke screen") { SquareSmokeScreenSpecimen() }
#endif
