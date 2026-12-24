import Foundation

// Pure parsing for the host cards: node_exporter text, hosts.json, quant/size chips and host order.

public struct HostTelemetry: Equatable, Sendable {
    public var temperatureC: Double?
    public var memoryUsedBytes: Double?
    public var memoryTotalBytes: Double?
    public init(temperatureC: Double? = nil, memoryUsedBytes: Double? = nil, memoryTotalBytes: Double? = nil) {
        self.temperatureC = temperatureC; self.memoryUsedBytes = memoryUsedBytes; self.memoryTotalBytes = memoryTotalBytes
    }
    /// What an exporter that did not answer (or exposed nothing usable) yields.
    public static let empty = HostTelemetry()

    public var memoryFraction: Double? {
        guard let used = memoryUsedBytes, let total = memoryTotalBytes, total > 0 else { return nil }
        return min(1, used / total)
    }
    /// "9.7 GB free"
    public var freeText: String? {
        guard let used = memoryUsedBytes, let total = memoryTotalBytes else { return nil }
        return String(format: "%.1f GB free", (total - used) / 1_073_741_824)
    }
}

private struct Sample {
    let name: String
    let labels: [String: String]
    let value: Double
}

// Prometheus text format: `name{k="v",...} value [timestamp]` or `name value`.
// Label values may hold spaces, commas and `}`, so the label block is scanned, not split.
private func parseSample(_ line: Substring) -> Sample? {
    guard let nameEnd = line.firstIndex(where: { $0 == "{" || $0 == " " || $0 == "\t" }) else { return nil }
    var labels: [String: String] = [:]
    var rest = line[nameEnd...]
    if rest.first == "{" {
        var i = rest.index(after: rest.startIndex)
        while i < rest.endIndex, rest[i] != "}" {
            if rest[i] == "," { i = rest.index(after: i); continue }
            guard let eq = rest[i...].firstIndex(of: "="), rest.index(after: eq) < rest.endIndex,
                  rest[rest.index(after: eq)] == "\"" else { return nil }
            let key = rest[i..<eq].trimmingCharacters(in: .whitespaces)
            var j = rest.index(eq, offsetBy: 2)
            var value = ""
            while j < rest.endIndex, rest[j] != "\"" {
                if rest[j] == "\\", rest.index(after: j) < rest.endIndex { j = rest.index(after: j) }
                value.append(rest[j])
                j = rest.index(after: j)
            }
            guard j < rest.endIndex else { return nil }
            labels[key] = value
            i = rest.index(after: j)
        }
        guard i < rest.endIndex else { return nil }
        rest = rest[rest.index(after: i)...]
    }
    guard let token = rest.split(whereSeparator: { $0 == " " || $0 == "\t" }).first,
          let value = Double(token), value.isFinite else { return nil }
    return Sample(name: String(line[..<nameEnd]), labels: labels, value: value)
}

