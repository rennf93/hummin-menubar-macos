import Foundation
#if canImport(FleetCore)
import FleetCore
#endif

/// GET <exporter>/metrics with a 2 s deadline. nil = the exporter did not answer.
enum HostTelemetryFetcher {
    // one session for every fetch: building a session per request every 5 s is wasted work
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2
        config.timeoutIntervalForResource = 2
        return URLSession(configuration: config)
    }()

    static func fetch(_ base: URL) async -> HostTelemetry? {
        guard let (data, response) = try? await session.data(from: base.appendingPathComponent("metrics")),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let text = String(data: data, encoding: .utf8) else { return nil }
        return parseNodeExporter(text)
    }
}
