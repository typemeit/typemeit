import SwiftUI

/// How long the pointer rests on a help chip before its note opens.
private let helpChipHoverRest: Duration = .milliseconds(400)

/// Claude Code's own mark, the "✻" its terminal shows, on whatever Claude
/// does: a question offered, asked or answered.
struct SquareClaudeMark: View {
    var size: CGFloat = 14

    var body: some View {
        Text("✻")
            .font(.system(size: size))
            .accessibilityLabel("claude")
    }
}

/// Claude working, as Claude Code's terminal shows it: the star cycling
/// through its frames and back.
struct SquareClaudeSpinner: View {
    var size: CGFloat = 12
    private static let frames = Array("·✢✳✶✻✽✻✶✳✢")
    private static let frameSeconds = 0.12
    /// Each frame's glyph is a different width; the spinner holds this one.
    var width: CGFloat { size + 2 }

    var body: some View {
        TimelineView(.periodic(from: .now, by: Self.frameSeconds)) { context in
            let tick = Int(context.date.timeIntervalSinceReferenceDate / Self.frameSeconds)
            Text(String(Self.frames[tick % Self.frames.count]))
                .font(.system(size: size))
                .frame(width: width)
        }
        .accessibilityLabel("working")
    }
}

/// A removable chip: the label in mono on an ink-a08 wash, a cross at its end.
struct SquareChip: View {
    let text: String
    var remove: (() -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            Text(text).centredLetters(text)
            if let remove {
                SquareCross(help: "remove \(text)", action: remove, rest: DesignTokens.Colors.ink2)
            }
        }
        .font(Square.mono(Square.controlSize))
        .foregroundStyle(DesignTokens.Colors.ink)
        .padding(.leading, 8)
        .padding(.trailing, remove == nil ? 8 : 2)
        .frame(height: 22)
        .background(DesignTokens.Colors.inkA08)
    }
}

/// A dictionary word: a sparkle first when it was learned from a correction
/// rather than typed in, the word, what else it has been heard as in ink-3,
/// and a cross that forgets it once held, the chip filling as it is.
struct SquareWordChip: View {
    let word: String
    var heardAs: [String] = []
    /// What the correction changed, for the sparkle's tooltip.
    var learnedFrom: String?
    var forget: (() -> Void)?
    /// How far a hold on the cross has got.
    @State private var forgetting = 0.0

    var body: some View {
        HStack(spacing: 6) {
            if let learnedFrom {
                SquareIcon("akar-sparkles", size: 11)
                    .foregroundStyle(DesignTokens.Colors.ink2)
                    .help("learned from a correction: heard “\(learnedFrom)”")
            }
            // On a chip wider than its line the spellings give way first, so
            // the word and the cross stay in view.
            Text(word).lineLimit(1).centredLetters(word).layoutPriority(1)
            if !heardAs.isEmpty {
                let heard = heardAs.joined(separator: ", ")
                Text(heard)
                    .lineLimit(1)
                    .font(Square.mono(11))
                    .foregroundStyle(DesignTokens.Colors.ink3)
                    .centredLetters(heard, size: 11)
                    .help("heard as \(heard)")
            }
            if let forget {
                SquareCross(help: "hold to forget \(word)", action: {}, rest: DesignTokens.Colors.ink3)
                    .squareHold(progress: $forgetting, name: "forget \(word)", perform: forget)
            }
        }
        .font(Square.mono(Square.controlSize))
        .foregroundStyle(DesignTokens.Colors.ink)
        .padding(.leading, 9)
        .padding(.trailing, forget == nil ? 9 : 2)
        .frame(height: 26)
        .background(DesignTokens.Colors.inkA08)
        .squareHoldFill(forgetting)
    }
}

/// A short fact about a row, in mono 11 on an ink-a08 wash.
/// A name that explains itself on hover, for a row of names too many for a
/// ? each.
struct SquareHelpChip: View {
    let text: String
    let help: String
    /// Struck through in ink-3; a click calls `toggle`.
    var off = false
    var toggle: (() -> Void)?
    @State private var hovering = false
    @State private var helpOpen = false

    var body: some View {
        Button { toggle?() } label: {
            Text(text)
                .font(Square.mono(11))
                .strikethrough(off)
                .foregroundStyle(off ? DesignTokens.Colors.ink3 : hovering ? DesignTokens.Colors.ink : DesignTokens.Colors.ink2)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .overlay(Rectangle().strokeBorder(DesignTokens.Colors.ink3.opacity(hovering ? 1 : 0.4), style: StrokeStyle(lineWidth: 1, dash: hovering ? [2, 2] : [])))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .task(id: hovering) {
            helpOpen = false
            guard hovering else { return }
            // The pointer leaving cancels the sleep, which throws.
            guard (try? await Task.sleep(for: helpChipHoverRest)) != nil else { return }
            helpOpen = true
        }
        .accessibilityHint(help)
        .squarePopover(isPresented: $helpOpen) { SquareHelpNote(text: help) }
    }
}

struct SquareTag: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Square.mono(11))
            .foregroundStyle(DesignTokens.Colors.ink2)
            .centredLetters(text, size: 11)
            .padding(.horizontal, 6)
            .frame(height: 20)
            .background(DesignTokens.Colors.inkA08)
    }
}

