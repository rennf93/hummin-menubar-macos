import XCTest
import FleetCore

final class FleetCoreTests: XCTestCase {
    func srv(_ id: String, label: String? = nil, host: String = "Mac", port: UInt16? = nil, mutex: String? = nil) -> Server {
        Server(id: id, label: label ?? id, host: host, port: port, up: "U", down: "D", health: "H", mutexGroup: mutex)
    }

    // ---- rowState ----------------------------------------------------------------

    func testRowStateFullTable() {
        typealias Row = (check: CheckResult?, starting: Bool, phase: ServerPhase, word: String, buttons: [Bool]) // Start, Stop, Restart
        let idle: [Row] = [
            (nil, false, .checking, "Checking...", [true, false, false]),
            (.up, false, .running, "Running", [false, true, true]),
            (.down, false, .stopped, "Stopped", [true, false, false]),
            (.noResponse, false, .noResponse, "No response", [true, false, false]),
            (.loading, false, .loading, "Loading...", [false, true, false]),
            (nil, true, .loading, "Loading...", [false, true, false]),
            (.up, true, .running, "Running", [false, true, true]),
            (.down, true, .loading, "Loading...", [false, true, false]),
            (.noResponse, true, .loading, "Loading...", [false, true, false]),
            (.loading, true, .loading, "Loading...", [false, true, false]),
        ]
        let busy: [(ServerAction, String, [Bool])] = [
            (.start, "Starting...", [false, true, false]), (.restart, "Restarting...", [false, true, false]), (.stop, "Stopping...", [false, false, false]),
        ]
        for row in idle {
            let s = rowState(check: row.check, pending: nil, starting: row.starting)
            XCTAssertEqual(s.phase, row.phase, "\(row)"); XCTAssertEqual(s.stateWord, row.word, "\(row)")
            XCTAssertEqual([s.canStart, s.canStop, s.canRestart], row.buttons, "\(row)")
            for (action, word, buttons) in busy { // a pending action hides whatever the check says
                let s = rowState(check: row.check, pending: action, starting: row.starting)
                XCTAssertEqual(s.phase, .pending(action), "\(row)"); XCTAssertEqual(s.stateWord, word, "\(row)")
                XCTAssertEqual([s.canStart, s.canStop, s.canRestart], buttons, "\(row) \(action)")
            }
        }
    }

    func testStartOutcome() {
        let t0 = Date(timeIntervalSince1970: 0)
        let table: [(TimeInterval, CheckResult, Bool, StartOutcome)] = [
            (1, .down, false, .waiting), (299, .noResponse, false, .waiting), (300, .down, false, .gaveUp), (300, .noResponse, false, .gaveUp),
            (300, .down, true, .waiting), (1799, .down, true, .waiting), (1800, .down, true, .gaveUp),
            (9999, .up, false, .answered), (9999, .loading, false, .waiting),
        ]
        for (seconds, check, warming, expected) in table {
            XCTAssertEqual(startOutcome(since: t0, now: t0 + seconds, check: check, warming: warming), expected, "\(seconds) \(check) \(warming)")
        }
    }

    // ---- failed actions ------------------------------------------------------------------

    func testFailureTextIsTheLastLineOfTheOutput() {
        let out = "Starting...\n\u{1B}[31mport 9992 already in use\u{1B}[0m\r\n\n  \n"
        XCTAssertEqual(failure(of: .start, exit: 1, out: out),
                       RowProblem(action: .start, text: "Start failed (exit 1): port 9992 already in use", details: "Starting...\nport 9992 already in use"))
        XCTAssertEqual(failure(of: .stop, exit: 3, out: " \n").text, "Stop failed (exit 3)")
        XCTAssertEqual(failure(of: .restart, exit: -1, out: "").text, "Restart timed out")
        XCTAssertEqual(failure(of: .start, exit: 1, out: String(repeating: "x", count: 5000)).text.count, "Start failed (exit 1): ".count + 200)
        XCTAssertEqual(failure(of: .start, exit: 1, out: String(repeating: "x", count: 5000)).details.count, 2000)
    }

