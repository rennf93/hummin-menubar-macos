import Foundation

// Health checks: which commands the app can answer itself, and what an answer means for a row.

public enum CheckResult: String, Equatable, Sendable {
    case up = "running", down = "stopped", loading, noResponse = "no response"
}

public struct CheckAnswer: Equatable, Sendable {
    public var result: CheckResult
    public var detail: String // for the health log only
    public init(_ result: CheckResult, _ detail: String) { self.result = result; self.detail = detail }
}

// ---- web checks the app runs itself -----------------------------------------------------

/// A health command that is nothing but a plain curl of one URL.
public struct WebCheck: Equatable, Sendable {
    public var url: URL
    public var timeout: TimeInterval
    public var failOnHTTPError: Bool // curl -f
}

private let webCheckPattern = try! NSRegularExpression(
    // Only -s, -S, -f and -m N, one http(s) URL without any character a shell would interpret, output to /dev/null.
    pattern: #"^\s*curl((?:\s+-(?:[sSf]+|[sSf]*m\s*[0-9]+))+)\s+(["']?)(https?://[A-Za-z0-9._:/%=,+-]+)\2\s*>\s*/dev/null(?:\s+2>\s*&1)?\s*$"#)

/// nil means "run it in the shell": anything this does not recognize completely (pipes, headers, $(...), other flags).
public func webCheck(for command: String) -> WebCheck? {
    guard let m = webCheckPattern.firstMatch(in: command, range: NSRange(command.startIndex..., in: command)),
          let flags = Range(m.range(at: 1), in: command).map({ String(command[$0]) }),
          let url = Range(m.range(at: 3), in: command).flatMap({ URL(string: String(command[$0])) }), url.host != nil else { return nil }
    // like curl, the last -m wins; 0 means no limit there, so the shell checks' 5 s applies
    let seconds = flags.split(whereSeparator: { !$0.isNumber }).last.flatMap { Double($0) } ?? 0
    return WebCheck(url: url, timeout: seconds > 0 ? min(seconds, shellCheckTimeout) : shellCheckTimeout,
                    failOnHTTPError: flags.contains("f"))
}

public let shellCheckTimeout: TimeInterval = 5

public func webAnswer(status: Int, for check: WebCheck) -> CheckAnswer {
    let detail = "HTTP \(status)"
    guard check.failOnHTTPError, status >= 400 else { return CheckAnswer(.up, detail) }
    // llama-server and friends answer 503 on /health while the model loads
    return CheckAnswer(status == 503 && check.url.path.hasSuffix("/health") ? .loading : .down, detail)
}

/// A refused connection means the host is there and the server is not. A timeout, a host that is down or a name
/// that does not resolve says nothing about the server.
public func webAnswer(error: Error) -> CheckAnswer {
    let top = error as NSError
    var posix: Int32?
    var next: NSError? = top
    while let e = next {
        if e.domain == NSPOSIXErrorDomain { posix = Int32(e.code) }
        // CFNetwork's own keys; stream error domain 1 is POSIX
        else if e.userInfo["_kCFStreamErrorDomainKey"] as? Int == 1, let code = e.userInfo["_kCFStreamErrorCodeKey"] as? Int { posix = Int32(code) }
        next = e.userInfo[NSUnderlyingErrorKey] as? NSError
    }
    let silent = [ETIMEDOUT, EHOSTDOWN, EHOSTUNREACH, ENETUNREACH, ENETDOWN].contains(posix ?? 0)
        || (top.domain == NSURLErrorDomain && [NSURLErrorTimedOut, NSURLErrorCancelled, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed,
                                               NSURLErrorNotConnectedToInternet].contains(top.code))
    return CheckAnswer(silent ? .noResponse : .down, "\(top.domain) \(top.code)" + (posix.map { " posix \($0)" } ?? ""))
}

/// exit -1 = missed the deadline, 28 = curl timed out, 255 = ssh could not connect.
public func shellAnswer(exit: Int32, out: String) -> CheckAnswer {
    let tail = outputTail(out, lines: 1)
    let detail = (exit == -1 ? "timed out" : "exit \(exit)") + (tail.isEmpty || exit == 0 ? "" : ": \(tail)")
    switch exit {
    case 0: return CheckAnswer(.up, detail)
    case -1, 28, 255: return CheckAnswer(.noResponse, detail)
    default: return CheckAnswer(.down, detail)
    }
}

/// Runs the web checks of one round the way curl would: no proxy, no cache, no redirects. One session per round:
/// ending it closes its connections, so none holds a server thread between rounds or goes stale before the next.
public final class WebProber: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private var session: URLSession!

    public override init() {
        super.init()
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.httpMaximumConnectionsPerHost = 256 // a silent host must not queue the rows behind it
        config.timeoutIntervalForResource = shellCheckTimeout + 1
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    public func run(_ check: WebCheck) async -> CheckAnswer {
        let request = Task { try await session.data(for: URLRequest(url: check.url, timeoutInterval: check.timeout)) }
        // curl's -m covers the whole request; URLRequest's timeout only the silence between two packets
        let deadline = Task {
            try await Task.sleep(for: .seconds(check.timeout))
            request.cancel()
        }
        defer { deadline.cancel() }
        do {
            let (_, response) = try await request.value
            return webAnswer(status: (response as? HTTPURLResponse)?.statusCode ?? 0, for: check)
        } catch {
            return webAnswer(error: error)
        }
    }

    public func finish() { session.finishTasksAndInvalidate() }

    public func urlSession(_ _: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse,
                           newRequest _: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