/// Something that went wrong with a row, said in full ink with nothing
/// behind it, so the button that fixes it is the only thing that looks
/// pressable.
struct SquareFailure: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Square.mono(11))
            .foregroundStyle(DesignTokens.Colors.ink)
    }
}

/// The cross at the end of a chip: 8 pt, in its own small target, going to
/// ink under the pointer.
private struct SquareCross: View {
    let help: String
    let action: () -> Void
    let rest: Color
    @Environment(\.squarePose) private var pose
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            SquareIcon("akar-cross", size: 8)
                .foregroundStyle(pose.hot(hovering) ? DesignTokens.Colors.ink : rest)
                .padding(6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// A square field: the control rule round an SF 13 line, with an icon in
/// front when it searches. Focus takes the edge to ink.
struct SquareField: View {
    let placeholder: String
    @Binding var text: String
    var icon: String?
    /// ⌘F puts the caret in the field.
    var findKey = false
    var onSubmit: () -> Void = {}
    /// Esc; nil leaves esc to the view around the field.
    var onCancel: (() -> Void)?
    @State private var focused = false

    /// An AppKit field sets its text this far below the middle of its box.
    private static let textLift: CGFloat = 1

    var body: some View {
        HStack(spacing: 8) {
            if let icon { SquareIcon(icon, size: 13).foregroundStyle(DesignTokens.Colors.ink3) }
            SquareTextInput(placeholder: placeholder, text: $text, font: Square.appKitSans(13), focused: $focused,
                            onSubmit: onSubmit, onCancel: onCancel)
                .offset(y: -SquareField.textLift)
        }
        .padding(.horizontal, 9)
        .frame(height: SquareButtonStyle.height)
        .overlay(Rectangle().strokeBorder(focused ? DesignTokens.Colors.ink : DesignTokens.Colors.ruleControl, lineWidth: DesignTokens.hairline))
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
        .background {
            if findKey {
                Button("find") { focused = true }
                    .keyboardShortcut("f")
                    .opacity(0)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// A prompt typed over several lines in a hairline box, with what goes in
/// it shown while empty.
struct SquarePromptEditor: View {
    @Binding var text: String
    var placeholder: String?

    var body: some View {
        TextEditor(text: $text)
            .font(Square.sans(13))
            .scrollContentBackground(.hidden)
            .padding(6)
            .frame(minHeight: 72)
            .overlay(alignment: .topLeading) {
                if let placeholder, text.isEmpty {
                    Text(placeholder)
                        .font(Square.sans(13))
                        .foregroundStyle(DesignTokens.Colors.ink3)
                        .padding(.horizontal, 11)
                        .padding(.top, 6)
                        .allowsHitTesting(false)
                }
            }
            .overlay(Rectangle().strokeBorder(DesignTokens.Colors.ruleControl, lineWidth: DesignTokens.hairline))
    }
}

#if DEBUG
struct SquareChipSpecimen: View {
    @State private var words = ["typeme.it", "priya", "parakeet"]

    var body: some View {
        SquareSpecimen {
            SquareSpecimenLine(name: "chip") {
                SquareChip(text: "zoom") {}
                SquareChip(text: "slack")
            }
            SquareSpecimenLine(name: "word") {
                SquareWordChip(word: "typeme.it", heardAs: ["titemere", "type me it"]) {}
                SquareWordChip(word: "priya", heardAs: ["pria"], learnedFrom: "pria") {}
                SquareWordChip(word: "parakeet") {}
            }
            SquareSpecimenLine(name: "try it") {
                ForEach(words, id: \.self) { w in
                    SquareWordChip(word: w) { words.removeAll { $0 == w } }
                }
            }
            SquareSpecimenLine(name: "help chip") {
                SquareHelpChip(text: "list_meetings", help: "lists your meetings, newest first · titles, dates and people, no transcripts")
                SquareHelpChip(text: "add_hook", help: "adds a hook · stays off until you switch it on in hooks")
            }
            SquareSpecimenLine(name: "tag") {
                SquareTag(text: "only your side")
                SquareTag(text: "waiting for the speech model")
            }
            SquareSpecimenLine(name: "failure") {
                SquareFailure(text: "transcription failed")
                Button("retry") {}.buttonStyle(SquareButtonStyle(small: true))
            }
        }
    }
}

struct SquareFieldSpecimen: View {
    @State private var search = ""
    @State private var word = "pyannote"

    var body: some View {
        SquareSpecimen {
            SquareSpecimenLine(name: "search") { SquareField(placeholder: "search", text: $search, icon: "akar-search").frame(width: 220) }
            SquareSpecimenLine(name: "word") { SquareField(placeholder: "add a word, or heard = word", text: $word).frame(width: 360) }
        }
    }
}

#Preview("chip") { SquareChipSpecimen() }
#Preview("field") { SquareFieldSpecimen() }
#endif