/// RAM and temperature out of a node_exporter /metrics body.
/// RAM: total from MemTotal_bytes (Linux) or memory_total_bytes (macOS); available from MemAvailable_bytes,
/// or free + inactive on macOS; used = total - available.
/// Temperature: max node_thermal_zone_temp, else max node_hwmon_temp_celsius over CPU/SoC chips
/// (chip or chip_name contains cpu, soc, coretemp or k10temp), else nil: never a max over unrelated sensors (nvme, PCI).
public func parseNodeExporter(_ text: String) -> HostTelemetry {
    var gauges: [String: Double] = [:]
    var zones: [Double] = []
    var hwmon: [(chip: String, value: Double)] = []
    var chipNames: [String: String] = [:]
    for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("node_memory_") || line.hasPrefix("node_thermal_zone_temp") || line.hasPrefix("node_hwmon_") {
        guard let s = parseSample(line) else { continue }
        switch s.name {
        case "node_thermal_zone_temp": zones.append(s.value)
        case "node_hwmon_temp_celsius": hwmon.append((s.labels["chip"] ?? "", s.value))
        case "node_hwmon_chip_names": if let chip = s.labels["chip"] { chipNames[chip] = s.labels["chip_name"] ?? "" }
        case "node_memory_MemTotal_bytes", "node_memory_total_bytes", "node_memory_MemAvailable_bytes",
             "node_memory_free_bytes", "node_memory_inactive_bytes": gauges[s.name] = s.value
        default: break
        }
    }
    var result = HostTelemetry()
    if let total = gauges["node_memory_MemTotal_bytes"] ?? gauges["node_memory_total_bytes"] {
        let available = gauges["node_memory_MemAvailable_bytes"]
            ?? gauges["node_memory_free_bytes"].map { $0 + (gauges["node_memory_inactive_bytes"] ?? 0) }
        if let available {
            result.memoryTotalBytes = total
            result.memoryUsedBytes = max(0, total - available)
        }
    }
    if let zone = zones.max() {
        result.temperatureC = zone
    } else {
        let cpuLike = hwmon.filter { sample in
            let haystack = (sample.chip + " " + (chipNames[sample.chip] ?? "")).lowercased()
            return ["cpu", "soc", "coretemp", "k10temp"].contains { haystack.contains($0) }
        }
        result.temperatureC = cpuLike.map(\.value).max()
    }
    return result
}

/// "52 °C · 6.1 / 15.8 GB" (GB is 1024^3 bytes), or nil when nothing usable.
public func telemetryLine(_ t: HostTelemetry) -> String? {
    var parts: [String] = []
    if let c = t.temperatureC { parts.append("\(Int(c.rounded())) °C") }
    if let used = t.memoryUsedBytes, let total = t.memoryTotalBytes {
        let gb = 1_073_741_824.0
        parts.append(String(format: "%.1f / %.1f GB", used / gb, total / gb))
    }
    return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
}

/// One host's numbers over time. One failed fetch keeps the last good ones (no flicker); they go after 2 failures
/// in a row. An answer with nothing usable counts as a failure.
public struct HostTelemetryState: Equatable, Sendable {
    public private(set) var lastGood: HostTelemetry?
    public private(set) var failures = 0
    public init() {}

    public mutating func record(_ result: HostTelemetry?) {
        if let result, telemetryLine(result) != nil {
            lastGood = result
            failures = 0
        } else {
            failures += 1
        }
    }

    public var current: HostTelemetry? { failures < 2 ? lastGood : nil }
}

// ---- hosts.json ---------------------------------------------------------------------

/// `{"hosts": {"Mac": {"exporter": "http://127.0.0.1:9100"}}}` -> host name to exporter base URL.
/// Each entry is read on its own: a wrong-typed or unusable entry is skipped and named in `problems`, the others still load.
/// An entry without an "exporter" key just means no telemetry for that host and is not a problem.
public func parseHostExporters(_ data: Data) -> (exporters: [String: URL], problems: [String]) {
    guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let hosts = root["hosts"] as? [String: Any] else {
        return ([:], ["not a JSON object with a \"hosts\" object"])
    }
    var exporters: [String: URL] = [:]
    var problems: [String] = []
    for (host, value) in hosts.sorted(by: { $0.key < $1.key }) {
        guard let entry = value as? [String: Any] else { problems.append("\(host): entry is not an object"); continue }
        guard let raw = entry["exporter"] else { continue }
        guard let text = raw as? String else { problems.append("\(host): exporter is not a string"); continue }
        guard let url = URL(string: text.trimmingCharacters(in: .whitespaces)),
              ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil else {
            problems.append("\(host): exporter is not an http(s) URL"); continue
        }
        exporters[host] = url
    }
    return (exporters, problems)
}

extension Config {
    public static let hostsFileName = "hosts.json"

