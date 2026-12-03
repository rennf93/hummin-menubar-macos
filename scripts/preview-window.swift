// Preview harness for the fleet window: renders FleetView in an NSHostingView
// inside an offscreen-ish NSWindow and captures it with cacheDisplay (ImageRenderer
// draws Picker/ProgressView/bordered buttons as placeholders, so it is not used).
// Needs the GUI session: over ssh, run it as a one-shot LaunchAgent in gui/$(id -u).
//
// Usage (top-level code must live in a file named main.swift):
//   tmp=$(mktemp -d)
//   cp Sources/FleetCore/{Config,Process,FleetModel,Telemetry}.swift $tmp/
//   cp Sources/HumminMenubar/{FleetStore,FleetWindow,HostCard,HostTelemetryFetcher,Controls}.swift $tmp/
//   cp scripts/preview-window.swift $tmp/main.swift
//   swiftc -O $tmp/*.swift -o $tmp/preview
//   $tmp/preview outdir      # writes window-{light,dark,search}.png and {expand,collapse,search}-0..6.png
import AppKit
import SwiftUI

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
let logDir = NSTemporaryDirectory() + "hummin-preview-logs"
try? FileManager.default.createDirectory(atPath: logDir, withIntermediateDirectories: true)
setenv("HUMMIN_MENUBAR_LOGS", logDir, 1) // never touch the real logs

// Invented fleet. Commands are tokens the canned runner understands.
func s(_ id: String, _ label: String, _ host: String, _ port: UInt16?, mutex: String? = nil, modes: [String]? = nil) -> Server {
    Server(id: id, label: label, host: host, port: port, up: "up \(id)", down: "down \(id)", health: "health \(id)",
           mutexGroup: mutex, modes: modes, modeGet: modes == nil ? nil : "modeget", modeSet: modes == nil ? nil : "modeset {mode}")
}
let fleet = [
    s("mac-qwen", "Qwen3.5 9B Q4_0", "Mac", 9998),
    s("mac-replay-trimmer", "Replay Trimmer", "Mac", 4100, modes: ["all", "strip", "off"]),
    s("mac-gemma", "Gemma 2B IQ4_NL", "Mac", 9997),
    s("mac-mistral", "Mistral 7B Q6_K", "Mac", 9996),
    s("mac-llama", "Llama 3.1 8B Q8_0", "Mac", 9995),
    s("mac-phi", "Phi 4 BF16", "Mac", 9994),
    s("laptop-ornith", "Ornith 1.5 35B", "Laptop", 9981, mutex: "laptop-gpu"),
    s("nas-north", "North Mini Code Qwen3-35B-A3B Q4_K_M", "NAS", 9992),
    s("nas-embed", "Embeddings", "NAS", 9993),
    s("hq-router", "Router", "HQ", 9990),
    s("n1-gpt", "GPT OSS 20B MXFP4", "N1", 9971),
    s("n2-tiny", "Tiny 0.8B Q8_0", "N2", 9972),
    s("n3-pi", "Pi Mini 2B PQ2_0", "N3", 9973),
    s("zz-extra", "Extra host server", "Zed", 9960),
]
let running: Set<String> = ["mac-replay-trimmer", "mac-qwen", "mac-gemma", "mac-mistral", "mac-llama", "nas-embed", "n1-gpt", "hq-router"]

