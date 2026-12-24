import AppKit
import FleetCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate {
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let store: FleetStore
    private let ui = WindowState()
    private var window: NSWindow?
    private var panel: NSPopover?
    private var panelClosedAt = Date.distantPast

    init(store: FleetStore) {
        self.store = store
        super.init()
    }

    func applicationDidFinishLaunching(_ _: Notification) {
        NSApp.setActivationPolicy(.accessory)
        installMainMenu()
        if let button = statusItem.button {
            button.image = BirdIcon.statusBarIcon()
            button.target = self
            button.action = #selector(statusClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        if let error = store.configError { log(error) }
        store.refresh(force: true) // once at launch; polling only runs while the window or the panel is visible
    }

    // ---- status item ---------------------------------------------------------------

    @objc private func statusClicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            let menu = NSMenu()
            menu.addItem(withTitle: "Open Hummin", action: #selector(openWindow), keyEquivalent: "").target = self
            let refresh = menu.addItem(withTitle: "Refresh All", action: #selector(refreshAll), keyEquivalent: "r")
            refresh.target = self
            menu.addItem(.separator())
            menu.addItem(withTitle: "Quit Hummin Menubar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            statusItem.menu = menu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
        } else {
            togglePanel()
        }
    }

    @objc private func openWindow() {
        panel?.performClose(nil)
        showWindow()
    }
    @objc private func refreshAll() { store.refresh(force: true) }

    // ---- panel ------------------------------------------------------------------------

    private func togglePanel() {
        if let panel { panel.performClose(nil); return }
        // The click that closes a transient popover also reaches this button: it must not open it again.
        guard let button = statusItem.button, Date().timeIntervalSince(panelClosedAt) > 0.3 else { return }
        let hosting = NSHostingController(rootView: BirdPanel(store: store) { [weak self] in self?.openWindow() })
        hosting.sizingOptions = .preferredContentSize
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = hosting
        popover.delegate = self
        panel = popover
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        store.setVisible(.panel, true)
    }

    func popoverWillClose(_ _: Notification) {
        panel = nil
        panelClosedAt = Date()
        store.setVisible(.panel, false)
    }

    // ---- window ----------------------------------------------------------------------

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: FleetView(store: store, ui: ui, onClose: { [weak self] in self?.window?.close() }))
        hosting.sizingOptions = [.minSize] // FleetView knows it; a contentMinSize set here is lost at the first layout
        let size = NSSize(width: 1120, height: 720)
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.contentViewController = hosting
        w.title = "Hummin"
        w.titleVisibility = .hidden // the pages carry their own title
        w.titlebarAppearsTransparent = true
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.setContentSize(size)
        w.center()
        // new autosave name: the sidebar layout has its own default size
        w.setFrameAutosaveName("HumminFleetWindowSidebar")
        w.delegate = self
        return w
    }

    private func showWindow() {
        let w = window ?? makeWindow()
        window = w
        let opening = !w.isVisible
        w.makeKeyAndOrderFront(nil)
        if opening { w.makeFirstResponder(nil) } // AppKit would put the cursor in the search field
        NSApp.activate()
        store.setVisible(.window, true)
    }

    func windowDidChangeOcclusionState(_ _: Notification) {
        guard let w = window else { return }
        store.setVisible(.window, w.occlusionState.contains(.visible))
    }

    func windowWillClose(_ _: Notification) {
        ui.asking = false
        store.setVisible(.window, false)
    }

    // ---- main menu (key equivalents in an accessory app) ------------------------------------

    private func installMainMenu() {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            item.submenu = menu
            main.addItem(item)
        }
        func mi(_ title: String, _ sel: Selector, _ key: String, _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            return i
        }
        submenu("Hummin", [mi("Quit Hummin Menubar", #selector(NSApplication.terminate(_:)), "q")])
        submenu("Edit", [
            mi("Undo", Selector(("undo:")), "z"),
            mi("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            mi("Cut", #selector(NSText.cut(_:)), "x"),
            mi("Copy", #selector(NSText.copy(_:)), "c"),
            mi("Paste", #selector(NSText.paste(_:)), "v"),
            mi("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])
        submenu("Window", [
            mi("Close", #selector(NSWindow.performClose(_:)), "w"),
            mi("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
        ])
        NSApp.mainMenu = main
    }

    private func log(_ line: String) {
        Process.appendToLog(Config.logsDirectory + "/hummin-menubar.log", "[\(Int(Date().timeIntervalSince1970))] \(line)\n")
    }
}

// ---- entry -----------------------------------------------------------------

let (loadedServers, loadedHostOrder, loadedPath, configError): ([Server], [String], String?, String?) = {
    switch Config.load() {
    case .success(let (config, path)):
        Process.appendToLog(Config.logsDirectory + "/hummin-menubar.log",
            "[\(Int(Date().timeIntervalSince1970))] loaded \(config.servers.count) servers from \(path)\n")
        let repeated = Set(repeatedIDs(config.servers)).sorted()
        var seen = Set<String>()
        return (sortedServers(config).filter { seen.insert($0.id).inserted }, config.hostOrder, path,
                repeated.isEmpty ? nil : "servers.json uses an id more than once (\(repeated.joined(separator: ", "))). Only one server per id is shown.")
    case .failure(let error):
        return ([], [], nil, error.localizedDescription)
    }
}()

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate(store: FleetStore(servers: loadedServers, hostOrder: loadedHostOrder,
                                                 configPath: loadedPath, configError: configError, runner: ZshRunner(),
                                                 exporters: Config.loadHostExporters()))
    app.delegate = delegate
    app.run() // delegate stays alive: run() never returns
}
