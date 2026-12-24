import Foundation
import Observation
#if canImport(FleetCore)
import FleetCore
#endif

protocol CommandRunner: Sendable {
    func run(_ command: String, timeout: TimeInterval) -> (exit: Int32, out: String)
}

/// Every command from servers.json runs through the login shell.
struct ZshRunner: CommandRunner {
    func run(_ command: String, timeout: TimeInterval) -> (exit: Int32, out: String) {
        Process.runCaptured("/bin/zsh", ["-lc", command], timeout: timeout)
    }
}

enum Warmth: Equatable { case cold, warming, warm }

/// Everything a view shows about one server. Views draw from this value, so a server that did not change is not redrawn.
struct ServerInfo: Equatable, Identifiable {
    let server: Server
    let name: String
    let chip: String?
    let address: String?
    let alsoStops: [String]   // every server a start stops first (same mutex group)
    var stopsNow: [String]    // those of them that are on right now
    var state: RowState
    var warmth: Warmth?       // only for warm-flagged servers that are running
    var mode: String?
    var modePending: Bool
    var problem: RowProblem?
    var id: String { server.id }
    var isOn: Bool { state.phase.isOn }
}

@MainActor @Observable
final class FleetStore {
    enum Surface { case window, panel }

    let servers: [Server]
    let hosts: [String]
    let models: [ModelGroup]
    let serversByHost: [String: [Server]]
    let configPath: String?
    let configError: String?
    let exporters: [String: URL]

    private(set) var checks: [String: CheckResult] = [:]
    private(set) var modes: [String: String] = [:]
    private(set) var pending: [String: ServerAction] = [:]
    private(set) var pendingMode: [String: String] = [:]
    private(set) var problems: [String: RowProblem] = [:]
    /// Started, and no answer yet: the row says "Loading..." (see startOutcome).
    private(set) var startedAt: [String: Date] = [:]
    private(set) var recentIDs: [String]
    private(set) var lastCheck: Date?
    private(set) var checking = false
    // Warm state per warm-flagged server id: warming while the post-start warmer (health poll + one-token "Hi")
    // runs, warm once the "Hi" landed. No entry on a running row reads as cold.
    private(set) var warmState: [String: Warmth] = [:]
    private(set) var telemetry: [String: HostTelemetryState] = [:]

    private enum Answer: Sendable { case health(CheckAnswer), mode(String?) }
    private struct Facts { let name: String; let chip: String?; let address: String?; let siblings: [Server]; let alsoStops: [String] }
    @ObservationIgnored private let facts: [String: Facts]
    @ObservationIgnored private let byID: [String: Server]
    @ObservationIgnored private let runner: CommandRunner
    @ObservationIgnored private let fetchTelemetry: @Sendable (URL) async -> HostTelemetry?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let updateInterval: Duration // answers are applied in groups, at most this often
    @ObservationIgnored private let settle: Duration         // between stopping a mutex group and starting the next server

    @ObservationIgnored private var visible: Set<Surface> = []
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var recheck = false
    @ObservationIgnored private var inbox: [(id: String, turn: Int, answer: Answer)] = []
    @ObservationIgnored private var flushScheduled = false
    /// Counts what we did to a server. An answer asked for under an older turn is out of date and dropped.
    @ObservationIgnored private var turns: [String: Int] = [:]
    @ObservationIgnored private var modeTurns: [String: Int] = [:]
    @ObservationIgnored private var actionTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var telemetryInFlight: Set<String> = []
    @ObservationIgnored private var launchTelemetryPending = true // the one fetch at launch
    @ObservationIgnored private var warmTried: Set<String> = []
    @ObservationIgnored private var warmTasks: [String: Task<Void, Never>] = [:]
    private static let checkTTL: TimeInterval = 5
    private static let recentKey = "recentServers"

