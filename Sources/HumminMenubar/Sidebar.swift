import SwiftUI
#if canImport(FleetCore)
import FleetCore
#endif

struct Sidebar: View {
    let store: FleetStore
    let ui: WindowState

    var body: some View {
        let current = ui.searching ? nil : ui.page
        let failing = store.failing.count
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    item(.running, "house", "Running", "\(store.servers.filter(store.isOn).count)", current)
                    item(.models, "square.stack.3d.up", "All models", "\(store.models.count)", current)
                    if failing > 0 || ui.page == .problems {
                        item(.problems, "exclamationmark.triangle", "Needs a look", "\(failing)", current, alarm: failing > 0)
                    }
                    if !store.hosts.isEmpty {
                        Text("Hosts").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                            .padding(.horizontal, 9).padding(.top, 14).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
                    }
                    ForEach(store.hosts, id: \.self) { host in
                        let on = (store.serversByHost[host] ?? []).filter(store.isOn).count
                        let now = store.telemetry[host]?.current
                        SidebarItem(icon: hostSymbol(host), title: host, value: store.isOffline(host) ? "Offline" : on > 0 ? "\(on) on" : "",
                                    // rounded to what is drawn: the raw numbers change with every fetch
                                    memory: now?.memoryFraction.map { ($0 * 50).rounded() / 50 }, celsius: now?.temperatureC.map { Int($0.rounded()) },
                                    help: now.flatMap(telemetryLine) ?? "", selected: current == .host(host)) { ui.page = .host(host) }
                            .equatable()
                    }
                }
                .padding(.horizontal, 10)
            }
            HStack(spacing: 4) {
                Button("Config") { revealConfig(store) }.help(store.configPath ?? "No config loaded")
                Button("Logs") { revealLogs() }.help("Show the logs in the Finder")
            }
            .buttonStyle(FooterButtonStyle())
            .padding(10)
        }
        .padding(.top, 44) // the window's own buttons
        .background(SidebarMaterial())
    }

    private func item(_ page: Page, _ icon: String, _ title: String, _ value: String, _ current: Page?, alarm: Bool = false) -> some View {
        SidebarItem(icon: icon, title: title, value: value, alarm: alarm, selected: current == page) { ui.page = page }.equatable()
    }
}

private struct SidebarItem: View, Equatable {
    let icon: String
    let title: String
    let value: String
    var alarm = false
    var memory: Double?
    var celsius: Int?
    var help = ""
    let selected: Bool
    let open: () -> Void
    @State private var hovered = false

    static func == (a: Self, b: Self) -> Bool {
        a.title == b.title && a.value == b.value && a.alarm == b.alarm && a.memory == b.memory && a.celsius == b.celsius
            && a.help == b.help && a.selected == b.selected
    }

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: icon).font(.system(size: 13)).frame(width: 18, height: 18)
                    .foregroundStyle(selected ? Look.accent : Color.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Text(title).font(.system(size: 13, weight: selected ? .semibold : .regular)).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(value).font(.system(size: 12, weight: alarm ? .semibold : .regular)).monospacedDigit()
                            .foregroundStyle(alarm ? Look.bad : Color.secondary)
                    }
                    .frame(height: 18)
                    if memory != nil || celsius != nil {
                        HStack(spacing: 8) {
                            if let memory { MemoryBar(fraction: memory) } else { Spacer() }
                            if let celsius { Text("\(celsius) \u{00B0}C").font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            .padding(.horizontal, 9).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(selected ? Look.selected : hovered ? Look.fill : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hovered = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, value, help].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

private struct FooterButtonStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(configuration.isPressed ? Look.fillHover : Look.fill))
            .contentShape(Rectangle())
    }
}