struct Canned: CommandRunner {
    func run(_ command: String, timeout: TimeInterval) -> (exit: Int32, out: String) {
        if command.hasPrefix("health ") {
            let id = String(command.dropFirst(7))
            if id == "n2-tiny" { return (-1, "") }          // no response
            return (running.contains(id) ? 0 : 1, "")
        }
        if command == "modeget" { return (0, "strip\n") }
        if command == "up laptop-ornith" { Thread.sleep(forTimeInterval: 120); return (0, "") } // stays pending
        if command == "up nas-north" { return (1, "") }     // failed
        return (0, "")
    }
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)

    // hosts.json stand-in: HQ answers nothing (shows "-"), Laptop has no exporter, N1 has no sensors (RAM only)
    let exporters = ["Mac": "http://127.0.0.1:9100", "NAS": "http://192.168.50.111:9100", "HQ": "http://192.168.50.100:9100",
                     "N1": "http://192.168.50.101:9100"].mapValues { URL(string: $0)! }
    let store = FleetStore(servers: fleet, hostOrder: ["Mac", "Laptop", "NAS", "HQ", "N1", "N2", "N3", "N4"],
                           configPath: "/Users/demo/.config/hummin-menubar/servers.json", configError: nil, runner: Canned(),
                           exporters: exporters, fetchTelemetry: { url in
        switch url.host {
        case "127.0.0.1": return HostTelemetry(temperatureC: 52.4, memoryUsedBytes: 6.1 * 1_073_741_824, memoryTotalBytes: 15.8 * 1_073_741_824)
        case "192.168.50.111": return HostTelemetry(temperatureC: 47, memoryUsedBytes: 9.6 * 1_073_741_824, memoryTotalBytes: 32 * 1_073_741_824)
        case "192.168.50.101": return HostTelemetry(memoryUsedBytes: 3 * 1_073_741_824, memoryTotalBytes: 8 * 1_073_741_824)
        default: return nil
        }
    })
    store.expandedHosts = ["NAS", "Laptop"]
    store.perform(.start, on: fleet[6])
    store.perform(.start, on: fleet[7])
    store.refresh(force: true)
    RunLoop.main.run(until: Date().addingTimeInterval(2.5))

    @MainActor func makeWindow(dark: Bool) -> (NSWindow, NSHostingView<AnyView>) {
        let host = NSHostingView(rootView: AnyView(FleetView(store: store)))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 760),
                           styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        win.contentView = host
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))
        return (win, host)
    }
    @MainActor func snapshot(_ host: NSHostingView<AnyView>) -> Data {
        host.layoutSubtreeIfNeeded()
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep.representation(using: .png, properties: [:]) ?? Data()
    }
    @MainActor func capture(dark: Bool, query: String, file: String) {
        store.query = query
        let (win, host) = makeWindow(dark: dark)
        try? snapshot(host).write(to: URL(fileURLWithPath: outDir + "/" + file))
        win.orderOut(nil)
    }
    capture(dark: false, query: "", file: "window-light.png")
    capture(dark: true, query: "", file: "window-dark.png")
    capture(dark: false, query: "Q4", file: "window-search.png")

    // Filmstrips: set the starting state, apply one animated change, capture at fixed offsets.
    @MainActor func filmstrip(_ name: String, start: Set<String>, query: String, change: () -> Void) {
        store.query = query
        store.expandedHosts = start
        let (win, host) = makeWindow(dark: false)
        let t0 = Date()
        change()
        var frames: [Data] = []
        for (i, ms) in [0, 40, 80, 125, 170, 250, 400].enumerated() {
            RunLoop.main.run(until: t0.addingTimeInterval(Double(ms) / 1000))
            let data = snapshot(host)
            frames.append(data)
            try? data.write(to: URL(fileURLWithPath: outDir + "/\(name)-\(i).png"))
            print("\(name)-\(i): target \(ms) ms, actual \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        }
        win.orderOut(nil)
        if frames[1...5].allSatisfy({ $0 == frames[0] || $0 == frames[6] }) {
            print("\(name) filmstrip NOT valid: capture does not reflect in-flight animation state")
        } else {
            print("\(name) filmstrip ok: \(Set(frames).count) distinct frames of 7")
        }
    }
    filmstrip("expand", start: ["NAS"], query: "") { withAnimation(Motion.disclosure) { _ = store.expandedHosts.insert("Mac") } }
    filmstrip("collapse", start: ["Mac", "NAS"], query: "") { withAnimation(Motion.disclosure) { _ = store.expandedHosts.remove("Mac") } }
    // Plain assignment, as typing does: FleetView.list animates on store.query itself.
    filmstrip("search", start: [], query: "") { store.query = "Q4" }
}
exit(0)
