import Foundation

// The fleet seen as models: one entry per label, with every server that can run it.

public struct ModelGroup: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var chip: String?
    public var servers: [Server]
}

public func modelID(_ server: Server) -> String { server.label.trimmingCharacters(in: .whitespaces).lowercased() }

/// Rows with the same label (ignoring case) are one model. Models are sorted by label, their servers by host order.
public func modelGroups(_ servers: [Server], hosts: [String]) -> [ModelGroup] {
    let rank = Dictionary(hosts.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
    return Dictionary(grouping: servers, by: modelID)
        .map { key, rows in
            ModelGroup(id: key, name: modelDisplayName(rows[0].label), chip: modelChipText(rows[0].label),
                       servers: rows.sorted { (rank[$0.host] ?? .max, $0.port ?? 0, $0.id) < (rank[$1.host] ?? .max, $1.port ?? 0, $1.id) })
        }
        .sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
}

/// Where clients reach the server: hostIp and port, else the origin of a plain web check. nil when neither is known.
public func address(of server: Server) -> String? {
    if let ip = server.hostIp, let port = server.port { return "http://\(ip):\(port)" }
    guard let url = webCheck(for: server.health)?.url, let scheme = url.scheme, let host = url.host else { return nil }
    return "\(scheme)://\(host)" + (url.port.map { ":\($0)" } ?? "")
}

// ---- recently used ------------------------------------------------------------------------

public func pushRecent(_ id: String, onto recent: [String]) -> [String] {
    Array(([id] + recent.filter { $0 != id }).prefix(10))
}

/// The servers a hummin-menubar-actions.log says were started or stopped, latest first. Fills the list on first launch.
public func recentServerIDs(fromLog text: String, known: Set<String>) -> [String] {
    text.split(whereSeparator: \.isNewline).reduce([]) { recent, line in
        let words = line.split(separator: " ", maxSplits: 3) // [HH:mm:ss] id action exit=0 ...
        guard words.count == 4, words[0].hasPrefix("["), words[3].hasPrefix("exit="),
              ServerAction(rawValue: String(words[2])) != nil, known.contains(String(words[1])) else { return recent }
        return pushRecent(String(words[1]), onto: recent)
    }
}
