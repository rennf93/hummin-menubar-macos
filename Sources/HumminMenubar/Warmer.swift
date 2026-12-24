import Foundation

// Minimal HTTP helpers for warm-up: URLSession only, no shell, cancellable via
// the Task. Health polls are cheap 4s requests; the "Hi" completion may run for
// minutes on a cold lazy-mmap server, so its resource timeout is generous.
enum Warmer {
    static func waitUntilHealthy(base: String, bearer: String?, deadline: Date) async -> Bool {
        while Date() < deadline {
            if Task.isCancelled { return false }
            let status = await status(for: request(base + "/health", bearer: bearer, method: "GET"), idleTimeout: 4)
            if status == 200 { return true }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
        return false
    }

    // llama-server GET /slots: any slot with is_processing means it is mid-request
    static func isBusy(base: String, bearer: String?) async -> Bool {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 5
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request(base + "/slots", bearer: bearer, method: "GET")),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let slots = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return false }
        return slots.contains { ($0["is_processing"] as? Bool) == true }
    }

    static func sayHi(base: String, bearer: String?) async -> Int {
        let body: [String: Any] = ["messages": [["role": "user", "content": "Hi"]], "max_tokens": 1]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return -1 }
        var request = request(base + "/v1/chat/completions", bearer: bearer, method: "POST")
        request.httpBody = data
        return await status(for: request, idleTimeout: 3600, resourceTimeout: 3600)
    }

    private static func request(_ url: String, bearer: String?, method: String) -> URLRequest {
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = method
        if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        return request
    }

    private static func status(for request: URLRequest, idleTimeout: TimeInterval, resourceTimeout: TimeInterval? = nil) async -> Int {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = idleTimeout
        if let resourceTimeout { config.timeoutIntervalForResource = resourceTimeout }
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (_, response) = try await session.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode ?? -1
        } catch {
            return -1
        }
    }
}
