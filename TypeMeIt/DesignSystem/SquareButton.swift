import SwiftUI

/// The square button: a mono label on an ink outline. Primary fills with the
/// slab, quiet drops the outline, and disabled goes to ink-3 on a rule
/// outline whatever its kind. Under the pointer an outline or quiet button
/// takes an ink-a08 wash, ink-a12 held, and quiet goes to ink; a filled one
/// fades its fill to 84%, 72% held. On a slab surface every kind but quiet
/// fills with on-slab, and quiet washes with on-slab. Held, every kind
/// shrinks a little (`squarePress`).
///
/// An icon goes in as a `Label`, with the icon a `SquareIcon` of 12.
struct SquareButtonStyle: ButtonStyle {
    enum Kind { case outline, primary, quiet }
    var kind: Kind = .outline
    /// For a button inside a line of text, such as stop in the sidebar.
    var small = false

    static let height: CGFloat = 26
    static let smallHeight: CGFloat = 24
    /// On-slab's opacity on the slab, under the pointer and held.
    static let slabHover = 0.16
    static let slabPressed = 0.24

    /// A filled button's fill under the pointer and held.
    static func fill(_ fill: Color, hot: Bool, down: Bool) -> Color {
        fill.opacity(down ? 0.72 : hot ? 0.84 : 1)
    }

    /// What a part with no fill of its own washes with on the slab.
    static func slabWash(hot: Bool, down: Bool) -> Color {
        guard hot || down else { return .clear }
        return DesignTokens.Colors.onSlab.opacity(down ? slabPressed : slabHover)
    }

    func makeBody(configuration: Configuration) -> some View {
        SquareButtonLabel(configuration: configuration, kind: kind, small: small)
    }
}

private struct SquareButtonLabel: View {
    let configuration: ButtonStyleConfiguration
    let kind: SquareButtonStyle.Kind
    let small: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.squarePose) private var pose
    @Environment(\.squareOnSlab) private var onSlab
    @State private var hovering = false

    private var size: CGFloat { small ? 11 : Square.controlSize }
    private var hot: Bool { enabled && pose.hot(hovering) }
    private var down: Bool { enabled && pose.down(configuration.isPressed) }
    private var inverse: Bool { onSlab && kind != .quiet }

    var body: some View {
        configuration.label
            .labelStyle(SquareButtonLabelStyle())
            .environment(\.squareLabelLift, Square.drop(shortLetters: false, size: size))
            .font(Square.mono(size))
            .lineLimit(1)
            .centredLowercase(size: size)
            .foregroundStyle(foreground)
            .padding(.horizontal, small ? 9 : 10)
            .frame(height: small ? SquareButtonStyle.smallHeight : SquareButtonStyle.height)
            .background(Rectangle().fill(background))
            .overlay(Rectangle().strokeBorder(border, lineWidth: DesignTokens.hairline))
            .contentShape(Rectangle())
            .squarePress(down)
            .onHover { hovering = $0 }
    }

    private var foreground: Color {
        if !enabled { return DesignTokens.Colors.ink3 }
        if inverse { return DesignTokens.Colors.slab }
        switch kind {
        case .outline: return DesignTokens.Colors.ink
        case .primary: return DesignTokens.Colors.onSlab
        case .quiet:
            if onSlab { return DesignTokens.Colors.onSlab }
            return hot ? DesignTokens.Colors.ink : DesignTokens.Colors.ink2
        }
    }

    private var background: Color {
        guard enabled else { return .clear }
        if inverse || kind == .primary {
            return SquareButtonStyle.fill(inverse ? DesignTokens.Colors.onSlab : DesignTokens.Colors.slab, hot: hot, down: down)
        }
        if onSlab { return SquareButtonStyle.slabWash(hot: hot, down: down) }
        return down ? DesignTokens.Colors.inkA12 : hot ? DesignTokens.Colors.inkA08 : .clear
    }

    private var border: Color {
        if !enabled { return kind == .quiet ? .clear : DesignTokens.Colors.rule }
        if inverse { return .clear }
        switch kind {
        case .outline: return DesignTokens.Colors.ink
        case .primary, .quiet: return .clear
        }
    }
}

private struct SquareButtonLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 7) {
            configuration.icon
            configuration.title
        }
    }
}

/// A line of a list on the slab: the wash a quiet button takes there, across
/// the line. `hot` comes from the line, which also shows its pointer state.
struct SquareSlabLineStyle: ButtonStyle {
    let hot: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(SquareButtonStyle.slabWash(hot: hot, down: configuration.isPressed))
    }
}

/// A square icon button: ink-2, and under the pointer ink on an ink-a08
/// square; held, ink-a12 and a little smaller. Disabled fades to 40%.
struct SquareIconButtonStyle: ButtonStyle {
    var side: CGFloat = 26
    /// A hairline box, for an icon that is one of a prompt's actions.
    var bordered = false

