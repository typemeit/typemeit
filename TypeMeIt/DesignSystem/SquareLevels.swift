import SwiftUI

/// A meeting being recorded, as a square of cells the fingerprint's size: a
/// level meter, the microphone in the left half in ink and the call in the
/// right half in a cloud hue, each column one recent moment and the newest
/// beside the middle. A room has no call side, so the microphone fills the
/// square, newest on the right.
struct SquareLevels: View {
    /// Columns across, and cells up each column.
    static let columns = 10

    /// 0...1, oldest first; only the last few are drawn.
    let you: [Double]
    /// The call's levels, oldest first; nil for a room.
    let call: [Double]?
    let side: CGFloat
    var callColour = Color(nsColor: CloudColor.coral.color)

    var body: some View {
        Canvas { context, _ in draw(in: &context) }
            .frame(width: side, height: side)
            .accessibilityElement()
            .accessibilityLabel("recording")
    }

    private func draw(in context: inout GraphicsContext) {
        let n = SquareLevels.columns
        let cell = side / CGFloat(n)
        let half = n / 2
        for column in 0..<n {
            let (level, colour): (Double, Color)
            if let call {
                // Each half runs outward from the middle, newest first.
                level = column < half ? SquareLevels.sample(you, back: half - 1 - column) : SquareLevels.sample(call, back: column - half)
                colour = column < half ? DesignTokens.Colors.ink : callColour
            } else {
                level = SquareLevels.sample(you, back: n - 1 - column)
                colour = DesignTokens.Colors.ink
            }
            let lit = max(1, Int((min(max(level, 0), 1) * Double(n)).rounded()))
            for row in 0..<n {
                let rect = CGRect(x: CGFloat(column) * cell, y: CGFloat(row) * cell, width: cell, height: cell)
                context.fill(Path(rect), with: .color(n - 1 - row < lit ? colour : DesignTokens.Colors.inkA04))
            }
        }
    }

    /// The level `back` samples before the newest; silence past the start.
    private static func sample(_ levels: [Double], back: Int) -> Double {
        let index = levels.count - 1 - back
        return levels.indices.contains(index) ? levels[index] : 0
    }
}

#if DEBUG
/// An invented call: you, then the call, then both at once. Talk turns the
/// meter on its side; a room has the microphone alone.
struct SquareLevelsSpecimen: View {
    private static let tick = Duration.milliseconds(100)
    /// Ticks in one person's turn.
    private static let turn = 30

    @State private var t = 0
    @State private var you: [Double] = []
    @State private var call: [Double] = []

    var body: some View {
        SquareSpecimen {
            SquareSpecimenLine(name: "call") {
                HStack(spacing: 16) {
                    SquareLevels(you: you, call: call, side: 60)
                    SquareLevels(you: you, call: call, side: 30)
                }
            }
            SquareSpecimenLine(name: "room") {
                HStack(spacing: 16) {
                    SquareLevels(you: you, call: nil, side: 60)
                    SquareLevels(you: you, call: nil, side: 30)
                }
            }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: SquareLevelsSpecimen.tick)
                t += 1
                let speaking = (t / SquareLevelsSpecimen.turn) % 3
                you = Array((you + [level(talking: speaking != 1)]).suffix(SquareLevels.columns))
                call = Array((call + [level(talking: speaking != 0)]).suffix(SquareLevels.columns))
            }
        }
    }

    /// A voice's syllables, or the floor of a quiet line.
    private func level(talking: Bool) -> Double {
        talking ? 0.3 + 0.7 * abs(sin(Double(t) * 0.7)) * (0.6 + 0.4 * sin(Double(t) * 0.13)) : 0.05
    }
}

#Preview("levels") { SquareLevelsSpecimen() }
#endif
