import AppKit
import SwiftUI
#if canImport(FleetCore)
import FleetCore
#endif

/// One model and every host it can run on.
struct DetailsPane: View {
    let store: FleetStore
    let model: ModelGroup
    let close: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.name).font(.system(size: 19, weight: .semibold)).textSelection(.enabled).accessibilityAddTraits(.isHeader)
                        if let chip = model.chip { Text(chip).font(Look.small).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 0)
                    Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.iconOnly)
                        .help("Close (Esc)").accessibilityLabel("Close details")
                }
                Text(model.servers.count > 1 ? "Where it can run" : "Where it runs")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).padding(.top, 18).padding(.bottom, 6)
                ForEach(model.servers, id: \.id) { server in
                    Place(store: store, info: store.info(server), free: store.telemetry[server.host]?.current?.freeText).equatable()
                }
            }
            .padding(Look.page)
        }
    }
}

private struct Place: View, Equatable {
    let store: FleetStore
    let info: ServerInfo
    let free: String?

    static func == (a: Self, b: Self) -> Bool { a.info == b.info && a.free == b.free }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                StateDot(info: info)
                VStack(alignment: .leading, spacing: 1) {
                    Text(info.server.host).font(Look.name)
                    Text(joined(info.state.stateWord, info.warmthWord, info.isOn ? nil : free))
                        .font(Look.small).monospacedDigit().foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 4)
                MainAction(store: store, info: info)
            }
            if !info.stopsNow.isEmpty {
                Text("Stops \(info.stopsNow.joined(separator: ", ")) first: they cannot run together.").font(Look.small).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.leading, 19)
            }
            if let problem = info.problem { failure(problem) }
            if info.state.phase == .running {
                VStack(alignment: .leading, spacing: 8) {
                    if let address = info.address {
                        HStack(spacing: 6) {
                            Text(address).font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                            Spacer(minLength: 0)
                            CopyAddressButton(address: address)
                        }
                    }
                    if let modes = info.server.modes {
                        ModeSwitch(modes: modes, current: info.mode ?? "", pending: info.modePending) { store.setMode($0, on: info.server) }
                    }
                    Button("Restart") { store.perform(.restart, on: info.server) }.buttonStyle(.plainGray).help(info.startHelp)
                        .accessibilityLabel("Restart \(info.server.label) on \(info.server.host)")
                }
                .padding(.leading, 19)
            }
        }
        .padding(.vertical, 11)
        .overlay(alignment: .top) { Rectangle().fill(Look.hairline).frame(height: 0.5) }
    }

    private func failure(_ problem: RowProblem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(problem.text).font(.system(size: 12, weight: .medium)).foregroundStyle(Look.bad)
            if problem.details.contains("\n") { // more than the line that is already in the text
                Text(problem.details).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(12)
            }
            HStack(spacing: 6) {
                Button("Show log") { NSWorkspace.shared.open(logsURL("hummin-menubar-actions.log")) }.buttonStyle(.plainGray)
                Button("Dismiss") { store.dismissProblem(info.server) }.buttonStyle(.plainGray)
            }
        }
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Look.bad.opacity(Look.tint * 0.7), in: .rect(cornerRadius: 10, style: .continuous))
    }
}
