import AppKit
import SwiftUI
#if canImport(FleetCore)
import FleetCore
#endif

// ---- helpers ---------------------------------------------------------------------

func logsURL(_ name: String) -> URL {
    URL(fileURLWithPath: Config.logsDirectory + "/" + name)
}

private func configFolder(_ store: FleetStore) -> URL {
    let dir = store.configPath.map { URL(fileURLWithPath: $0).deletingLastPathComponent() }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/hummin-menubar")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func checkedText(_ last: Date?, now: Date) -> String {
    guard let last else { return "Not checked yet" }
    let s = Int(now.timeIntervalSince(last))
    if s < 2 { return "Checked just now" }
    return s < 60 ? "Checked \(s) s ago" : "Checked \(s / 60) min ago"
}

/// Two equal columns, row-major, each row as tall as its taller card, cards top-aligned.
/// A layout instead of LazyVGrid or stacked HStacks: every card keeps its identity and animates to its new
/// position when a card above it resizes or the filter regroups the cards.
private struct TwoColumnLayout: Layout {
    let spacing: CGFloat

    private func columnWidth(_ proposal: ProposedViewSize) -> CGFloat {
        max(0, ((proposal.width ?? 640) - spacing) / 2)
    }

    private func rowHeights(_ subviews: Subviews, columnWidth: CGFloat) -> [CGFloat] {
        stride(from: 0, to: subviews.count, by: 2).map { first in
            subviews[first..<min(first + 2, subviews.count)]
                .map { $0.sizeThatFits(ProposedViewSize(width: columnWidth, height: nil)).height }.max() ?? 0
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let heights = rowHeights(subviews, columnWidth: columnWidth(proposal))
        return CGSize(width: proposal.width ?? 640, height: heights.reduce(0, +) + spacing * CGFloat(max(0, heights.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = columnWidth(proposal)
        var y = bounds.minY
        for (row, height) in rowHeights(subviews, columnWidth: width).enumerated() {
            for column in 0..<2 where row * 2 + column < subviews.count {
                subviews[row * 2 + column].place(at: CGPoint(x: bounds.minX + CGFloat(column) * (width + spacing), y: y),
                                                 anchor: .topLeading, proposal: ProposedViewSize(width: width, height: nil))
            }
            y += height + spacing
        }
    }
}

// ---- root --------------------------------------------------------------------------

struct FleetView: View {
    @Bindable var store: FleetStore
    var onClose: () -> Void = {}
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            topBar
            if let error = store.configError { banner(error) }
            list
            footer
        }
        .frame(minWidth: 860, minHeight: 520)
        .background(GlassBackdrop())
        .background(shortcuts)
    }

    // Cmd-F and Esc live in hidden buttons so they work wherever focus is.
    private var shortcuts: some View {
        ZStack {
            Button("Find") { searchFocused = true }.keyboardShortcut("f", modifiers: .command)
            Button("Close") { if store.query.isEmpty { onClose() } else { store.query = "" } }
                .keyboardShortcut(.cancelAction)
        }
        .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
    }

    private var topBar: some View {
        let running = runningCount(store.servers, up: store.up)
        let summary = store.servers.isEmpty ? "No servers"
            : fleetSummary(total: store.servers.count, running: running, checked: store.lastCheck != nil)
        return HStack(spacing: 16) {
            StatusRing(running: running, total: store.servers.count, size: 32, lineWidth: 5)
            VStack(alignment: .leading, spacing: 2) {
                Text(summary).font(.title2.weight(.semibold))
                    .contentTransition(.numericText())
                    .animation(Motion.disclosure, value: summary)
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text(checkedText(store.lastCheck, now: ctx.date)).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 16)
            // fixed slot: the spinner appearing must not push the search field
            ZStack { if store.checking { ProgressView().controlSize(.small) } }.frame(width: 16, height: 16)
            SearchField(text: $store.query, focused: $searchFocused).frame(width: 260)
            Button { store.refresh(force: true) } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(HumminIconButtonStyle())
                .keyboardShortcut("r", modifiers: .command)
                .help("Refresh (\u{2318}R)")
                .accessibilityLabel("Refresh")
        }
        .padding(.horizontal, Look.page).padding(.top, Look.gridGap).padding(.bottom, Look.gridGap)
    }

    private func banner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
            Text(message).font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            Button("Reveal Config Folder") { NSWorkspace.shared.open(configFolder(store)) }
                .buttonStyle(HumminButtonStyle(.secondary))
        }
        .padding(12)
        .background(Color.red.opacity(0.12), in: .rect(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, Look.page).padding(.bottom, Look.gridGap)
    }

    private var list: some View {
        let groups = Dictionary(grouping: store.servers, by: \.host)
        let searching = !store.query.trimmingCharacters(in: .whitespaces).isEmpty
        let cards: [(host: String, all: [Server], shown: [Server])] =
            orderedHosts(hostOrder: store.hostOrder, servers: store.servers).compactMap { host in
                let all = groups[host] ?? []
                let shown = all.filter { matches($0, query: store.query) }
                return shown.isEmpty ? nil : (host, all, shown)
            }
        return ScrollView {
            VStack(spacing: Look.gridGap) {
                if searching && cards.isEmpty {
                    Text("No servers match \u{201C}\(store.query)\u{201D}")
                        .foregroundStyle(.secondary).padding(.top, 40)
                }
                TwoColumnLayout(spacing: Look.gridGap) {
                    ForEach(cards, id: \.host) { card in
                        HostCard(store: store, host: card.host, all: card.all, shown: card.shown, forceExpanded: searching)
                    }
                }
            }
            .padding(.horizontal, Look.page).padding(.bottom, Look.page)
            .animation(reduceMotion ? nil : Motion.disclosure, value: store.query)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Image(systemName: "gearshape").foregroundStyle(.secondary).accessibilityHidden(true)
            Text(store.configPath ?? "No config loaded")
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
            Spacer()
            Button {
                if let p = store.configPath { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) }
                else { NSWorkspace.shared.open(configFolder(store)) }
            } label: { Text("Reveal Config") }
                .buttonStyle(HumminButtonStyle(.quiet, icon: "folder"))
            Button {
                let log = logsURL("hummin-menubar-actions.log")
                if FileManager.default.fileExists(atPath: log.path) { NSWorkspace.shared.activateFileViewerSelecting([log]) }
                else { NSWorkspace.shared.open(URL(fileURLWithPath: Config.logsDirectory)) }
            } label: { Text("Open Logs") }
                .buttonStyle(HumminButtonStyle(.quiet, icon: "doc.text"))
        }
        .padding(.horizontal, Look.page).padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}