    // ---- filter, siblings, commands, ordering ------------------------------

    func testMatches() {
        let s = srv("mac-qwen", label: "Qwen 3.8 27B", host: "NAS", port: 9998)
        for q in ["qwen", "QWEN", "mac-q", "nas", "9998", "999", "27b", ""] { XCTAssertTrue(matches(s, query: q), q) }
        XCTAssertFalse(matches(s, query: "ornith"))
        XCTAssertFalse(matches(srv("x"), query: "9"))
    }

    func testOnlyTheFirstRowOfAnIDStays() {
        var config = MenubarConfig(hostOrder: [], servers: [srv("a", label: "Zed"), srv("b"), srv("a", label: "Copy"), srv("a")])
        XCTAssertEqual(config.dropRepeatedIDs(), ["a"])
        XCTAssertEqual(config.servers.map(\.label), ["Zed", srv("b").label])
        XCTAssertEqual(config.dropRepeatedIDs(), [])
    }

    func testMutexSiblings() {
        let a = srv("a", mutex: "g"), b = srv("b", mutex: "g"), c = srv("c", mutex: "h"), d = srv("d")
        XCTAssertEqual(mutexSiblings(of: a, in: [a, b, c, d]).map(\.id), ["b"])
        XCTAssertEqual(mutexSiblings(of: d, in: [a, b, c, d]), [])
        XCTAssertEqual(mutexSiblings(of: c, in: [a, b, c, d]), [])
    }

    func testCommand() {
        let s = srv("a")
        XCTAssertEqual(command(for: .start, on: s), "U")
        XCTAssertEqual(command(for: .stop, on: s), "D")
        XCTAssertEqual(command(for: .restart, on: s), "D; sleep 2; U")
    }

    func testSortedServers() {
        let cfg = MenubarConfig(hostOrder: ["Mac", "Laptop"], servers: [
            srv("1", label: "zeta", host: "Laptop"), srv("2", label: "beta", host: "Mac"),
            srv("3", label: "Alpha", host: "Other"), srv("4", label: "alpha", host: "Mac"),
            srv("5", label: "Omega", host: "Laptop"),
        ])
        XCTAssertEqual(sortedServers(cfg).map(\.id), ["4", "2", "5", "1", "3"])
    }

    // ---- Process ------------------------------------------------------------------------

    func testPipeDrainDoesNotTimeOut() {
        XCTAssertEqual(Process.runCaptured("/bin/sh", ["-c", "head -c 200000 /dev/zero; exit 3"], timeout: 10).exit, 3)
        XCTAssertEqual(Process.runCaptured("/bin/sh", ["-c", "echo hi; echo there >&2"]).out, "hi\nthere\n")
    }

    func testLogRotatesPastTheCap() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = dir.appendingPathComponent("x.log").path
        Process.appendToLog(log, String(repeating: "a", count: Process.logRotateBytes + 1))
        Process.appendToLog(log, "fresh\n")
        XCTAssertEqual(try String(contentsOfFile: log, encoding: .utf8), "fresh\n")
        XCTAssertEqual(try String(contentsOfFile: log + ".old", encoding: .utf8).count, Process.logRotateBytes + 1)
        Process.appendToLog(log, "more\n")
        XCTAssertEqual(try String(contentsOfFile: log, encoding: .utf8), "fresh\nmore\n")
    }

    func testDeadlineKills() {
        let start = Date()
        let r = Process.runCaptured("/bin/sh", ["-c", "echo waiting for ssh; sleep 30"], timeout: 0.2)
        XCTAssertEqual(r.exit, -1)
        XCTAssertEqual(r.out, "waiting for ssh\n") // what it said before the deadline is the reason to show
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }
}
