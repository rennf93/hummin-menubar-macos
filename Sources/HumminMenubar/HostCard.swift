import AppKit
import SwiftUI
#if canImport(FleetCore)
import FleetCore
#endif

// ---- helpers ---------------------------------------------------------------------

private extension ServerAction {
    var title: String { rawValue.capitalized }
}

private func resultWord(_ r: ActionResult) -> String {
    r.exitCode == -1 ? "\(r.action.title) timed out" : "\(r.action.title) failed (exit \(r.exitCode))"
}

/// The only place a host name picks its icon.
func hostSymbol(_ host: String) -> String {
    switch host {
    case "Mac": return "desktopcomputer"
    case "Laptop": return "laptopcomputer"
    case "NAS": return "externaldrive.connected.to.line.below"
    default: return "cpu"
    }
}

// ---- host card ------------------------------------------------------------------------

struct HostCard: View {
    let store: FleetStore
    let host: String
    let all: [Server]
    let shown: [Server]
    let forceExpanded: Bool
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var expanded: Bool { forceExpanded || store.expandedHosts.contains(host) }
    private static let previewLimit = 3

    var body: some View {
        VStack(spacing: 0) {
            Button(action: toggle) {
                VStack(alignment: .leading, spacing: 12) {
                    titleRow
                    if !expanded && store.lastCheck != nil { runningPreview.transition(.opacity) }
                }
                .padding(Look.cardPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(HostHeaderButtonStyle(hovered: hovered))
            .onHover { hovered = $0 }
            .onDisappear { hovered = false }
            .accessibilityValue(expanded ? "expanded" : "collapsed")

            if expanded {
                VStack(spacing: 0) {
                    ForEach(shown, id: \.id) { server in
                        Divider().padding(.leading, Look.cardPadding)
                        ServerRow(store: store, server: server)
                    }
                }
                .transition(.opacity)
            }
        }
        .glassCard()
    }

    private var titleRow: some View {
        let running = runningCount(all, up: store.up)
        let countText = "\(running) of \(all.count) running"
        return HStack(spacing: 12) {
            Image(systemName: hostSymbol(host))
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.accentColor)
                .frame(width: Look.glyphTile, height: Look.glyphTile)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentColor.opacity(Look.glyphTint)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(host).font(.title3.weight(.semibold)).lineLimit(1)
                if store.exporters[host] != nil {
                    // reserved as soon as an exporter is configured, so the header never changes height when the numbers land
                    Text(store.telemetry[host].map { telemetryLine($0) ?? "-" } ?? " ")
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                        .animation(Motion.hover, value: store.telemetry[host])
                }
            }
            Spacer(minLength: 8)
            StatusRing(running: running, total: all.count, size: 20, lineWidth: 3)
            Text(countText).font(.subheadline).foregroundStyle(.secondary)
                .contentTransition(.numericText())
                .animation(Motion.disclosure, value: countText)
                .lineLimit(1).fixedSize()
            ChevronTile(expanded: expanded, hovered: hovered)
        }
    }