    func makeBody(configuration: Configuration) -> some View {
        SquareIconButtonBody(configuration: configuration, side: side, bordered: bordered)
    }
}

private struct SquareIconButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let side: CGFloat
    let bordered: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.squarePose) private var pose
    @Environment(\.squareOnSlab) private var onSlab
    @State private var hovering = false

    private var hot: Bool { enabled && pose.hot(hovering) }
    private var down: Bool { enabled && pose.down(configuration.isPressed) }

    var body: some View {
        configuration.label
            .foregroundStyle(foreground)
            .frame(width: side, height: side)
            .background(Rectangle().fill(wash))
            .overlay { if bordered { Rectangle().strokeBorder(foreground, lineWidth: DesignTokens.hairline) } }
            .opacity(enabled ? 1 : 0.4)
            .contentShape(Rectangle())
            .squarePress(down)
            .onHover { hovering = $0 }
    }

    private var foreground: Color {
        if onSlab { return DesignTokens.Colors.onSlab }
        return hot ? DesignTokens.Colors.ink : DesignTokens.Colors.ink2
    }

    private var wash: Color {
        if onSlab { return SquareButtonStyle.slabWash(hot: hot, down: down) }
        return down ? DesignTokens.Colors.inkA12 : hot ? DesignTokens.Colors.inkA08 : .clear
    }
}

#if DEBUG
struct SquareButtonSpecimen: View {
    var body: some View {
        SquareSpecimen {
            SquareSpecimenLine(name: "try it") { kinds }
            SquareSpecimenLine(name: "disabled") { kinds.disabled(true) }
            SquareSpecimenLine(name: "with icon") {
                Button {} label: { Label { Text("copy") } icon: { SquareIcon("akar-copy", size: 12) } }
                    .buttonStyle(SquareButtonStyle())
                Button {} label: { Label { Text("share") } icon: { SquareIcon("akar-share-box", size: 12) } }
                    .buttonStyle(SquareButtonStyle(kind: .primary))
            }
            SquareSpecimenLine(name: "small") {
                Button("show") {}.buttonStyle(SquareButtonStyle(small: true))
                Button("stop") {}.buttonStyle(SquareButtonStyle(kind: .primary, small: true))
            }
            SquareSpecimenLine(name: "on slab") {
                HStack(spacing: 6) {
                    Button("show") {}.buttonStyle(SquareButtonStyle())
                    Button("install") {}.buttonStyle(SquareButtonStyle(kind: .primary))
                }
                .padding(8)
                .background(DesignTokens.Colors.slab)
                .environment(\.squareOnSlab, true)
            }
        }
    }

    private var kinds: some View {
        HStack(spacing: 10) {
            Button("show") {}.buttonStyle(SquareButtonStyle())
            Button("stop") {}.buttonStyle(SquareButtonStyle(kind: .primary))
            Button("cancel") {}.buttonStyle(SquareButtonStyle(kind: .quiet))
        }
    }
}

struct SquareIconButtonSpecimen: View {
    var body: some View {
        SquareSpecimen {
            SquareSpecimenLine(name: "try it") { icons }
            SquareSpecimenLine(name: "disabled") { icons.disabled(true) }
            SquareSpecimenLine(name: "on slab") {
                HStack(spacing: 4) { icons }
                    .padding(6)
                    .background(DesignTokens.Colors.slab)
                    .environment(\.squareOnSlab, true)
            }
        }
    }

    private var icons: some View {
        HStack(spacing: 4) {
            ForEach(["akar-copy", "akar-pencil", "akar-trash-can", "akar-cross"], id: \.self) { name in
                Button {} label: { SquareIcon(name, size: name == "akar-cross" ? 10 : 14) }
                    .buttonStyle(SquareIconButtonStyle())
            }
        }
    }
}

#Preview("button") { SquareButtonSpecimen() }
#Preview("icon button") { SquareIconButtonSpecimen() }
#endif

/// Hands work to Claude: an outline button with Claude Code's mark before
/// its label, or the mark alone as an icon button where there is no room.
/// Under the pointer the mark takes Claude's orange.
struct SquareClaudeButton: View {
    let title: String
    var iconOnly = false
    let action: () -> Void
    @Environment(\.squareOnSlab) private var onSlab
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    var body: some View {
        let mark = SquareClaudeMark(size: Square.controlSize)
            .foregroundStyle(hovering && enabled ? DesignTokens.Colors.claude : onSlab ? DesignTokens.Colors.onSlab : DesignTokens.Colors.ink)
        Group {
            if iconOnly {
                Button(action: action) { mark }
                    .buttonStyle(SquareIconButtonStyle())
                    .help(title)
                    .accessibilityLabel(title)
            } else {
                Button(action: action) { Label { Text(title) } icon: { mark } }
                    .buttonStyle(SquareButtonStyle())
            }
        }
        .onHover { hovering = $0 }
    }
}
