import SwiftUI
#if canImport(FleetCore)
import FleetCore
#endif

/// The small panel under the bird: what runs, what was used last, and the way to the window.
struct BirdPanel: View {
    let store: FleetStore
    let openWindow: () -> Void
    @State private var asking = false

    private static let visibleRows = 8

    var body: some View {
        let on = store.servers.filter(store.isOn).map(store.info)
        let recent = store.recent.prefix(3).map(store.info)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(on.isEmpty ? (store.lastCheck == nil ? "Checking..." : "Nothing running") : "\(on.count) running").font(Look.name)
                Spacer()
                if !on.isEmpty, !asking { Button("Stop all") { asking = true }.buttonStyle(.stop) }
            }
            .frame(height: 28).padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
            if asking, !on.isEmpty {
                StopAllQuestion(store: store, servers: on.map(\.server)) { asking = false }.padding(.horizontal, 14).padding(.bottom, 8)
            }
            if store.configError != nil {
                Text("servers.json has a problem. The window says which.").font(Look.small).foregroundStyle(Look.bad)
                    .padding(.horizontal, 14).padding(.bottom, 10)
            }
            ScrollView { rows(on) }
                .frame(height: CGFloat(min(on.count, Self.visibleRows)) * PanelRow.height)
                .scrollDisabled(on.count <= Self.visibleRows)
            if !recent.isEmpty {
                Text("Used recently").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 2).accessibilityAddTraits(.isHeader)
                rows(Array(recent))
            }
            Rectangle().fill(Look.hairline).frame(height: 0.5).padding(.top, 8)
            Button(action: openWindow) {
                HStack { Text("Open window"); Spacer(); Image(systemName: "macwindow").accessibilityHidden(true) }
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                    .padding(.horizontal, 14).frame(height: 38).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(width: 320)
        .onChange(of: on.isEmpty) { asking = false }
        .tint(Look.accent)
    }

    private func rows(_ infos: [ServerInfo]) -> some View {
        VStack(spacing: 0) {
            ForEach(infos) { PanelRow(store: store, info: $0).equatable() }
        }
    }
}

private struct PanelRow: View, Equatable {
    let store: FleetStore
    let info: ServerInfo

    static let height: CGFloat = 46
    static func == (a: Self, b: Self) -> Bool { a.info == b.info }

    var body: some View {
        let quiet = info.state.phase == .running || info.state.phase == .stopped
        HStack(spacing: 11) {
            StateDot(info: info)
            VStack(alignment: .leading, spacing: 1) {
                Text(info.name).font(.system(size: 13, weight: .medium)).lineLimit(1).help(info.server.label)
                Text(joined(info.server.host, info.problem?.text ?? (quiet ? nil : info.state.stateWord), info.stopsNowText))
                    .font(Look.small).lineLimit(1).foregroundStyle(info.problem == nil ? Color.secondary : Look.bad)
                    .help(info.problem?.details ?? "")
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            MainAction(store: store, info: info)
        }
        .padding(.horizontal, 14).frame(height: Self.height)
        .overlay(alignment: .top) { Rectangle().fill(Look.hairline).frame(height: 0.5) }
    }
}
