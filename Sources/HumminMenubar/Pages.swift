import SwiftUI
#if canImport(FleetCore)
import FleetCore
#endif

extension WindowState {
    var pageHost: String? {
        if case .host(let host) = page, !searching { return host }
        return nil
    }

    func found(_ store: FleetStore) -> [ModelGroup] {
        searching ? store.models.filter { $0.servers.contains { matches($0, query: query) } } : store.models
    }

    /// The model ids on the page from top to bottom, for the arrow keys.
    func shownModels(_ store: FleetStore) -> [String] {
        if searching || page == .models { return found(store).map(\.id) }
        let servers: [Server]
        switch page {
        case .running: servers = store.servers.filter(store.isOn) + store.recent.prefix(5)
        case .problems: servers = store.failing
        case .host(let host): servers = store.serversByHost[host] ?? []
        case .models: servers = []
        }
        var seen = Set<String>()
        return servers.map(modelID).filter { seen.insert($0).inserted }
    }

    /// What "Stop all" would stop here; nil where the button has no place.
    func stopAllScope(_ store: FleetStore) -> [Server]? {
        if searching || page == .models || page == .problems { return nil }
        let on = (pageHost.map { store.serversByHost[$0] ?? [] } ?? store.servers).filter(store.isOn)
        return on.isEmpty ? nil : on
    }

    func open(_ server: Server) { selected = modelID(server) }

    /// Selects the next or previous model on the page.
    func move(_ step: Int, in store: FleetStore) {
        let ids = shownModels(store)
        guard !ids.isEmpty else { return }
        let at = selected.flatMap(ids.firstIndex(of:))
        selected = ids[min(max(at.map { $0 + step } ?? (step > 0 ? 0 : ids.count - 1), 0), ids.count - 1)]
    }
}

struct PageBody: View {
    let store: FleetStore
    let ui: WindowState

    var body: some View {
        if ui.searching || ui.page == .models {
            ModelsPage(store: store, ui: ui)
        } else {
            let scope = ui.stopAllScope(store)
            if ui.asking, let scope { // above the page, so it is in sight wherever the page is scrolled to
                StopAllQuestion(store: store, servers: scope) { ui.asking = false }.padding(.horizontal, Look.page).padding(.top, Look.page)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    switch ui.page {
                    case .running, .models: RunningPage(store: store, ui: ui)
                    case .problems: ProblemsPage(store: store, ui: ui)
                    case .host(let host): HostPage(store: store, ui: ui, host: host).id(host)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Look.page)
            }
            .onChange(of: scope == nil) { if scope == nil { ui.asking = false } }
        }
    }
}

/// "Stop 7 servers?" The count is live, and Stop all stops exactly what it counts.
struct StopAllQuestion: View {
    let store: FleetStore
    let servers: [Server]
    let done: () -> Void

    var body: some View {
        let on = servers.filter { store.info($0).state.canStop }
        HStack(spacing: 8) {
            Text(on.count == 1 ? "Stop 1 server?" : "Stop \(on.count) servers?").font(.system(size: 13, weight: .medium))
            Spacer(minLength: 8)
            Button(on.count == 1 ? "Stop it" : "Stop all") { store.stopAll(on); done() }.buttonStyle(HumminButtonStyle(.danger)).disabled(on.isEmpty)
            Button("Cancel", action: done).buttonStyle(.plainGray)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Look.bad.opacity(Look.tint), in: .rect(cornerRadius: 12, style: .continuous))
    }
}

private struct Heading: View {
    let text: String
    var body: some View { Text(text).font(Look.heading).accessibilityAddTraits(.isHeader) }
}

private struct Note: View {
    let text: String
    var body: some View { Text(text).font(.system(size: 13)).foregroundStyle(.secondary).padding(.vertical, 8) }
}

/// Server lines on one rounded surface.
private struct ServerList: View {
    let store: FleetStore
    let ui: WindowState
    let infos: [ServerInfo]
    var showsHost = false
    var dismissable = false

    var body: some View {
        VStack(spacing: 0) {
            ForEach(infos) { info in
                ServerLine(store: store, info: info, showsHost: showsHost, selected: ui.selected == modelID(info.server),
                           dismissable: dismissable) { ui.open(info.server) }.equatable()
            }
        }
        .surface()
    }
}

// ---- pages ------------------------------------------------------------------------------

