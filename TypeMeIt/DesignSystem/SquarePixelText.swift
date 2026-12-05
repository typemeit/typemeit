import AppKit
import SwiftUI

/// Monospaced text that turns to pixels, on one line, while what replaces it
/// is written: its characters break into blocks of 2 pt dither in a
/// scattered order and the blocks flicker; when the new text lands it comes
/// out of the blocks from the left, the row of blocks growing or shrinking
/// to its length. A meeting's title does this while its summary is written.
/// Under Reduce Motion the blocks hold still and the new text lands at once.
struct SquarePixelText: View {
    let text: String
    /// True while the replacement is being written.
    let writing: Bool
    let size: CGFloat
    var tracking: CGFloat = 0

    /// How long a block's density holds before it flickers to another.
    private static let flickerTime: Duration = .milliseconds(200)
    /// The densities a block flickers between, of 16: light, half, heavy, solid.
    private static let levels = [4, 8, 12, 16]

    /// The characters laid out while the text is in pixels; empty otherwise.
    @State private var glyphs: [Character] = []
    /// Which of them are drawn as blocks.
    @State private var blocks: Set<Int> = []
    @State private var frame = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if glyphs.isEmpty {
                Text(text)
            } else {
                // One line while in pixels: the blocks are laid out along it.
                Text(String(glyphs.indices.map { blocks.contains($0) ? " " : glyphs[$0] }))
                    .lineLimit(1)
                    .overlay(alignment: .topLeading) { blockLayer }
                    .accessibilityLabel(text)
            }
        }
        .font(Square.mono(size))
        .tracking(tracking)
        .task(id: writing) {
            if writing { await breakUp() } else if !glyphs.isEmpty { await resolve() }
        }
    }

    private var blockLayer: some View {
        let font = Square.appKitMono(size)
        let advance = ("0" as NSString).size(withAttributes: [.font: font]).width + tracking
        let cell: CGFloat = 2
        // A block is a whole number of dither cells, a cell short of the
        // character's slot so neighbours stay apart, and cap-height tall,
        // standing on the baseline.
        let columns = max(1, Int((advance - cell) / cell)), rows = max(1, Int(font.capHeight / cell))
        let top = font.ascender - CGFloat(rows) * cell
        return Canvas { context, _ in
            var path = Path()
            for index in blocks {
                let level = SquarePixelText.levels[SquarePixel.pick(index, frame: frame, of: SquarePixelText.levels.count)]
                let x = (CGFloat(index) * advance).rounded()
                for row in 0..<rows {
                    for column in 0..<columns where SquarePixel.inked(column: column, row: row, level: level) {
                        path.addRect(CGRect(x: x + CGFloat(column) * cell, y: top + CGFloat(row) * cell, width: cell, height: cell))
                    }
                }
            }
            context.fill(path, with: .color(DesignTokens.Colors.ink3))
        }
        .allowsHitTesting(false)
    }

    /// Breaks the text into blocks, a few a frame in a scattered order, then
    /// flickers them until the writing ends.
    private func breakUp() async {
        glyphs = Array(text)
        let order = glyphs.indices.filter { !glyphs[$0].isWhitespace }.sorted { ($0 * 7) % glyphs.count < ($1 * 7) % glyphs.count }
        if reduceMotion {
            blocks = Set(order)
            return
        }
        blocks = []
        var next = order[...]
        let completed = await SquarePixel.run {
            blocks.formUnion(next.prefix(2))
            next = next.dropFirst(2)
            frame += 1
            return !next.isEmpty
        }
        guard completed else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: SquarePixelText.flickerTime)
            frame += 1
        }
    }

    /// Brings the new text out of the blocks from the left, a character a frame.
    private func resolve() async {
        let target = Array(text)
        let start = glyphs.count
        guard !reduceMotion, !target.isEmpty else {
            glyphs = []
            blocks = []
            return
        }
        var shown = 0
        let completed = await SquarePixel.run {
            shown += 1
            let length = max(shown, start + (target.count - start) * shown / target.count)
            glyphs = Array(target.prefix(shown)) + Array(repeating: "0", count: length - shown)
            blocks = Set((shown..<length).filter { $0 >= target.count || !target[$0].isWhitespace })
            frame += 1
            return shown < target.count
        }
        if completed {
            glyphs = []
            blocks = []
        }
    }
}

#if DEBUG
/// A meeting's title while its summary is written: summarise to watch the
/// name break into pixels, flicker, and the new title come out of them.
struct SquarePixelTextSpecimen: View {
    private static let name = "Weekly sync"
    private static let written = "Launch moves to the 15th"
    private static let writingTime = Duration.seconds(3)

    @State private var title = name
    @State private var writing = false

    var body: some View {
        SquareSpecimen {
            SquareSpecimenLine(name: "meeting title") {
                VStack(alignment: .leading, spacing: 12) {
                    SquarePixelText(text: title, writing: writing, size: 24, tracking: -0.6)
                        .foregroundStyle(DesignTokens.Colors.ink)
                        .frame(width: 420, alignment: .leading)
                    Button("summarise") {
                        title = SquarePixelTextSpecimen.name
                        writing = true
                    }
                    .buttonStyle(SquareButtonStyle(small: true))
                    .disabled(writing)
                }
            }
        }
        .task(id: writing) {
            guard writing else { return }
            try? await Task.sleep(for: SquarePixelTextSpecimen.writingTime)
            title = SquarePixelTextSpecimen.written
            writing = false
        }
    }
}

#Preview("pixel text") { SquarePixelTextSpecimen() }
#endif
