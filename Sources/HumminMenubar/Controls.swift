import AppKit
import SwiftUI

// ---- tokens ------------------------------------------------------------------------

private func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
    func color(_ rgb: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb >> 16 & 0xFF) / 255, green: CGFloat(rgb >> 8 & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
    return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? color(dark) : color(light) })
}

/// Colors and sizes every view shares. The accent is the app's own: with a red system accent, Start looked like an error.
/// Red means Stop or a failure, green running, orange on its way. A color never stands without a word.
enum Look {
    static let accent = adaptive(0x4450C4, 0xAAB3FF)
    static let onAccent = adaptive(0xFFFFFF, 0x14162B)
    static let good = adaptive(0x1F9D4D, 0x3FD477)
    static let goodText = adaptive(0x0F6B32, 0x7BE6A3)
    static let busy = adaptive(0xE07A00, 0xFFAB40)
    static let busyText = adaptive(0x8F4B00, 0xFFC37A)
    static let bad = adaptive(0xCF2031, 0xFF7B83)
    static let onBad = adaptive(0xFFFFFF, 0x2A0A0D)
    static let window = adaptive(0xFBFBFC, 0x1C1D20)
    static let card = adaptive(0xFFFFFF, 0x282A2E)

    static let hairline = Color.primary.opacity(0.1)
    static let fill = Color.primary.opacity(0.055)
    static let fillHover = Color.primary.opacity(0.1)
    static let selected = accent.opacity(0.14)
    static let tint = 0.12 // a tone as a background

    static let sidebar: CGFloat = 196
    static let details: CGFloat = 300
    static let bar: CGFloat = 56
    static let page: CGFloat = 16
    static let cardRadius: CGFloat = 14
    static let cardMin: CGFloat = 214
    static let gap: CGFloat = 12

    static let title = Font.system(size: 17, weight: .semibold)
    static let heading = Font.system(size: 14, weight: .semibold)
    static let name = Font.system(size: 14, weight: .semibold)
    static let small = Font.system(size: 12)
    static let tag = Font.system(size: 11, weight: .medium)
}

enum Motion {
    static let disclosure = Animation.timingCurve(0.33, 1, 0.68, 1, duration: 0.25)
    static let press = Animation.spring(response: 0.22, dampingFraction: 0.6)
    static let hover = Animation.easeOut(duration: 0.15)
}

// ---- surfaces ------------------------------------------------------------------------

extension View {
    /// The white (or dark gray) rounded surface cards and lists sit on.
    func surface() -> some View {
        let shape = RoundedRectangle(cornerRadius: Look.cardRadius, style: .continuous)
        return background(Look.card, in: shape).clipShape(shape).overlay(shape.strokeBorder(Look.hairline, lineWidth: 0.5))
    }
}

/// The system's own sidebar material.
struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context _: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        return view
    }
    func updateNSView(_: NSVisualEffectView, context _: Context) {}
}

/// As many equal columns as fit, every card as tall as the tallest in its row. A layout instead of LazyVGrid: each
/// card keeps its identity and glides to its new place when a server starts or stops.
struct CardGrid: Layout {
    private func columns(_ width: CGFloat) -> (count: Int, width: CGFloat) {
        let count = max(1, Int((width + Look.gap) / (Look.cardMin + Look.gap)))
        return (count, max(0, (width - Look.gap * CGFloat(count - 1)) / CGFloat(count)))
    }

    func makeCache(subviews _: Subviews) -> [CGFloat: [CGFloat]] { [:] }
    func updateCache(_ cache: inout [CGFloat: [CGFloat]], subviews _: Subviews) { cache = [:] }

