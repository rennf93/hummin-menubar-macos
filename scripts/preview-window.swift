// Preview harness: draws the window and the bird panel with an invented fleet and writes them as PNGs.
// NSHostingView + cacheDisplay in an off-screen window (ImageRenderer draws menus and spinners as placeholders).
// Needs the GUI session: over ssh, run it as a one-shot LaunchAgent in gui/$(id -u).
//
// Usage (top-level code must live in a file named main.swift):
//   tmp=$(mktemp -d)
//   cp Sources/FleetCore/*.swift Sources/HumminMenubar/*.swift $tmp/
//   cp scripts/preview-window.swift $tmp/main.swift
//   swiftc -O $tmp/*.swift -o $tmp/preview
//   $tmp/preview outdir      # writes <page>-{light,dark}.png, panel-{light,dark}.png and {details,stop}-0..6.png
import AppKit
import SwiftUI

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
let logDir = NSTemporaryDirectory() + "hummin-preview-logs"
try? FileManager.default.createDirectory(atPath: logDir, withIntermediateDirectories: true)
setenv("HUMMIN_MENUBAR_LOGS", logDir, 1) // never touch the real logs

// Invented fleet. Commands are tokens the canned runner understands.
func s(_ id: String, _ label: String, _ host: String, _ port: UInt16?, ip: String? = nil, mutex: String? = nil,
       modes: [String]? = nil, warm: Bool? = nil) -> Server {
    Server(id: id, label: label, host: host, port: port, up: "up \(id)", down: "down \(id)", health: "health \(id)",
           mutexGroup: mutex, modes: modes, modeGet: modes.map { "modeget \($0[1])" }, modeSet: modes == nil ? nil : "modeset {mode}",
           warm: warm, hostIp: ip)
}
let fleet = [
    s("mac-gemma", "Gemma 2B IQ4_NL", "Mac", 9997, ip: "127.0.0.1"),
    s("mac-llama", "Llama 3.1 8B Q8_0", "Mac", 9995, ip: "127.0.0.1"),
    s("mac-mistral", "Mistral 7B Q6_K", "Mac", 9996, ip: "127.0.0.1"),
    s("mac-phi", "Phi 4 BF16", "Mac", 9994, ip: "127.0.0.1"),
    s("mac-qwen", "Qwen3.5 9B Q4_0", "Mac", 9998, ip: "127.0.0.1", warm: true),
    s("mac-replay-trimmer", "Replay Trimmer", "Mac", 4100, ip: "127.0.0.1", modes: ["all", "strip", "off"]),
    s("laptop-gemma", "Gemma 2B IQ4_NL", "Laptop", 9982, ip: "10.0.0.20", mutex: "laptop-gpu"),
    s("laptop-ornith", "Ornith 1.5 35B", "Laptop", 9981, ip: "10.0.0.20", mutex: "laptop-gpu"),
    s("nas-embed", "Embeddings", "NAS", 9993, ip: "10.0.0.30"),
    s("nas-north", "North Mini Code Qwen3-35B-A3B Q4_K_M", "NAS", 9992, ip: "10.0.0.30"),
    s("nas-qwen", "Qwen3.5 9B Q4_0", "NAS", 9991, ip: "10.0.0.30", warm: true),
    s("hq-router", "Router", "HQ", 9990, modes: ["fast", "balanced", "cheap", "off"]),
    s("n1-gpt", "GPT OSS 20B MXFP4", "N1", 9971, ip: "10.0.0.41"),
    s("n1-qwen", "Qwen3.5 9B Q4_0", "N1", 9974, ip: "10.0.0.41"),
    s("n2-tiny", "Tiny 0.8B Q8_0", "N2", 9972, ip: "10.0.0.42"),
    s("n3-pi", "Pi Mini 2B PQ2_0", "N3", 9973, ip: "10.0.0.43"),
]

