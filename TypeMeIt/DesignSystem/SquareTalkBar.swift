import SwiftUI

/// How much of a meeting's talking one speaker did: a bar on a faint track,
/// in their fingerprint colour. While the speakers are found the call's bar
/// is cut into segments that shuffle the cloud hues, as the call's cells in
/// the fingerprint do. Under Reduce Motion the segments hold still in ink-3.
struct SquareTalkBar: View {
    enum Fill: Equatable {
        case colour(Color)
        case shuffling
    }

    static let height: CGFloat = 6
    /// Where a shuffling bar is cut, as fractions of its length.
    private static let cuts: [Double] = [0, 0.18, 0.37, 0.55, 0.78, 1]

    /// 0...1 of the track.
    let share: Double
    let fill: Fill

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: SquareFingerprint.shuffleTime, paused: fill != .shuffling || reduceMotion)) { timeline in
            Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(DesignTokens.Colors.inkA08))
                let length = size.width * min(max(share, 0), 1)
                switch fill {
                case .colour(let colour):
                    context.fill(Path(CGRect(x: 0, y: 0, width: length, height: size.height)), with: .color(colour))
                case .shuffling:
                    let frame = SquareFingerprint.shuffleFrame(at: timeline.date)
                    let cuts = SquareTalkBar.cuts
                    for segment in cuts.indices.dropLast() {
                        let x = (length * cuts[segment]).rounded(), end = (length * cuts[segment + 1]).rounded()
                        let colour = reduceMotion ? DesignTokens.Colors.ink3 : SquareFingerprint.shuffledHue(segment, frame: frame)
                        context.fill(Path(CGRect(x: x, y: 0, width: end - x, height: size.height)), with: .color(colour))
                    }
                }
            }
        }
        .frame(height: SquareTalkBar.height)
        .accessibilityHidden(true)
    }
}

#if DEBUG
/// Invented people and their share of the talking. Find speakers to watch
/// the call's bar shuffle colours, then split into each person.
struct SquareTalkBarSpecimen: View {
    private static let people: [(name: String, share: Double, hue: CloudColor?)] =
        [("You", 0.31, nil), ("Robin", 0.38, .coral), ("Sam", 0.21, .sky), ("Alex", 0.10, .mint)]
    private static let tick = Duration.milliseconds(100)
    private static let findSteps = 30

    @State private var finding: Int?

    var body: some View {
        SquareSpecimen {
            SquareSpecimenLine(name: "people") {
                VStack(alignment: .leading, spacing: 8) {
                    if finding == nil {
                        ForEach(SquareTalkBarSpecimen.people, id: \.name) { person in
                            row(person.name, person.share, .colour(person.hue.map { Color(nsColor: $0.color) } ?? DesignTokens.Colors.ink))
                        }
                    } else {
                        let you = SquareTalkBarSpecimen.people[0].share
                        row("You", you, .colour(DesignTokens.Colors.ink))
                        row("Them", 1 - you, .shuffling)
                    }
                    Button("find speakers") { finding = 0 }
                        .buttonStyle(SquareButtonStyle(small: true))
                        .disabled(finding != nil)
                }
            }
        }
        .task(id: finding == nil) {
            while let step = finding, !Task.isCancelled {
                try? await Task.sleep(for: SquareTalkBarSpecimen.tick)
                finding = step + 1 < SquareTalkBarSpecimen.findSteps ? step + 1 : nil
            }
        }
    }

    /// A person as the meeting page's rail lays one out.
    private func row(_ name: String, _ share: Double, _ fill: SquareTalkBar.Fill) -> some View {
        HStack(spacing: 10) {
            Text(name)
                .font(Square.mono(12))
                .foregroundStyle(DesignTokens.Colors.ink)
                .frame(width: 96, alignment: .leading)
            SquareTalkBar(share: share, fill: fill)
                .frame(width: 160)
            Text("\(Int((share * 100).rounded()))%")
                .font(Square.mono(11))
                .monospacedDigit()
                .foregroundStyle(DesignTokens.Colors.ink2)
                .frame(width: 34, alignment: .trailing)
        }
    }
}

#Preview("talk bar") { SquareTalkBarSpecimen() }
#endif
