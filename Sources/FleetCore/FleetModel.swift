import Foundation

public enum ServerAction: String, Sendable, CaseIterable { case start, stop, restart }

public enum ServerPhase: Equatable, Sendable {
    case checking                // no check has answered yet
    case noResponse              // the host or the check stayed silent: says nothing about the server
    case running
    case loading                 // started, not answering yet, or answering 503 while the model loads
    case stopped
    case pending(ServerAction)

    /// Counts as on: running, on its way there, or being stopped.
    public var isOn: Bool {
        switch self {
        case .running, .loading, .pending: return true
        case .checking, .noResponse, .stopped: return false
        }
    }
}

public struct RowState: Equatable, Sendable {
    public var phase: ServerPhase
    public var stateWord: String
    public var canStart: Bool
    public var canStop: Bool
    public var canRestart: Bool
}

/// The button rules: pending start or restart, and loading -> only Stop (abort lever); pending stop -> nothing;
/// running -> Stop and Restart; anything else -> Start. `starting`: a start succeeded and no answer came yet.
public func rowState(check: CheckResult?, pending: ServerAction?, starting: Bool = false) -> RowState {
    let phase: ServerPhase, word: String
    if let pending {
        phase = .pending(pending)
        switch pending {
        case .start: word = "Starting..."
        case .stop: word = "Stopping..."
        case .restart: word = "Restarting..."
        }
    } else if check == .up {
        phase = .running; word = "Running"
    } else if starting || check == .loading {
        phase = .loading; word = "Loading..."
    } else {
        switch check {
        case .noResponse?: phase = .noResponse; word = "No response"
        case nil: phase = .checking; word = "Checking..."
        default: phase = .stopped; word = "Stopped"
        }
    }
    return RowState(phase: phase, stateWord: word, canStart: !phase.isOn,
                    canStop: phase.isOn && phase != .pending(.stop), canRestart: phase == .running)
}

public enum StartOutcome: Equatable, Sendable { case waiting, answered, gaveUp }

/// How long a row says "Loading..." after a successful start: until it answers, else 5 min, or 30 min while a
/// warm-up is still waiting for it. A server that answers "loading" is alive, so it is never given up on.
public func startOutcome(since: Date, now: Date, check: CheckResult, warming: Bool) -> StartOutcome {
    if check == .up { return .answered }
    if check == .loading { return .waiting }
    return now.timeIntervalSince(since) < (warming ? 1800 : 300) ? .waiting : .gaveUp
}

// ---- failed actions ------------------------------------------------------------------

public struct RowProblem: Equatable, Sendable {
    public var action: ServerAction
    public var text: String    // one line, on the row
    public var details: String // the last lines of the output
    public init(action: ServerAction, text: String, details: String = "") {
        self.action = action; self.text = text; self.details = details
    }
}

private let ansiPattern = "\u{1B}\\[[0-9;?]*[ -/]*[@-~]"

/// The last non-empty lines of a command's output, without color codes.
public func outputTail(_ out: String, lines: Int) -> String {
    out.replacingOccurrences(of: ansiPattern, with: "", options: .regularExpression)
        .split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }.suffix(lines).joined(separator: "\n")
}

/// exit -1 = timed out or failed to launch.
public func failure(of action: ServerAction, exit: Int32, out: String) -> RowProblem {
    let last = outputTail(out, lines: 1)
    let what = action.rawValue.capitalized + (exit == -1 ? " timed out" : " failed (exit \(exit))")
    return RowProblem(action: action, text: what + (last.isEmpty ? "" : ": \(last.prefix(200))"), details: String(outputTail(out, lines: 12).suffix(2000)))
}

public func sortedServers(_ config: MenubarConfig) -> [Server] {
    let order = config.hostOrder
    return config.servers.sorted { a, b in
        let ah = order.firstIndex(of: a.host) ?? order.count
        let bh = order.firstIndex(of: b.host) ?? order.count
        if ah != bh { return ah < bh }
        return a.label.localizedCaseInsensitiveCompare(b.label) == .orderedAscending
    }
}

extension MenubarConfig {
    /// A row is found by its id, so only the first one with it can stay. Returns the ids that came more than once.
    public mutating func dropRepeatedIDs() -> [String] {
        var seen = Set<String>(), repeated = Set<String>()
        servers.removeAll { server in
            if seen.insert(server.id).inserted { return false }
            repeated.insert(server.id)
            return true
        }
        return repeated.sorted()
    }
}

public func mutexSiblings(of server: Server, in servers: [Server]) -> [Server] {
    guard let group = server.mutexGroup else { return [] }
    return servers.filter { $0.id != server.id && $0.mutexGroup == group }
}

public func matches(_ server: Server, query: String) -> Bool {
    let q = query.trimmingCharacters(in: .whitespaces)
    if q.isEmpty { return true }
    let fields = [server.label, server.id, server.host, server.port.map { String($0) } ?? ""]
    return fields.contains { $0.localizedCaseInsensitiveContains(q) }
}

public func command(for action: ServerAction, on server: Server) -> String {
    switch action {
    case .stop: return server.down
    case .start: return server.up
    case .restart: return "\(server.down); sleep 2; \(server.up)"
    }
}