    /// ~/.config/hummin-menubar/hosts.json (HUMMIN_MENUBAR_HOSTS overrides the path); a missing file means no telemetry.
    /// Called once at launch: a malformed file or skipped entries are logged there, once, to hummin-menubar.log.
    public static func loadHostExporters() -> [String: URL] {
        var path = FileManager.default.homeDirectoryForCurrentUser.path + "/.config/hummin-menubar/" + hostsFileName
        if let env = ProcessInfo.processInfo.environment["HUMMIN_MENUBAR_HOSTS"], !env.isEmpty { path = env }
        guard let data = FileManager.default.contents(atPath: path) else { return [:] }
        let (exporters, problems) = parseHostExporters(data)
        for problem in problems {
            Process.appendToLog(logsDirectory + "/hummin-menubar.log",
                                "[\(Int(Date().timeIntervalSince1970))] \(hostsFileName) (\(path)): \(problem)\n")
        }
        return exporters
    }
}

// ---- quant / size chip ----------------------------------------------------------------

private let quantPattern = try! NSRegularExpression(
    // Optional prefix markers belong to the quant: a standalone "i1 " (imatrix) and a glued "UD-". The core is
    // Q6K and Q4K_M (no underscore after the digit), Q4_K_M and friends, BF16, F16, F32 or MXFP4.
    pattern: #"(?<![A-Za-z0-9_])(?:i1 )?(?:UD-)?(?:[IP]?Q[0-9]+K(?:_[SML])?|[IP]?Q[0-9]+(?:_[A-Z0-9]+)*|BF16|F16|F32|MXFP[0-9]+)(?![A-Za-z0-9_])"#)
private let sizePattern = try! NSRegularExpression(
    pattern: #"(?<![A-Za-z0-9.])[0-9]+(?:\.[0-9]+)?B(?:-A[0-9]+(?:\.[0-9]+)?B)?(?![A-Za-z0-9])"#)

private func firstMatchRange(_ regex: NSRegularExpression, in text: String) -> Range<String.Index>? {
    regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)).flatMap { Range($0.range, in: text) }
}

private func firstMatch(_ regex: NSRegularExpression, in text: String) -> String? {
    firstMatchRange(regex, in: text).map { String(text[$0]) }
}

/// "9B · Q4_0" from a label like "Qwen3.5 9B Q4_0"; the quant alone or the size alone when only one is there; nil for neither.
/// Tokens are case-sensitive, as they appear in the label.
public func modelChipText(_ label: String) -> String? {
    let parts = [firstMatch(sizePattern, in: label), firstMatch(quantPattern, in: label)].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
}

/// The label without the tokens `modelChipText` shows: "Qwen3.5 9B Q4_0" -> "Qwen3.5". Dangling separators and
/// double spaces go with them. A label with no tokens is returned unchanged, and so is one that would end up empty.
public func modelDisplayName(_ label: String) -> String {
    let ranges = [firstMatchRange(sizePattern, in: label), firstMatchRange(quantPattern, in: label)]
        .compactMap { $0 }.sorted { $0.lowerBound > $1.lowerBound }
    guard !ranges.isEmpty else { return label }
    var name = label
    for range in ranges { name.removeSubrange(range) }
    name = name.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    name = name.replacingOccurrences(of: #"(\s[-|,:])(\s[-|,:])+"#, with: "$1", options: .regularExpression)
    name = name.replacingOccurrences(of: #"[(\[]\s*[)\]]"#, with: "", options: .regularExpression)
    name = name.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    name = name.trimmingCharacters(in: CharacterSet(charactersIn: " -_|,:\u{00B7}"))
    return name.isEmpty ? label : name
}

// ---- host order -------------------------------------------------------------------------

/// Hosts in hostOrder first (those without servers are skipped), then the others alphabetically.
public func orderedHosts(hostOrder: [String], servers: [Server]) -> [String] {
    let present = Set(servers.map(\.host))
    var seen = Set<String>()
    let listed = hostOrder.filter { present.contains($0) && seen.insert($0).inserted }
    let extra = present.subtracting(seen).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    return listed + extra
}