    init(servers: [Server], hostOrder: [String], configPath: String?, configError: String?, runner: CommandRunner,
         exporters: [String: URL] = [:],
         fetchTelemetry: @escaping @Sendable (URL) async -> HostTelemetry? = { await HostTelemetryFetcher.fetch($0) },
         defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init,
         updateInterval: Duration = .milliseconds(100), settle: Duration = .seconds(2)) {
        self.servers = servers
        self.hosts = orderedHosts(hostOrder: hostOrder, servers: servers)
        self.models = modelGroups(servers, hosts: hosts)
        self.serversByHost = Dictionary(grouping: servers, by: \.host)
        self.configPath = configPath
        self.configError = configError
        self.runner = runner
        self.exporters = exporters
        self.fetchTelemetry = fetchTelemetry
        self.defaults = defaults
        self.now = now
        self.updateInterval = updateInterval
        self.settle = settle
        self.byID = Dictionary(servers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        self.facts = Dictionary(servers.map { s in
            let siblings = mutexSiblings(of: s, in: servers)
            return (s.id, Facts(name: modelDisplayName(s.label), chip: modelChipText(s.label), address: address(of: s),
                                siblings: siblings, alsoStops: siblings.map(\.label)))
        }, uniquingKeysWith: { a, _ in a })
        self.recentIDs = defaults.stringArray(forKey: Self.recentKey) ?? Self.recentFromLogs(known: Set(byID.keys))
    }

    // ---- what the views read ------------------------------------------------------

    func info(_ server: Server) -> ServerInfo {
        let id = server.id, f = facts[id]
        let state = state(id)
        let siblings = f?.siblings ?? []
        return ServerInfo(
            server: server, name: f?.name ?? server.label, chip: f?.chip, address: f?.address,
            alsoStops: f?.alsoStops ?? [],
            stopsNow: state.canStart ? siblings.filter { self.state($0.id).phase.isOn }.map { facts[$0.id]?.name ?? $0.label } : [],
            state: state,
            warmth: server.warm == true && state.phase == .running ? warmState[id] ?? .cold : nil,
            mode: pendingMode[id] ?? modes[id], modePending: pendingMode[id] != nil, problem: problems[id])
    }

    private func state(_ id: String) -> RowState {
        rowState(check: checks[id], pending: pending[id], starting: startedAt[id] != nil)
    }

    func isOn(_ server: Server) -> Bool { state(server.id).phase.isOn }

    /// Servers used from this app that are not on, latest first.
    var recent: [Server] { recentIDs.compactMap { byID[$0] }.filter { !isOn($0) } }

    var failing: [Server] { servers.filter { problems[$0.id] != nil } }

    /// Every check on the host stayed silent, and so does its sensor.
    func isOffline(_ host: String) -> Bool {
        telemetry[host]?.current == nil && serversByHost[host]?.allSatisfy { state($0.id).phase == .noResponse } == true
    }

    // ---- checking -------------------------------------------------------------------

    func refresh(force: Bool) {
        if checking {
            if force { recheck = true } // one more round when this one ends
            return
        }
        if !force, let t = lastCheck, now().timeIntervalSince(t) < Self.checkTTL { return }
        checking = true
        refreshTelemetry()
        Task { await runRound() }
    }

    private func runRound() async {
        let runner = self.runner, prober = WebProber(), turns = self.turns, modeTurns = self.modeTurns
        await withTaskGroup(of: (String, Answer).self) { group in
            for server in servers {
                group.addTask { (server.id, .health(await Self.check(server, runner, prober))) }
                if let modeGet = server.modeGet {
                    group.addTask {
                        let r = await Self.shell(runner, modeGet, timeout: shellCheckTimeout)
                        // stderr is merged into the output (ssh warnings): the mode is the last line
                        return (server.id, .mode(r.exit == 0 ? outputTail(r.out, lines: 1) : nil))
                    }
                }
            }
            for await (id, answer) in group {
                if case .mode = answer { inbox.append((id, modeTurns[id] ?? 0, answer)) }
                else { inbox.append((id, turns[id] ?? 0, answer)) }
                scheduleFlush()
            }
        }
        prober.finish()
        flush()
        lastCheck = now()
        checking = false
        adoptWarmServers()
        if recheck { recheck = false; refresh(force: true) }
    }

    private nonisolated static func check(_ server: Server, _ runner: CommandRunner, _ prober: WebProber) async -> CheckAnswer {
        if let web = webCheck(for: server.health) { return await prober.run(web) }
        let r = await shell(runner, server.health, timeout: shellCheckTimeout)
        return shellAnswer(exit: r.exit, out: r.out)
    }

    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        Task {
            try? await Task.sleep(for: updateInterval)
            flush()
        }
    }

    /// Applies the answers that arrived. Observed state is written only when it differs: an unchanged round draws nothing.
    private func flush() {
        flushScheduled = false
        var checks = self.checks, modes = self.modes
        for (id, turn, answer) in inbox {
            guard case .health(let answer) = answer else {
                if case .mode(let mode) = answer, turn == modeTurns[id] ?? 0 { modes[id] = mode }
                continue
            }
            guard turn == turns[id] ?? 0 else { continue }
            if checks[id] != answer.result {
                Self.log("health", "[\(Int(now().timeIntervalSince1970))] \(id) \(checks[id]?.rawValue ?? "new") -> \(answer.result.rawValue) (\(answer.detail))")
                checks[id] = answer.result
            }
            settleStart(id, answer.result)
            // a warm server that went down is cold again
            if answer.result == .down || answer.result == .loading, warmState[id] == .warm { warmState[id] = nil }
            if answer.result == .down { warmTried.remove(id) }
        }
        inbox = []
        if checks != self.checks { self.checks = checks }
        if modes != self.modes { self.modes = modes }
    }