    // Collapsed: what runs here, up to three, then "+N more".
    private var runningPreview: some View {
        let live = all.filter { store.up[$0.id] == true }
        return VStack(alignment: .leading, spacing: 4) {
            if live.isEmpty {
                Text("Nothing running").font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(live.prefix(Self.previewLimit), id: \.id) { server in
                    HStack(spacing: 8) {
                        Circle().fill(Color.green).frame(width: 6, height: 6).accessibilityHidden(true)
                        Text(server.label).font(.callout).lineLimit(1)
                            .accessibilityLabel("\(server.label), running")
                    }
                }
                if live.count > Self.previewLimit {
                    Text("+\(live.count - Self.previewLimit) more").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func toggle() {
        withAnimation(reduceMotion ? nil : Motion.disclosure) {
            if expanded { store.expandedHosts.remove(host) } else { store.expandedHosts.insert(host) }
        }
    }
}

// ---- server row -------------------------------------------------------------------------

private struct StateDot: View {
    let phase: ServerPhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var color: Color {
        switch phase {
        case .running: return .green
        case .stopped: return Color(nsColor: .secondaryLabelColor)
        case .checking: return Color(nsColor: .tertiaryLabelColor)
        case .noResponse: return .clear
        case .pending: return .orange
        }
    }

    var body: some View {
        let dot = Circle().fill(color)
            .overlay { if phase == .noResponse { Circle().strokeBorder(Color.red, lineWidth: 1.5) } }
            .frame(width: 8, height: 8)
            .shadow(color: phase == .running ? .green.opacity(0.55) : .clear, radius: 3)
            .animation(.easeOut(duration: 0.2), value: phase)
        if case .pending = phase, !reduceMotion {
            dot.phaseAnimator([0.35, 1.0]) { v, o in v.opacity(o) } animation: { _ in .easeInOut(duration: 0.8) }
        } else {
            dot
        }
    }
}

private struct ServerRow: View {
    let store: FleetStore
    let server: Server
    @State private var hovered = false
    @FocusState private var focusedAction: ServerAction?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let failed = (store.lastResult[server.id].map { !$0.succeeded } ?? false) && store.pending[server.id] == nil
        let state = rowState(up: store.up[server.id], pending: store.pending[server.id], checked: store.lastCheck != nil)
        let mode = store.modes[server.id]
        let siblings = mutexSiblings(of: server, in: store.servers)
        let also = siblings.isEmpty ? "" : "Also stops: " + siblings.map(\.label).joined(separator: ", ")
        // Warm rows always surface their warm state: cold (default - covers
        // externally started or pre-feature servers), warming-up, warm. Hidden
        // only while a start/stop action is pending, when the state word
        // already says "Starting"/"Stopping".
        let warmLabel: String? = {
            guard server.warm == true else { return nil }
            if store.pending[server.id] != nil { return nil }
            if store.up[server.id] != true { return nil }
            if store.warmState[server.id] == "warming-up" { return "warming up" }
            if store.warmState[server.id] == "warm" { return "warm" }
            return "cold"
        }()
        let caption = [server.port.map { ":\($0)" }, state.stateWord, mode, warmLabel]
            .compactMap { $0 }.joined(separator: " \u{00B7} ")
        // Running and pending rows always show their actions; idle rows on hover or keyboard focus.
        // Hidden by opacity, never removed: the buttons stay in the accessibility tree and focusable.
        let actionsVisible: Bool = {
            switch state.phase {
            case .running, .pending: return true
            default: return hovered || focusedAction != nil
            }
        }()

        HStack(alignment: .top, spacing: 12) {
            StateDot(phase: state.phase).padding(.top, 6)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(modelDisplayName(server.label)).lineLimit(2).accessibilityHidden(true).help(server.label)
                    if let chip = modelChipText(server.label) { Chip(text: chip) }
                    Spacer(minLength: 8)
                    if let modes = server.modes {
                        ModeChip(modes: modes, current: store.pendingMode[server.id] ?? mode ?? "",
                                 pending: store.pendingMode[server.id] != nil) { store.setMode($0, on: server) }
                    }
                }
                HStack(spacing: 8) {
                    Text(caption).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                        .accessibilityLabel("\(server.label), \(server.port.map { "port \($0), " } ?? "")\(state.stateWord)")
                    Spacer(minLength: 8)
                    ZStack(alignment: .trailing) {
                        // Invisible Restart + Stop pair: sizes the slot so the caption never reflows.
                        HStack(spacing: 6) { restart(also: ""); stop }
                            .hidden().accessibilityHidden(true)
                        controls(state, also: also)
                    }
                    .fixedSize()
                    .opacity(actionsVisible ? 1 : 0)
                    .animation(Motion.hover, value: actionsVisible)
                    .animation(Motion.hover, value: state.phase)
                }
                if let r = store.lastResult[server.id], !r.succeeded, store.pending[server.id] == nil {
                    HStack(spacing: 6) {
                        Text(resultWord(r)).foregroundStyle(.red)
                        Button("Show Log") { NSWorkspace.shared.open(logsURL("hummin-menubar-actions.log")) }
                            .buttonStyle(HumminButtonStyle(.secondary, compact: true))
                    }
                    .font(.caption)
                    .transition(.opacity)
                }
            }
        }
        .padding(.horizontal, Look.cardPadding).padding(.vertical, Look.rowPaddingV)
        .animation(reduceMotion ? nil : Motion.disclosure, value: failed)
        .background(Color.primary.opacity(hovered ? Look.rowHover : 0))
        .onHover { hovered = $0 }
        .onDisappear { hovered = false }
        .animation(Motion.hover, value: hovered)
    }

    @ViewBuilder
    private func controls(_ state: RowState, also: String) -> some View {
        if case .pending = state.phase {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small).accessibilityLabel(state.stateWord)
                if state.canStop { stop.focused($focusedAction, equals: .stop) }
            }
            .transition(.opacity)
        } else if state.canStart {
            Button("Start") { store.perform(.start, on: server) }
                .buttonStyle(HumminButtonStyle(.primary, icon: "play.fill", compact: true)).help(also)
                .focused($focusedAction, equals: .start)
                .transition(.opacity)
        } else {
            HStack(spacing: 6) {
                restart(also: also).focused($focusedAction, equals: .restart)
                stop.focused($focusedAction, equals: .stop)
            }
            .transition(.opacity)
        }
    }

    private func restart(also: String) -> some View {
        Button("Restart") { store.perform(.restart, on: server) }
            .buttonStyle(HumminButtonStyle(.secondary, icon: "arrow.clockwise", compact: true)).help(also)
    }

    private var stop: some View {
        Button("Stop") { store.perform(.stop, on: server) }
            .buttonStyle(HumminButtonStyle(.secondary, icon: "stop.fill", iconTint: .red, compact: true))
    }
}
