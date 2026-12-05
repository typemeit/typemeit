import AppKit
import SwiftUI

/// The puff's noise drawn as a halftone: a grid of dots in `ink` whose size
/// follows a slow field that drifts on a seamless loop. Rendered by
/// `dotScreen` in `Puff.metal`, the same source as the dot screen that
/// closes the website. Gaps are clear, so draw it over paper.
struct DotScreenView: View {
    /// Points between dot centres.
    var pitch: Double = 8
    /// Seconds for one loop of the drift.
    var period: Double = 40
    /// Which field; screens side by side differ by seed.
    var seed: Double = 0
    var ink: Color = DesignTokens.Colors.ink

    @State private var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    var body: some View {
        // It drifts slowly, so 20 frames a second is plenty.
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: reduceMotion)) { ctx in
            let t = reduceMotion ? 0 : ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period)
            let phase = Float(t / period * 2 * .pi)
            Color.white
                .visualEffect { content, proxy in
                    content.colorEffect(ShaderLibrary.dotScreen(.float2(proxy.size), .float(Float(pitch)), .float(phase), .float(Float(seed)), .color(ink)))
                }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// A dot screen in the top trailing corner, fading out towards the
    /// middle, behind a window's content: onboarding and the upgrade panel.
    func dotScreenCorner(seed: Double = 0) -> some View {
        background {
            DotScreenView(pitch: 7, seed: seed)
                .opacity(0.45)
                .mask(RadialGradient(colors: [.black, .black.opacity(0.3), .clear], center: .topTrailing, startRadius: 0, endRadius: 240))
        }
    }

    /// A dot screen rising from the bottom of an empty list, in place of
    /// any words, fading out towards the toolbar above it.
    func dotScreenFloor(seed: Double = 0) -> some View {
        background(alignment: .bottom) {
            DotScreenView(pitch: 8, seed: seed)
                .opacity(0.45)
                .mask(LinearGradient(colors: [.clear, .black.opacity(0.5), .black], startPoint: .top, endPoint: .bottom))
                .frame(maxHeight: 320)
        }
    }
}

#if DEBUG
/// The two ways the app lays the dot screen behind a window, live.
struct SquareDotScreenSpecimen: View {
    var body: some View {
        SquareSpecimen {
            SquareSpecimenLine(name: "corner") {
                Color.clear.frame(width: 320, height: 200)
                    .dotScreenCorner()
                    .background(DesignTokens.Colors.paper)
            }
            SquareSpecimenLine(name: "floor") {
                Color.clear.frame(width: 320, height: 200)
                    .dotScreenFloor()
                    .background(DesignTokens.Colors.paper)
            }
        }
    }
}

#Preview("dot screen") { SquareDotScreenSpecimen() }
#endif