    private func settleStart(_ id: String, _ result: CheckResult) {
        if let since = startedAt[id] {
            switch startOutcome(since: since, now: now(), check: result, warming: warmState[id] == .warming) {
            case .waiting: break
            case .answered: startedAt[id] = nil
            case .gaveUp:
                startedAt[id] = nil
                problems[id] = RowProblem(action: .start, text: "Started, but never answered")
            }
        }
        if result == .up, problems[id]?.action == .start { problems[id] = nil } // it runs after all
    }

    // Telemetry rides the health-check cycle but only while something is visible (plus once at launch):
    // refresh(force:) is also called by actions, modes, the menu and the warm-up with everything closed.
    private func refreshTelemetry() {
        guard !visible.isEmpty || launchTelemetryPending else { return }
        launchTelemetryPending = false
        for (host, url) in exporters where !telemetryInFlight.contains(host) {
            telemetryInFlight.insert(host)
            let fetch = fetchTelemetry
            Task {
                var state = telemetry[host] ?? HostTelemetryState()
                state.record(await fetch(url))
                if state != telemetry[host] { telemetry[host] = state }
                telemetryInFlight.remove(host)
            }
        }
    }

    var isPolling: Bool { timer != nil }

    /// Checks run every 5 s while the window or the panel is visible.
    func setVisible(_ surface: Surface, _ isVisible: Bool) {
        if isVisible { visible.insert(surface) } else { visible.remove(surface) }
        if visible.isEmpty {
            timer?.invalidate()
            timer = nil
        } else if timer == nil { // showing and the occlusion change both call this: one round is enough
            refresh(force: true)
            timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { if let self, !self.checking { self.refresh(force: true) } }
            }
        }
    }

    // ---- actions ------------------------------------------------------------------

    /// Stop also works while a start or restart is still running: its command follows as soon as the other returns.
    func perform(_ action: ServerAction, on server: Server) {
        let id = server.id
        if let current = pending[id], action != .stop || current == .stop { return }
        // Resource-sharers are exclusive: the others in the group stop first, and their rows say so.
        let siblings = action == .stop ? [] : facts[id]?.siblings ?? []
        let turn = begin(action, on: server)
        let stops = siblings.map { ($0, begin(isOn($0) ? .stop : nil, on: $0)) }
        problems[id] = nil
        recentIDs = pushRecent(id, onto: recentIDs)
        defaults.set(recentIDs, forKey: Self.recentKey)
        let cmd = command(for: action, on: server), runner = self.runner
        let running = ([server] + siblings).compactMap { actionTasks[$0.id] }
        actionTasks[id] = Task {
            for task in running { await task.value }
            for (other, otherTurn) in stops {
                var problem: RowProblem?
                if turns[id] == turn { // else this start was stopped, and the rest of the group can stay
                    let r = await Self.shell(runner, other.down, timeout: 25)
                    if r.exit != 0 { problem = failure(of: .stop, exit: r.exit, out: r.out) }
                }
                guard pending[other.id] == .stop, await end(other, turn: otherTurn) else { continue }
                flush()
                // stopping a server that is not loaded may well fail: only one that still runs is worth a word
                if let problem, checks[other.id] == .up {
                    problems[other.id] = problem
                    Self.logAction("\(other.id) stop for \(id): \(problem.text)", output: problem.details)
                }
            }
            if !stops.isEmpty { try? await Task.sleep(for: settle) }
            guard turns[id] == turn else { return } // stopped before it began
            let r = await Self.shell(runner, cmd, timeout: 25)
            let problem = r.exit == 0 ? nil : failure(of: action, exit: r.exit, out: r.out)
            Self.logAction("\(id) \(action.rawValue) exit=\(r.exit) cmd=\(cmd)", output: problem?.details)
            guard await end(server, turn: turn) else { return } // a Stop follows and settles the row
            problems[id] = problem
            if problem == nil, action != .stop {
                startedAt[id] = now()
                if server.warm == true { beginWarmup(server) }
            }
            flush()
            refresh(force: true)
        }
    }

    /// From here on only this action speaks for the server: older answers, waits and warm-ups no longer count.
    private func begin(_ action: ServerAction?, on server: Server) -> Int {
        cancelWarmup(server)
        startedAt[server.id] = nil
        pending[server.id] = action
        return nextTurn(server.id)
    }

    /// One check of its own, so the row goes from "Stopping..." to the truth without showing the old state again.
    /// false when another action took over meanwhile.
    private func end(_ server: Server, turn: Int) async -> Bool {
        let prober = WebProber()
        let answer = await Self.check(server, runner, prober)
        prober.finish()
        guard turns[server.id] == turn else { return false }
        inbox.append((server.id, nextTurn(server.id), .health(answer)))
        pending[server.id] = nil
        return true
    }

    func stopAll(_ servers: [Server]) {
        for server in servers where state(server.id).canStop { perform(.stop, on: server) }
    }

    func dismissProblem(_ server: Server) { problems[server.id] = nil }

    func setMode(_ mode: String, on server: Server) {
        guard let template = server.modeSet, pendingMode[server.id] == nil else { return }
        let cmd = template.replacingOccurrences(of: "{mode}", with: mode)
        let id = server.id, runner = self.runner
        pendingMode[id] = mode
        Task {
            let r = await Self.shell(runner, cmd, timeout: 10)
            Self.logAction("\(id) mode=\(mode) exit=\(r.exit) cmd=\(cmd)", output: r.exit == 0 ? nil : outputTail(r.out, lines: 12))
            modeTurns[id, default: 0] += 1
            if r.exit == 0 { modes[id] = mode } // until the forced round lands
            pendingMode[id] = nil
            refresh(force: true)
        }
    }

    private func nextTurn(_ id: String) -> Int {
        turns[id, default: 0] += 1
        return turns[id]!
    }

    // Blocking work never runs on the cooperative pool.
    private nonisolated static func shell(_ runner: CommandRunner, _ command: String, timeout: TimeInterval) async -> (exit: Int32, out: String) {
        await withCheckedContinuation { done in
            shellQueue.async { done.resume(returning: runner.run(command, timeout: timeout)) }
        }
    }
    private nonisolated static let shellQueue = DispatchQueue(label: "shell", qos: .userInitiated, attributes: .concurrent)

    // ---- warm-up -------------------------------------------------------------------

    // Adopt warm rows that are up but were not started here (external, or before the menubar): one cheap "Hi"
    // tells their real warmth instead of "cold" forever. Once per up-period.
    private func adoptWarmServers() {
        for server in servers where server.warm == true && checks[server.id] == .up
            && warmState[server.id] == nil && warmTasks[server.id] == nil
            && pending[server.id] == nil && !warmTried.contains(server.id) {
            warmTried.insert(server.id)
            beginWarmup(server)
        }
    }

    // After a Start/Restart on a warm-flagged row: poll /health until the
    // server listens, then send a one-token "Hi". That first inference is what
    // pages lazy-mmap weights in, so the user's first real prompt skips the
    // multi-minute (or multi-hour, on a cold network mount) load.
    private func beginWarmup(_ server: Server) {
        warmTasks[server.id]?.cancel()
        guard let hostIp = server.hostIp, let port = server.port else {
            Self.logAction("\(server.id) warm skipped: no hostIp/port in config")
            return
        }
        let base = "http://\(hostIp):\(port)"
        var bearer: String?
        if let keyFile = server.warmKeyFile {
            bearer = try? String(contentsOfFile: (keyFile as NSString).expandingTildeInPath, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let id = server.id
        warmState[id] = .warming
        warmTasks[id] = Task {
            let ready = await Warmer.waitUntilHealthy(base: base, bearer: bearer, deadline: Date().addingTimeInterval(1800))
            // a server already working on a prompt has its weights paged in, and a "Hi"
            // would only queue behind that work (minutes to hours on a big CPU-MoE model)
            var status = -1
            if ready, !Task.isCancelled {
                status = await Warmer.isBusy(base: base, bearer: bearer) ? 200 : await Warmer.sayHi(base: base, bearer: bearer)
            }
            guard !Task.isCancelled else { return } // whoever cancelled owns the state now
            warmState[id] = status == 200 ? .warm : nil
            warmTasks[id] = nil
            Self.logAction(ready ? "\(id) warm exit=\(status)" : "\(id) warm abandoned: /health never came up in 30 min")
            refresh(force: true)
        }
    }

    private func cancelWarmup(_ server: Server) {
        warmTasks[server.id]?.cancel()
        warmTasks[server.id] = nil
        if warmState[server.id] != nil { warmState[server.id] = nil }
    }

    // ---- logs ------------------------------------------------------------------------

    private nonisolated static func log(_ name: String, _ text: String) {
        Process.appendToLog(Config.logsDirectory + "/hummin-menubar-\(name).log", text + "\n")
    }

    /// One line per action; the output of a failed one follows, indented.
    private nonisolated static func logAction(_ line: String, output: String? = nil) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        let rest = (output ?? "").split(separator: "\n").map { "\n    \($0)" }.joined()
        log("actions", "[\(f.string(from: Date()))] \(line)\(rest)")
    }

    private static func recentFromLogs(known: Set<String>) -> [String] {
        let path = Config.logsDirectory + "/hummin-menubar-actions.log"
        let text = [path + ".old", path].compactMap { try? String(contentsOfFile: $0, encoding: .utf8) }.joined(separator: "\n")
        return recentServerIDs(fromLog: text, known: known)
    }
}
