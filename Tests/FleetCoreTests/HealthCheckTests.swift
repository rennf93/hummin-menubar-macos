@testable import FleetCore
import Network
import XCTest

final class HealthCheckTests: XCTestCase {
    // ---- which commands the app answers itself ------------------------------------------

    func testPlainCurlCommandsRunInTheApp() throws {
        let cases: [(String, String, TimeInterval, Bool)] = [
            ("curl -sf -m 2 http://127.0.0.1:9998/health >/dev/null", "http://127.0.0.1:9998/health", 2, true),
            ("curl -sf -m 3 http://nas.local:9992/health > /dev/null", "http://nas.local:9992/health", 3, true),
            ("curl -s -m 2 http://127.0.0.1:4100/api/history >/dev/null 2>&1", "http://127.0.0.1:4100/api/history", 2, false),
            ("curl -sSf 'https://hq.local/health' >/dev/null", "https://hq.local/health", 5, true),
            ("curl -sfm2 \"http://hq.local/health\">/dev/null", "http://hq.local/health", 2, true),
            ("curl -m 60 -s -f http://hq.local/health >/dev/null", "http://hq.local/health", 5, true),
            ("curl -m 0 -sf http://hq.local/health >/dev/null", "http://hq.local/health", 5, true),
        ]
        for (command, url, timeout, fail) in cases {
            let check = try XCTUnwrap(webCheck(for: command), command)
            XCTAssertEqual(check.url.absoluteString, url, command)
            XCTAssertEqual(check.timeout, timeout, command)
            XCTAssertEqual(check.failOnHTTPError, fail, command)
        }
    }

    func testEverythingElseGoesToTheShell() {
        for command in [
            "", "true", "curl -sf http://h/health", // no redirect: the output would matter to someone
            "curl http://h/health >/dev/null",      // no flags: prints progress, nobody writes a check like this
            "curl -sf -m 2 http://h/health | grep -q ok", "curl -sf -m 2 http://h/health >/dev/null | cat",
            "curl -sf -m 2 http://h/health >/dev/null && true", "curl -sf -m 2 http://h/health >/dev/null; false",
            "curl -sf -H 'Authorization: x' http://h/health >/dev/null", "curl -sfL -m 2 http://h/health >/dev/null",
            "curl -sf -X POST http://h/health >/dev/null", "curl -sfk https://h/health >/dev/null",
            "curl -sf http://h/health?a=1 >/dev/null", "curl -sf http://h/health&b=1 >/dev/null",
            "curl -sf \"http://$HOST/health\" >/dev/null", "curl -sf http://$(hostname)/health >/dev/null",
            "curl -sf http://u:p@h/health >/dev/null", "curl -sf http://h/health >/tmp/x",
            "curl -sf 'http://h/health\" >/dev/null", "curl -sf http://h/health http://i/health >/dev/null",
            "curl -sf ftp://h/health >/dev/null", "ssh u@h curl -sf http://h/health >/dev/null", "FOO=1 curl -sf http://h/ >/dev/null",
        ] { XCTAssertNil(webCheck(for: command), command) }
    }

    // ---- what an answer means -------------------------------------------------------------

    func testStatusTable() throws {
        let health = try XCTUnwrap(webCheck(for: "curl -sf http://h:1/health >/dev/null"))
        let models = try XCTUnwrap(webCheck(for: "curl -sf http://h:1/v1/models >/dev/null"))
        let lenient = try XCTUnwrap(webCheck(for: "curl -s http://h:1/health >/dev/null"))
        let table: [(Int, WebCheck, CheckResult)] = [
            (200, health, .up), (204, health, .up), (302, health, .up), (401, health, .down), (404, health, .down),
            (500, health, .down), (503, health, .loading), (503, models, .down), (503, lenient, .up), (404, lenient, .up),
        ]
        for (status, check, result) in table { XCTAssertEqual(webAnswer(status: status, for: check).result, result, "\(status) \(check)") }
    }

