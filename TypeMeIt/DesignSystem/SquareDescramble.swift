import SwiftUI

/// Text that arrives scrambled and settles from the left: every character
/// not yet reached shows a random one that changes each frame, and the real
/// characters fill in at an even pace. It is laid out as the real text from
/// the first frame, so nothing reflows while it settles. A meeting's summary
/// arrives this way. Under Reduce Motion, or with `arriving` false, the text
/// is simply there.
struct SquareDescramble: View {
    let text: String
    let font: Font
    /// False shows the text at once, as when a page opens on a finished meeting.
    var arriving = true

    /// How long the whole text takes to settle.
    static let duration: TimeInterval = 1.6
    /// How long a scrambled character holds before it changes.
    static let frameTime: TimeInterval = 0.03

    @State private var started: Date?
    @State private var settled = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let still = settled || !arriving || reduceMotion
        TimelineView(.animation(minimumInterval: SquareDescramble.frameTime, paused: still || started == nil)) { timeline in
            let elapsed = started.map { timeline.date.timeIntervalSince($0) } ?? 0
            Text(text)
                .font(font)
                .textRenderer(Scramble(characters: Array(text), font: font,
                                       progress: still ? 1 : elapsed / SquareDescramble.duration,
                                       frame: Int(elapsed / SquareDescramble.frameTime)))
        }
        .task {
            guard !still else { return }
            started = .now
            try? await Task.sleep(for: .seconds(SquareDescramble.duration))
            settled = true
        }
    }

    private struct Scramble: TextRenderer {
        /// What a character not yet reached may show.
        private static let charset = Array("abcdefghijklmnopqrstuvwxyz0123456789@#$%^*()&+={}|:;<>?~")

        let characters: [Character]
        let font: Font
        /// 0...1 of the characters settled, from the left.
        let progress: Double
        let frame: Int

        func draw(layout: Text.Layout, in context: inout GraphicsContext) {
            let slices = layout.flatMap { line in line.flatMap { run in run } }
            let settled = Int(min(max(progress, 0), 1) * Double(slices.count))
            guard settled < slices.count else {
                for slice in slices { context.draw(slice) }
                return
            }
            // A glyph per character in plain text, so a space stays a space;
            // where they don't line up every unsettled glyph scrambles.
            let byCharacter = slices.count == characters.count
            let charset = Scramble.charset.map { context.resolve(Text(String($0)).font(font)) }
            for (index, slice) in slices.enumerated() {
                if index < settled {
                    context.draw(slice)
                } else if !(byCharacter && characters[index].isWhitespace) {
                    let glyph = charset[SquarePixel.pick(index, frame: frame, of: charset.count)]
                    context.draw(glyph, at: slice.typographicBounds.rect.origin, anchor: .topLeading)
                }
            }
        }
    }
}

#if DEBUG
/// A meeting's summary landing on its page: land to watch it settle.
struct SquareDescrambleSpecimen: View {
    private static let summary = "The launch moves from the 8th to the 15th so the new pricing can be tested first. Sam sends the revised numbers on Friday."

    @State private var landings = 0

    var body: some View {
        SquareSpecimen {
            SquareSpecimenLine(name: "summary") {
                VStack(alignment: .leading, spacing: 12) {
                    SquareDescramble(text: SquareDescrambleSpecimen.summary, font: Square.sans(15), arriving: landings > 0)
                        .lineSpacing(6)
                        .foregroundStyle(DesignTokens.Colors.ink)
                        .frame(width: 420, alignment: .leading)
                        .id(landings)
                    Button("land") { landings += 1 }
                        .buttonStyle(SquareButtonStyle(small: true))
                }
            }
        }
    }
}

#Preview("descramble") { SquareDescrambleSpecimen() }
#endif