final class Canned: CommandRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var running: Set<String> = ["mac-replay-trimmer", "mac-qwen", "mac-llama", "laptop-gemma", "nas-embed", "n1-gpt", "hq-router"]
    func stop(_ id: String) { lock.withLock { _ = running.remove(id) } }

    func run(_ command: String, timeout _: TimeInterval) -> (exit: Int32, out: String) {
        if command.hasPrefix("health ") {
            let id = String(command.dropFirst(7))
            if id.hasPrefix("n2-") { return (-1, "") } // no response
            return (lock.withLock { running.contains(id) } ? 0 : 1, "")
        }
        if command.hasPrefix("modeget ") { return (0, command.dropFirst(8) + "\n") }
        switch command {
        case "up mac-mistral": Thread.sleep(forTimeInterval: 120); return (0, "") // stays on Starting...
        case "up nas-north": return (1, "Container north-mini-code  Starting\nError response from daemon: port 9992 is already allocated\n")
        default: return (0, "")
        }
    }
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)

    // HQ and N2 have a sensor that does not answer, Laptop and N3 have none, N1 knows no temperature
    let exporters = Dictionary(uniqueKeysWithValues: ["Mac", "NAS", "HQ", "N1", "N2"].map { ($0, URL(string: "http://\($0).invalid:9100")!) })
    let gb = 1_073_741_824.0, runner = Canned()
    let defaults = UserDefaults(suiteName: "hummin-preview")!
    defaults.set(["laptop-ornith", "nas-qwen", "mac-phi", "n3-pi"], forKey: "recentServers")
    @MainActor func makeStore(_ servers: [Server], error: String? = nil) -> FleetStore {
        FleetStore(servers: servers, hostOrder: servers.isEmpty ? [] : ["Mac", "Laptop", "NAS", "HQ", "N1", "N2", "N3"],
                   configPath: error == nil ? "/Users/demo/.config/hummin-menubar/servers.json" : nil, configError: error, runner: runner,
                   exporters: exporters, fetchTelemetry: { url in
            switch url.host {
            case "Mac.invalid": return HostTelemetry(temperatureC: 52.4, memoryUsedBytes: 6.1 * gb, memoryTotalBytes: 16 * gb)
            case "NAS.invalid": return HostTelemetry(temperatureC: 47, memoryUsedBytes: 9.6 * gb, memoryTotalBytes: 32 * gb)
            case "N1.invalid": return HostTelemetry(memoryUsedBytes: 7.2 * gb, memoryTotalBytes: 8 * gb)
            default: return nil
            }
        }, defaults: defaults)
    }
    func pump(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    let store = makeStore(fleet)
    for id in ["nas-north", "mac-mistral"] { store.perform(.start, on: fleet.first { $0.id == id }!) }
    store.refresh(force: true)
    pump(2)

    final class OffscreenWindow: NSWindow {
        override func constrainFrameRect(_ rect: NSRect, to _: NSScreen?) -> NSRect { rect } // AppKit would pull it back on screen
    }
    @MainActor func show(_ view: some View, dark: Bool, width: CGFloat, height: CGFloat, titled: Bool = true) -> NSWindow {
        let win = OffscreenWindow(contentRect: NSRect(x: -6000, y: -6000, width: width, height: height),
                                  styleMask: titled ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView] : [.borderless],
                                  backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let hosting = NSHostingController(rootView: view)
        hosting.sizingOptions = []
        win.contentViewController = hosting
        win.setContentSize(NSSize(width: width, height: height))
        win.setFrameOrigin(NSPoint(x: -6000, y: -6000))
        win.orderFrontRegardless()
        win.makeFirstResponder(nil) // as the app does
        pump(0.6)
        return win
    }
    @MainActor func snapshot(_ win: NSWindow) -> Data {
        let view = win.contentView!.superview ?? win.contentView! // with the title bar buttons
        view.layoutSubtreeIfNeeded()
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.representation(using: .png, properties: [:]) ?? Data()
    }
    func write(_ data: Data, _ name: String) { try? data.write(to: URL(fileURLWithPath: "\(outDir)/\(name).png")) }

    // ---- pages ----------------------------------------------------------------------
    @MainActor func page(_ name: String, _ store: FleetStore, _ size: (CGFloat, CGFloat) = (1120, 720), _ set: (WindowState) -> Void) {
        for dark in [false, true] {
            let ui = WindowState()
            set(ui)
            let win = show(FleetView(store: store, ui: ui), dark: dark, width: size.0, height: size.1)
            write(snapshot(win), "\(name)-\(dark ? "dark" : "light")")
            win.close()
        }
    }
    page("running", store) { _ in }
    page("models", store) { $0.page = .models; $0.selected = "qwen3.5 9b q4_0" }
    page("host", store) { $0.page = .host("NAS"); $0.selected = "north mini code qwen3-35b-a3b q4_k_m" }
    page("host-full", store) { $0.page = .host("N1") }
    page("offline", store) { $0.page = .host("N2") }
    page("problems", store) { $0.page = .problems }
    page("search", store) { $0.query = "q4" }
    page("narrow", store, (760, 480)) { $0.selected = "ornith 1.5 35b"; $0.asking = true }
    page("error", makeStore([], error: "Config not found. Create ~/.config/hummin-menubar/servers.json")) { _ in }

    // ---- bird panel --------------------------------------------------------------------
    for dark in [false, true] {
        let panel = BirdPanel(store: store) {}.background(Color(nsColor: .windowBackgroundColor))
        let win = show(panel, dark: dark, width: 320, height: NSHostingView(rootView: panel).fittingSize.height, titled: false)
        write(snapshot(win), "panel-\(dark ? "dark" : "light")")
        win.close()
    }

    // ---- filmstrips: one animated change, captured at fixed offsets ----------------------
    @MainActor func filmstrip(_ name: String, _ change: (WindowState) -> Void) {
        let ui = WindowState()
        let win = show(FleetView(store: store, ui: ui), dark: false, width: 1120, height: 720)
        let start = Date()
        change(ui)
        var frames = Set<Data>()
        for (i, ms) in [0, 60, 120, 180, 240, 320, 500].enumerated() {
            pump(max(0, start.addingTimeInterval(Double(ms) / 1000).timeIntervalSinceNow))
            let data = snapshot(win)
            frames.insert(data)
            write(data, "\(name)-\(i)")
        }
        win.close()
        print("\(name): \(frames.count) distinct frames of 7")
    }
    filmstrip("details") { $0.selected = "embeddings" }
    filmstrip("stop") { _ in runner.stop("laptop-gemma"); store.refresh(force: true) }
    defaults.removePersistentDomain(forName: "hummin-preview")
}
exit(0)
