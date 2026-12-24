import AppKit
import SwiftUI
#if canImport(FleetCore)
import FleetCore
#endif

// One server, in its three shapes: a card, a line in a list, a pill on a model. They draw from a ServerInfo and are
// Equatable on what they show, so SwiftUI skips every one that did not change.

/// The only place a host name picks its icon.
func hostSymbol(_ host: String) -> String {
    switch host {
    case "Mac": return "desktopcomputer"
    case "Laptop": return "laptopcomputer"
    case "NAS": return "externaldrive.connected.to.line.below"
    default: return "cpu"
    }
}

func logsURL(_ name: String) -> URL { URL(fileURLWithPath: Config.logsDirectory + "/" + name) }

func joined(_ parts: String?...) -> String { parts.compactMap { $0 }.joined(separator: " \u{00B7} ") }

extension ServerInfo {
    var warmthWord: String? {
        switch warmth {
        case .warm?: return "warm"
        case .warming?: return "warming up"
        case .cold?: return "cold"
        case nil: return nil
        }
    }
    /// "Also stops: ..." for the tooltip of every button that starts the server.
    var startHelp: String { alsoStops.isEmpty ? "" : "Also stops: " + alsoStops.joined(separator: ", ") }
    var stopsNowText: String? { stopsNow.isEmpty ? nil : "starting stops " + stopsNow.joined(separator: ", ") }
}

// ---- pieces ----------------------------------------------------------------------------

struct StateDot: View {
    let info: ServerInfo
    var size: CGFloat = 9
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var color: Color {
        if info.problem != nil, !info.isOn { return Look.bad }
        switch info.state.phase {
        case .running: return Look.good
        case .loading, .pending: return Look.busy
        case .stopped, .checking: return Color(nsColor: .tertiaryLabelColor)
        case .noResponse: return .clear
        }
    }

    var body: some View {
        let dot = Circle().fill(color)
            .overlay { if color == .clear { Circle().strokeBorder(Color.secondary, lineWidth: 1.5) } }
            .frame(width: size, height: size)
            .background { if info.state.phase == .running { Circle().fill(Look.good.opacity(0.18)).padding(-3) } }
            .animation(.easeOut(duration: 0.2), value: info.state.phase)
            .accessibilityHidden(true)
        if info.isOn, info.state.phase != .running, !reduceMotion {
            dot.phaseAnimator([0.35, 1.0]) { v, o in v.opacity(o) } animation: { _ in .easeInOut(duration: 0.8) }
                .geometryGroup() // else the pulse also animates the dot's position after a layout change
        } else {
            dot
        }
    }
}

/// Start or Stop, whichever applies; nothing while it is being stopped.
struct MainAction: View {
    let store: FleetStore
    let info: ServerInfo

    var body: some View {
        if info.state.canStart {
            Button("Start") { store.perform(.start, on: info.server) }.buttonStyle(.start).help(info.startHelp)
                .accessibilityLabel("Start \(info.server.label) on \(info.server.host)")
        } else if info.state.canStop {
            Button("Stop") { store.perform(.stop, on: info.server) }.buttonStyle(.stop)
                .accessibilityLabel("Stop \(info.server.label) on \(info.server.host)")
        }
    }
}

struct CopyAddressButton: View {
    let address: String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(address, forType: .string)
            copied = true
        } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc") }
            .buttonStyle(.iconOnly)
            .help(copied ? "Copied" : "Copy \(address)")
            .accessibilityLabel(copied ? "Address copied" : "Copy address")
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
    }
}

private struct Tag: View {
    let info: ServerInfo

    var body: some View {
        let busy = info.isOn && info.state.phase != .running
        if let text = busy ? info.state.stateWord : info.warmthWord.map({ $0.prefix(1).uppercased() + $0.dropFirst() }) {
            let warm = !busy && info.warmth == .warm, orange = busy || info.warmth == .warming
            Text(text).font(Look.tag).fixedSize()
                .foregroundStyle(warm ? Look.goodText : orange ? Look.busyText : Color.secondary)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(warm ? Look.good.opacity(Look.tint) : Look.fill))
        }
    }
}

// ---- card (Running) ------------------------------------------------------------------------

struct RunningCard: View, Equatable {
    let store: FleetStore
    let info: ServerInfo
    let open: () -> Void
    @State private var hovered = false