private struct RunningPage: View {
    let store: FleetStore
    let ui: WindowState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let on = store.servers.filter(store.isOn).map(store.info)
        let recent = store.recent.prefix(5).map(store.info)
        VStack(alignment: .leading, spacing: 22) {
            if on.isEmpty {
                Note(text: store.servers.isEmpty ? "No servers yet. Add them to servers.json, then start the app again."
                    : store.lastCheck == nil ? "Checking every server..."
                    : "Nothing is running. Start something " + (recent.isEmpty ? "from All models." : "below, or pick from All models."))
            } else {
                CardGrid {
                    ForEach(on) { info in
                        RunningCard(store: store, info: info) { ui.open(info.server) }.equatable().transition(.opacity)
                    }
                }
            }
            if !recent.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Heading(text: "Used recently")
                    ServerList(store: store, ui: ui, infos: Array(recent), showsHost: true)
                }
            }
        }
        // keyed on which servers are where, never on their state: only a start or stop moves things
        .animation(reduceMotion ? nil : Motion.disclosure, value: [on.map(\.id), recent.map(\.id)])
    }
}

private struct ProblemsPage: View {
    let store: FleetStore
    let ui: WindowState

    var body: some View {
        let infos = store.failing.map(store.info)
        if infos.isEmpty { Note(text: "Nothing needs your attention.") }
        else { ServerList(store: store, ui: ui, infos: infos, showsHost: true, dismissable: true) }
    }
}

private struct HostPage: View {
    let store: FleetStore
    let ui: WindowState
    let host: String
    // Running ones first, as of opening the page: a row must not move away under the pointer when you press Start.
    @State private var order: [Server] = []

    var body: some View {
        let servers = store.serversByHost[host] ?? []
        let running = servers.filter(store.isOn).count
        VStack(alignment: .leading, spacing: 22) {
            if store.isOffline(host) {
                Note(text: "This host is not answering. Starting a server only works if its start command can still reach it.")
            } else {
                HStack(alignment: .top, spacing: Look.gap) {
                    let now = store.telemetry[host]?.current
                    if let now, let fraction = now.memoryFraction, let used = now.memoryUsedBytes, let total = now.memoryTotalBytes {
                        Gauge(title: "Memory", value: String(format: "%.1f of %.0f GB", used / 1_073_741_824, total / 1_073_741_824), fraction: fraction)
                    }
                    if let celsius = now?.temperatureC { Gauge(title: "Temperature", value: "\(Int(celsius.rounded())) \u{00B0}C") }
                    if now == nil { Gauge(title: "Memory and temperature", value: store.exporters[host] == nil ? "No sensor set up" : "Sensor not answering", quiet: true) }
                    Gauge(title: "Running", value: "\(running) of \(servers.count)")
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 10) {
                Heading(text: "Models on \(host)")
                ServerList(store: store, ui: ui, infos: (order.isEmpty ? servers : order).map(store.info))
            }
        }
        .onAppear {
            let on = Set(servers.filter(store.isOn).map(\.id))
            order = servers.filter { on.contains($0.id) } + servers.filter { !on.contains($0.id) }
        }
    }
}

private struct Gauge: View {
    let title: String
    let value: String
    var fraction: Double?
    var quiet = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(Look.small).foregroundStyle(.secondary)
            Text(value).font(.system(size: quiet ? 14 : 20, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            if let fraction { MemoryBar(fraction: fraction, height: 7, color: Look.accent).padding(.top, 5) }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .surface()
        .accessibilityElement(children: .combine)
    }
}

private struct ModelsPage: View {
    let store: FleetStore
    let ui: WindowState

    var body: some View {
        let groups = ui.found(store)
        ScrollViewReader { scroll in
            ScrollView {
                if groups.isEmpty {
                    Note(text: ui.searching ? "No model matches \u{201C}\(ui.query)\u{201D}. Try a name, a size like 9B, a host or a port." : "No servers yet.")
                        .frame(maxWidth: .infinity, alignment: .leading).padding(Look.page)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(groups) { group in
                            ModelRow(model: ModelInfo(group: group, servers: group.servers.map(store.info)), selected: ui.selected == group.id) {
                                ui.selected = group.id
                            }
                            .equatable()
                        }
                    }
                    .surface()
                    .padding(Look.page)
                }
            }
            .onChange(of: ui.selected) { _, id in if let id { scroll.scrollTo(id) } }
        }
    }
}
