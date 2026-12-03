import Foundation
#if canImport(FleetCore)
import FleetCore
#endif

/// GET <exporter>/metrics with a 2 s deadline. nil = the exporter did not answer.
enum HostTelemetryFetcher {
    static func fetch(_ base: URL) async -> HostTelemetry? {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2
        config.timeoutIntervalForResource = 2
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(from: base.appendingPathComponent("metrics")),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let text = String(data: data, encoding: .utf8) else { return nil }
        return parseNodeExporter(text)
    }
}