    /// Row heights per card width, measured once per layout pass.
    private func rowHeights(_ subviews: Subviews, _ width: CGFloat, _ cache: inout [CGFloat: [CGFloat]]) -> [CGFloat] {
        let c = columns(width)
        if let known = cache[c.width] { return known }
        let heights = stride(from: 0, to: subviews.count, by: c.count).map { first in
            subviews[first..<min(first + c.count, subviews.count)]
                .map { $0.sizeThatFits(ProposedViewSize(width: c.width, height: nil)).height }.max() ?? 0
        }
        cache[c.width] = heights
        return heights
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGFloat: [CGFloat]]) -> CGSize {
        // SwiftUI also asks with an infinite width ("how wide could you be?") while the details slide in
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 640
        let heights = rowHeights(subviews, width, &cache)
        return CGSize(width: width, height: heights.reduce(0, +) + Look.gap * CGFloat(max(0, heights.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache: inout [CGFloat: [CGFloat]]) {
        let c = columns(bounds.width)
        var y = bounds.minY
        for (row, height) in rowHeights(subviews, bounds.width, &cache).enumerated() {
            for column in 0..<c.count where row * c.count + column < subviews.count {
                subviews[row * c.count + column].place(
                    at: CGPoint(x: bounds.minX + CGFloat(column) * (c.width + Look.gap), y: y), anchor: .topLeading,
                    proposal: ProposedViewSize(width: c.width, height: height))
            }
            y += height + Look.gap
        }
    }
}

// ---- small pieces -------------------------------------------------------------------------

/// Quant and size, e.g. "9B \u{00B7} Q4_0". Hidden from VoiceOver: the full label already says it.
struct Chip: View {
    let text: String

    var body: some View {
        Text(text).font(Look.tag).monospacedDigit().foregroundStyle(.secondary)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Capsule().fill(Look.fill))
            .fixedSize()
            .accessibilityHidden(true)
    }
}

/// A thin bar; orange above 85%. Decoration: the numbers are always next to it or in its tooltip.
struct MemoryBar: View {
    let fraction: Double
    var height: CGFloat = 4
    var color = Color.secondary

    var body: some View {
        Capsule().fill(Look.fillHover)
            .overlay(alignment: .leading) {
                GeometryReader { geo in
                    Capsule().fill(fraction > 0.85 ? Look.busy : color).frame(width: max(height, geo.size.width * fraction))
                }
            }
            .frame(height: height)
            .accessibilityHidden(true)
    }
}

// ---- buttons -----------------------------------------------------------------------

struct HumminButtonStyle: ButtonStyle {
    enum Role { case primary, secondary, danger, icon }
    let role: Role
    var icon: String?
    var iconTint: Color?
    var trailingIcon: String?

    init(_ role: Role, icon: String? = nil, iconTint: Color? = nil, trailingIcon: String? = nil) {
        self.role = role; self.icon = icon; self.iconTint = iconTint; self.trailingIcon = trailingIcon
    }

    func makeBody(configuration: Configuration) -> some View { ButtonBody(configuration: configuration, style: self) }
}

extension ButtonStyle where Self == HumminButtonStyle {
    static var start: HumminButtonStyle { HumminButtonStyle(.primary, icon: "play.fill") }
    static var stop: HumminButtonStyle { HumminButtonStyle(.secondary, icon: "stop.fill", iconTint: Look.bad) }
    static var plainGray: HumminButtonStyle { HumminButtonStyle(.secondary) }
    static var iconOnly: HumminButtonStyle { HumminButtonStyle(.icon) }
}

private struct ButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let style: HumminButtonStyle

    private static let height: CGFloat = 28
    private static let radius: CGFloat = 8

    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pressed: Bool { configuration.isPressed && enabled }
    private var hot: Bool { hovered && enabled }

    private var fill: Color {
        switch style.role {
        case .primary: return Look.accent.opacity(pressed ? 0.75 : hot ? 0.88 : 1)
        case .danger: return Look.bad.opacity(pressed ? 0.75 : hot ? 0.88 : 1)
        case .secondary: return Color.primary.opacity(pressed ? 0.15 : hot ? 0.1 : 0.06)
        case .icon: return Color.primary.opacity(pressed ? 0.15 : hot ? 0.08 : 0)
        }
    }

    private var ink: Color {
        switch style.role {
        case .primary: return Look.onAccent
        case .danger: return Look.onBad
        case .secondary: return .primary
        case .icon: return hot ? .primary : .secondary
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        content
            .foregroundStyle(ink)
            .background(shape.fill(fill))
            .overlay {
                if focused {
                    RoundedRectangle(cornerRadius: Self.radius + 3, style: .continuous)
                        .stroke(Look.accent.opacity(0.7), lineWidth: 2).padding(-3)
                }
            }
            .contentShape(shape)
            .scaleEffect(pressed && !reduceMotion ? 0.96 : 1)
            .opacity(enabled ? 1 : 0.4)
            .animation(Motion.hover, value: hot)
            .animation(Motion.press, value: pressed)
            .onHover { hovered = $0 }
            .onDisappear { hovered = false }
    }

    @ViewBuilder
    private var content: some View {
        if style.role == .icon {
            configuration.label.font(.system(size: 13, weight: .medium)).frame(width: Self.height, height: Self.height)
        } else {
            HStack(spacing: 6) {
                if let icon = style.icon {
                    Image(systemName: icon).font(.system(size: 9, weight: .semibold)).foregroundStyle(style.iconTint ?? ink)
                }
                configuration.label.font(.system(size: 13, weight: .medium)).fixedSize()
                if let icon = style.trailingIcon {
                    Image(systemName: icon).font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 11).frame(height: Self.height)
        }
    }
}

// ---- mode switch ---------------------------------------------------------------------

/// Up to three modes side by side, more in a menu.
struct ModeSwitch: View {
    let modes: [String]
    let current: String
    let pending: Bool
    let onSelect: (String) -> Void

    var body: some View {
        Group {
            if modes.count <= 3 {
                HStack(spacing: 0) {
                    ForEach(modes, id: \.self) { mode in
                        Button { if mode != current { onSelect(mode) } } label: {
                            Text(mode).font(.system(size: 12, weight: mode == current ? .medium : .regular))
                                .foregroundStyle(mode == current ? .primary : .secondary)
                                .padding(.horizontal, 10).frame(height: 24)
                                .background {
                                    if mode == current {
                                        RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Look.card).shadow(color: .black.opacity(0.15), radius: 1, y: 1)
                                    }
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(mode == current ? .isSelected : [])
                    }
                }
                .padding(2)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Look.fill))
            } else {
                Menu {
                    ForEach(modes, id: \.self) { mode in
                        Button { onSelect(mode) } label: {
                            if mode == current { Label(mode, systemImage: "checkmark") } else { Text(mode) }
                        }
                    }
                } label: { Text(current.isEmpty ? "Mode" : current) }
                    .menuStyle(.button).menuIndicator(.hidden)
                    .buttonStyle(HumminButtonStyle(.secondary, trailingIcon: "chevron.up.chevron.down"))
            }
        }
        .fixedSize()
        .disabled(pending)
        .opacity(pending ? 0.6 : 1)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mode")
    }
}

// ---- search ------------------------------------------------------------------------

struct SearchField: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    let onMove: (Int) -> Void // arrow keys walk the results while you type

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Search models", text: $text).textFieldStyle(.plain).focused(focused)
                .onKeyPress(.downArrow) { onMove(1); return .handled }
                .onKeyPress(.upArrow) { onMove(-1); return .handled }
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10).frame(height: 30)
        .background(shape.fill(Look.fill))
        .overlay(shape.strokeBorder(Look.accent, lineWidth: 2).opacity(focused.wrappedValue ? 1 : 0))
        .animation(Motion.hover, value: focused.wrappedValue)
    }
}