    func testErrorTable() {
        func url(_ code: Int, posix: Int32? = nil) -> NSError {
            NSError(domain: NSURLErrorDomain, code: code, userInfo: posix.map {
                [NSUnderlyingErrorKey: NSError(domain: "kCFErrorDomainCFNetwork", code: code,
                                               userInfo: ["_kCFStreamErrorDomainKey": 1, "_kCFStreamErrorCodeKey": Int($0)])]
            } ?? [:])
        }
        let table: [(NSError, CheckResult)] = [
            (url(NSURLErrorCannotConnectToHost, posix: ECONNREFUSED), .down), (url(NSURLErrorCannotConnectToHost), .down),
            (url(NSURLErrorNetworkConnectionLost), .down), (url(NSURLErrorServerCertificateUntrusted), .down),
            (url(NSURLErrorCannotConnectToHost, posix: EHOSTDOWN), .noResponse), (url(NSURLErrorCannotConnectToHost, posix: EHOSTUNREACH), .noResponse),
            (url(NSURLErrorTimedOut), .noResponse), (url(NSURLErrorCannotFindHost), .noResponse), (url(NSURLErrorNotConnectedToInternet), .noResponse),
        ]
        for (error, result) in table { XCTAssertEqual(webAnswer(error: error).result, result, "\(error)") }
    }

    func testShellTable() {
        let table: [(Int32, CheckResult)] = [(0, .up), (1, .down), (7, .down), (22, .down), (-1, .noResponse), (28, .noResponse), (255, .noResponse)]
        for (exit, result) in table { XCTAssertEqual(shellAnswer(exit: exit, out: "").result, result, "\(exit)") }
        XCTAssertEqual(shellAnswer(exit: 255, out: "ssh: connect to host h port 22: Host is down\n").detail,
                       "exit 255: ssh: connect to host h port 22: Host is down")
    }

    // ---- the real thing against a local listener ----------------------------------------------

    func testProberAgainstALocalServer() async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { c in
            c.start(queue: .global())
            c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                let path = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ").dropFirst().first ?? ""
                if path == "/trickle" { // never silent for long, never done
                    c.send(content: Data("HTTP/1.1 200 OK\r\nContent-Length: 6\r\n\r\n".utf8), completion: .idempotent)
                    for i in 1...6 { DispatchQueue.global().asyncAfter(deadline: .now() + Double(i) * 0.1) { c.send(content: Data("x".utf8), completion: .idempotent) } }
                    return
                }
                let status = path == "/moved" ? "302 Found\r\nLocation: /missing" : path == "/load/health" ? "503 Loading" : path == "/health" ? "200 OK" : "404 Not Found"
                c.send(content: Data("HTTP/1.1 \(status)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), completion: .contentProcessed { _ in c.cancel() })
            }
        }
        let ready = expectation(description: "listening")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.start(queue: .global())
        await fulfillment(of: [ready], timeout: 5)
        let port = try XCTUnwrap(listener.port?.rawValue)
        let prober = WebProber()
        func answer(_ path: String, port: UInt16) async throws -> CheckResult {
            await prober.run(try XCTUnwrap(webCheck(for: "curl -sf -m 2 http://127.0.0.1:\(port)\(path) >/dev/null"))).result
        }
        for (path, expected) in [("/health", CheckResult.up), ("/load/health", .loading), ("/missing", .down), ("/moved", .up)] {
            let result = try await answer(path, port: port)
            XCTAssertEqual(result, expected, path)
        }
        let trickle = await prober.run(WebCheck(url: URL(string: "http://127.0.0.1:\(port)/trickle")!, timeout: 0.25, failOnHTTPError: true))
        XCTAssertEqual(trickle, CheckAnswer(.noResponse, "NSURLErrorDomain -999"))
        listener.cancel()
        let refused = try await answer("/health", port: 1) // nothing listens on tcpmux
        XCTAssertEqual(refused, .down)
        prober.finish()
    }
}
