import AppKit
import SwiftUI
#if canImport(FleetCore)
import FleetCore
#endif

enum Page: Hashable { case running, models, problems, host(String) }

/// What the window shows. Separate from the store: the fleet does not change when you look at another page.
@MainActor @Observable
final class WindowState {
    var page = Page.running { didSet { query = ""; asking = false } }
    var selected: String? // a ModelGroup id
    var query = ""
    var asking = false    // "Stop 7 servers?" is showing

    var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }
}

private func configFolder(_ store: FleetStore) -> URL {
    let dir = store.configPath.map { URL(fileURLWithPath: $0).deletingLastPathComponent() }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/hummin-menubar")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

func revealConfig(_ store: FleetStore) {
    if let path = store.configPath { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
    else { NSWorkspace.shared.open(configFolder(store)) }
}

func revealLogs() {
    let log = logsURL("hummin-menubar-actions.log")
    if FileManager.default.fileExists(atPath: log.path) { NSWorkspace.shared.activateFileViewerSelecting([log]) }
    else { NSWorkspace.shared.open(URL(fileURLWithPath: Config.logsDirectory)) }
}

// ---- root --------------------------------------------------------------------------

struct FleetView: View {
    let store: FleetStore
    @Bindable var ui: WindowState
    var onClose: () -> Void = {}
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let model = ui.selected.flatMap { id in store.models.first { $0.id == id } }
        GeometryReader { geo in
            let wide = geo.size.width >= 1000 // else the details slide over the page
            HStack(spacing: 0) {
                Sidebar(store: store, ui: ui).frame(width: Look.sidebar)
                Rectangle().fill(Look.hairline).frame(width: 0.5)
                VStack(spacing: 0) {
                    TopBar(store: store, ui: ui, searchFocused: $searchFocused)
                    if let error = store.configError { banner(error) }
                    PageBody(store: store, ui: ui)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                if wide, let model { details(model) }
            }
            .overlay(alignment: .trailing) {
                if !wide, let model { details(model).shadow(color: .black.opacity(0.2), radius: 18, x: -6) }
            }
            .animation(reduceMotion ? nil : Motion.disclosure, value: model == nil)
        }
        .background(Look.window)
        .ignoresSafeArea()
        .frame(minWidth: 760, minHeight: 480)
        .background(shortcuts)
        .tint(Look.accent)
    }

    private func details(_ model: ModelGroup) -> some View {
        DetailsPane(store: store, model: model) { ui.selected = nil }
            .frame(width: Look.details)
            .background(Look.window)
            .overlay(alignment: .leading) { Rectangle().fill(Look.hairline).frame(width: 0.5) }
            .transition(.move(edge: .trailing))
    }

    // Hidden buttons, so the keys work wherever focus is.
    private var shortcuts: some View {
        ZStack {
            Button("Search") { searchFocused = true }.keyboardShortcut("f", modifiers: .command)
            Button("Search") { searchFocused = true }.keyboardShortcut("/", modifiers: []).disabled(searchFocused)
            Button("Next") { move(1) }.keyboardShortcut(.downArrow, modifiers: [])
            Button("Previous") { move(-1) }.keyboardShortcut(.upArrow, modifiers: [])
            Button("Back") {
                if ui.searching { ui.query = "" } else if ui.asking { ui.asking = false }
                else if ui.selected != nil { ui.selected = nil } else { onClose() }
            }
            .keyboardShortcut(.cancelAction)
        }
        .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
    }

    private func move(_ step: Int) {
        let ids = ui.shownModels(store)
        guard !ids.isEmpty else { return }
        let at = ui.selected.flatMap(ids.firstIndex(of:))
        ui.selected = ids[min(max(at.map { $0 + step } ?? (step > 0 ? 0 : ids.count - 1), 0), ids.count - 1)]
    }

    private func banner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Look.bad)
            Text(message).font(Look.small).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            Button("Open Config Folder") { NSWorkspace.shared.open(configFolder(store)) }.buttonStyle(.plainGray)
        }
        .padding(12)
        .background(Look.bad.opacity(Look.tint), in: .rect(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, Look.page).padding(.top, Look.page)
    }
}

// ---- top bar ----------------------------------------------------------------------------

private struct TopBar: View {
    let store: FleetStore
    @Bindable var ui: WindowState
    var searchFocused: FocusState<Bool>.Binding

    private var title: String {
        if ui.searching { return "Search" }
        switch ui.page {
        case .running: return "Running"
        case .models: return "All models"
        case .problems: return "Needs a look"
        case .host(let host): return host
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Look.title).lineLimit(1).accessibilityAddTraits(.isHeader)
                CheckedLine(store: store, host: ui.pageHost)
            }
            Spacer(minLength: 0)
            // fixed slot: the spinner must not push the search field
            ZStack { if store.checking { ProgressView().controlSize(.small) } }.frame(width: 16, height: 16)
            SearchField(text: $ui.query, focused: searchFocused).frame(minWidth: 130, maxWidth: 200)
            if let scope = ui.stopAllScope(store) {
                Button("Stop all") { ui.asking = true }.buttonStyle(.stop).disabled(ui.asking || !scope.contains { store.info($0).state.canStop })
            }
            Button { store.refresh(force: true) } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.iconOnly).keyboardShortcut("r", modifiers: .command)
                .help("Check again (\u{2318}R)").accessibilityLabel("Check again")
        }
        .padding(.horizontal, Look.page).frame(height: Look.bar)
        .overlay(alignment: .bottom) { Rectangle().fill(Look.hairline).frame(height: 0.5) }
    }
}

/// "7 running, checked 3 s ago". Fixed frame: its tick every second must not lay out the window.
private struct CheckedLine: View {
    let store: FleetStore
    let host: String?

    var body: some View {
        let servers = host.map { store.serversByHost[$0] ?? [] } ?? store.servers
        let running = servers.filter { store.checks[$0.id] == .up }.count
        let offline = host.map(store.isOffline) == true
        let last = store.lastCheck
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(offline ? "Offline" : "\(running) running\(host == nil ? "" : " here"), \(ago(last, context.date))")
                .font(Look.small).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                .frame(width: 210, height: 15, alignment: .leading)
        }
        .frame(width: 210, height: 15)
    }

    private func ago(_ last: Date?, _ now: Date) -> String {
        guard let last else { return "checking..." }
        let s = Int(now.timeIntervalSince(last))
        return s < 2 ? "checked just now" : s < 60 ? "checked \(s) s ago" : "checked \(s / 60) min ago"
    }
}