    static func == (a: Self, b: Self) -> Bool { a.info == b.info }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                StateDot(info: info)
                Button(action: open) { Text(info.name).font(Look.name).lineLimit(1) }.buttonStyle(.plain).help(info.server.label)
                    .accessibilityLabel("\(info.server.label) on \(info.server.host), \(info.state.stateWord)")
                Spacer(minLength: 4)
                Tag(info: info)
            }
            HStack(spacing: 6) {
                Image(systemName: hostSymbol(info.server.host)).font(.system(size: 11)).accessibilityHidden(true)
                Text(joined(info.server.host + (info.server.port.map { " :\($0)" } ?? ""), info.chip)).lineLimit(1)
            }
            .font(Look.small).monospacedDigit().foregroundStyle(.secondary)
            if let modes = info.server.modes {
                ModeSwitch(modes: modes, current: info.mode ?? "", pending: info.modePending) { store.setMode($0, on: info.server) }
            }
            if let problem = info.problem {
                Text(problem.text).font(Look.small).foregroundStyle(Look.bad).lineLimit(2).help(problem.details)
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                MainAction(store: store, info: info)
                if info.state.canRestart {
                    Button("Restart") { store.perform(.restart, on: info.server) }.buttonStyle(.plainGray).help(info.startHelp)
                        .accessibilityLabel("Restart \(info.server.label) on \(info.server.host)")
                }
                Spacer(minLength: 0)
                if let address = info.address { CopyAddressButton(address: address) }
            }
            .frame(height: 28)
        }
        .padding(.horizontal, 14).padding(.vertical, 13)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .surface()
        .shadow(color: .black.opacity(hovered ? 0.1 : 0.04), radius: hovered ? 8 : 4, y: hovered ? 3 : 1)
        .onHover { hovered = $0 }
        .animation(Motion.hover, value: hovered)
    }
}

// ---- line (lists of servers) ---------------------------------------------------------------

struct ServerLine: View, Equatable {
    let store: FleetStore
    let info: ServerInfo
    var showsHost = false
    var selected = false
    var dismissable = false
    let open: () -> Void
    @State private var hovered = false

    static func == (a: Self, b: Self) -> Bool { a.info == b.info && a.selected == b.selected }

    var body: some View {
        HStack(spacing: 11) {
            StateDot(info: info)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    Button(action: open) { Text(info.name).font(Look.name).lineLimit(1) }.buttonStyle(.plain).help(info.server.label)
                        .accessibilityLabel("\(info.server.label) on \(info.server.host), \(info.state.stateWord)")
                    if let chip = info.chip { Chip(text: chip) }
                }
                Text(joined(showsHost ? info.server.host : info.server.port.map { ":\($0)" }, info.problem?.text ?? info.state.stateWord,
                            info.warmthWord, info.stopsNowText))
                    .font(Look.small).monospacedDigit().lineLimit(1)
                    .foregroundStyle(info.problem == nil ? Color.secondary : Look.bad)
                    .help(info.problem?.details ?? "")
            }
            Spacer(minLength: 8)
            if info.isOn, info.state.phase != .running { ProgressView().controlSize(.small).accessibilityHidden(true) }
            MainAction(store: store, info: info)
            if dismissable {
                Button { store.dismissProblem(info.server) } label: { Image(systemName: "xmark") }.buttonStyle(.iconOnly)
                    .help("Dismiss").accessibilityLabel("Dismiss the error of \(info.server.label)")
            }
        }
        .listRow(selected: selected, hovered: $hovered, open: open)
    }
}

extension View {
    /// Padding, hover, selection and click of a row in a `surface()` list.
    func listRow(selected: Bool, hovered: Binding<Bool>, open: @escaping () -> Void) -> some View {
        padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .background(Rectangle().fill(selected ? Look.selected : hovered.wrappedValue ? Look.fill : .clear))
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
            .onHover { hovered.wrappedValue = $0 }
            .overlay(alignment: .top) { Rectangle().fill(Look.hairline).frame(height: 0.5) }
    }
}

// ---- model row (All models, search) ------------------------------------------------------------

struct ModelInfo: Equatable, Identifiable {
    let group: ModelGroup
    let servers: [ServerInfo]
    var id: String { group.id }
}

struct ModelRow: View, Equatable {
    let model: ModelInfo
    let selected: Bool
    let open: () -> Void
    @State private var hovered = false

    static func == (a: Self, b: Self) -> Bool { a.model == b.model && a.selected == b.selected }

    private var title: some View {
        HStack(spacing: 7) {
            Button(action: open) { Text(model.group.name).font(Look.name).lineLimit(1) }.buttonStyle(.plain)
                .help(model.group.servers[0].label).accessibilityLabel(model.group.servers[0].label)
            if let chip = model.group.chip { Chip(text: chip) }
        }
    }

    private var pills: some View {
        HStack(spacing: 5) {
            ForEach(model.servers) { info in
                let running = info.state.phase == .running
                Button(action: open) {
                    HStack(spacing: 6) {
                        StateDot(info: info, size: 7)
                        Text(info.server.host + (repeated(info) ? " " + (info.server.port.map { ":\($0)" } ?? info.id) : ""))
                            .font(.system(size: 12, weight: running ? .medium : .regular))
                            .foregroundStyle(running ? Look.goodText : Color.secondary)
                    }
                    .padding(.horizontal, 9).frame(height: 24)
                    .background(Capsule().fill(running ? Look.good.opacity(Look.tint) : Look.fill))
                }
                .buttonStyle(.plain)
                .help(info.problem?.text ?? info.state.stateWord)
                .accessibilityLabel("\(info.server.host), \(info.problem?.text ?? info.state.stateWord)")
            }
        }
        .fixedSize()
    }

    private func repeated(_ info: ServerInfo) -> Bool { model.servers.filter { $0.server.host == info.server.host }.count > 1 }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { title.fixedSize(); Spacer(minLength: 8); pills }
            VStack(alignment: .leading, spacing: 6) { title; pills }
        }
        .listRow(selected: selected, hovered: $hovered, open: open)
    }
}
