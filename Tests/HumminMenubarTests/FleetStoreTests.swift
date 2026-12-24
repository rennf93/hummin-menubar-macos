import FleetCore
@testable import HumminMenubar
import Observation
import XCTest

/// Health answers by server id; any command can be held back until the test lets it go.
private final class CannedRunner: CommandRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String: (Int32, String)] = [:]
    private var gates: [String: DispatchSemaphore] = [:]
    private var log: [String] = []
    private var reached: [String: XCTestExpectation] = [:]

    func set(_ command: String, exit: Int32, out: String = "") { lock.withLock { answers[command] = (exit, out) } }
    /// Fulfilled when the command starts; it then waits for `open`.
    func hold(_ command: String) -> XCTestExpectation {
        let e = XCTestExpectation(description: command)
        e.assertForOverFulfill = false
        lock.withLock { gates[command] = DispatchSemaphore(value: 0); reached[command] = e }
        return e
    }
    func open(_ command: String) { lock.withLock { gates.removeValue(forKey: command) }?.signal() }
    var actions: [String] { lock.withLock { log.filter { !$0.hasPrefix("health") } } }

    func run(_ command: String, timeout: TimeInterval) -> (exit: Int32, out: String) {
        let (gate, started) = lock.withLock { () -> (DispatchSemaphore?, XCTestExpectation?) in
            log.append(command)
            return (gates[command], reached[command])
        }
        started?.fulfill()
        gate?.wait()
        return lock.withLock { answers[command] } ?? (0, "")
    }
}

@MainActor
final class FleetStoreTests: XCTestCase {
    private var runner: CannedRunner!
    private var defaults: UserDefaults!
    private var logs: String!
    private var clock = Date(timeIntervalSince1970: 1_000_000)

    override func setUp() async throws {
        runner = CannedRunner()
        logs = NSTemporaryDirectory() + "hmb-store-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: logs, withIntermediateDirectories: true)
        setenv("HUMMIN_MENUBAR_LOGS", logs, 1)
        defaults = UserDefaults(suiteName: "hmb-store-tests")
        defaults.removePersistentDomain(forName: "hmb-store-tests")
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: "hmb-store-tests")
        try FileManager.default.removeItem(atPath: logs)
    }

    private func srv(_ id: String, group: String? = nil, host: String = "Mac") -> Server {
        Server(id: id, label: id, host: host, up: "up \(id)", down: "down \(id)", health: "health \(id)", mutexGroup: group)
    }
    private func makeStore(_ servers: [Server], exporters: [String: URL] = [:], telemetry: HostTelemetry? = nil) -> FleetStore {
        FleetStore(servers: servers, hostOrder: ["Mac"], configPath: nil, configError: nil, runner: runner, exporters: exporters,
                   fetchTelemetry: { _ in telemetry }, defaults: defaults, now: { self.clock }, updateInterval: .zero, settle: .zero)
    }
    private func word(_ store: FleetStore, _ server: Server) -> String { store.info(server).state.stateWord }

    /// Returns once the condition holds, re-checking whenever something it read changes.
    private func until(_ condition: @MainActor () -> Bool) async {
        while !condition() {
            await withCheckedContinuation { done in withObservationTracking { _ = condition() } onChange: { done.resume() } }
        }
    }
    private func round(_ store: FleetStore) async {
        store.refresh(force: true)
        await until { !store.checking }
    }

    func testRowsUpdateBeforeTheSlowestCheckEnds() async {
        let fast = srv("fast"), slow = srv("slow"), store = makeStore([fast, slow])
        let slowStarted = runner.hold("health slow")
        store.refresh(force: true)
        await until { store.checks["fast"] == .up }
        await fulfillment(of: [slowStarted], timeout: 5)
        XCTAssertTrue(store.checking)
        XCTAssertEqual(word(store, slow), "Checking...")
        runner.open("health slow")
        await until { !store.checking }
        XCTAssertEqual(word(store, slow), "Running")
    }

    func testStartGoesFromStartingToLoadingToRunning() async {
        let a = srv("a"), store = makeStore([a])
        runner.set("health a", exit: 1)
        await round(store)
        XCTAssertEqual(word(store, a), "Stopped")
        store.perform(.start, on: a)
        XCTAssertEqual(word(store, a), "Starting...")
        await until { store.pending["a"] == nil }
        XCTAssertEqual(word(store, a), "Loading...")
        XCTAssertFalse(store.info(a).state.canStart)
        runner.set("health a", exit: 0)
        await until { !store.checking }
        await round(store)
        XCTAssertEqual(word(store, a), "Running")
    }

    func testAStartThatNeverAnswersIsGivenUpAfterFiveMinutes() async {
        let a = srv("a"), store = makeStore([a])
        runner.set("health a", exit: 1)
        store.perform(.start, on: a)
        await until { store.pending["a"] == nil && !store.checking }
        clock += 299
        await round(store)
        XCTAssertEqual(word(store, a), "Loading...")
        clock += 1
        await round(store)
        XCTAssertEqual(word(store, a), "Stopped")
        XCTAssertEqual(store.info(a).problem?.text, "Started, but never answered")
    }

    func testStopDuringStartRunsAfterItAndEndsStopped() async {
        let a = srv("a"), store = makeStore([a])
        runner.set("health a", exit: 1)
        let starting = runner.hold("up a")
        store.perform(.start, on: a)
        await fulfillment(of: [starting], timeout: 5)
        store.perform(.stop, on: a)
        XCTAssertEqual(word(store, a), "Stopping...")
        XCTAssertEqual(runner.actions, ["up a"])
        runner.open("up a")
        await until { store.pending["a"] == nil }
        XCTAssertEqual(runner.actions, ["up a", "down a"])
        XCTAssertEqual(word(store, a), "Stopped")
        await until { !store.checking }
    }

    func testStopBeforeTheStartCommandRanSkipsIt() async {
        let a = srv("a", group: "gpu"), b = srv("b", group: "gpu"), store = makeStore([a, b])
        let stoppingB = runner.hold("down b")
        store.perform(.start, on: a)
        await fulfillment(of: [stoppingB], timeout: 5)
        store.perform(.stop, on: a)
        runner.open("down b")
        await until { store.pending["a"] == nil && !store.checking }
        XCTAssertEqual(runner.actions, ["down b", "down a"])
    }

    func testAnAnswerFromBeforeAnActionIsDropped() async {
        let a = srv("a"), b = srv("b"), store = makeStore([a, b])
        await round(store)
        let stale = runner.hold("health a") // asked while a still ran
        store.refresh(force: true)
        await fulfillment(of: [stale], timeout: 5)
        let held = runner.hold("down a")
        store.perform(.stop, on: a)
        await fulfillment(of: [held], timeout: 5)
        runner.open("health a") // "up", from before the stop
        await until { !store.checking }
        runner.set("health a", exit: 1)
        runner.open("down a")
        var words: [String] = []
        await until { words.append(word(store, a)); return store.pending["a"] == nil }
        XCTAssertFalse(words.contains("Running"), "\(words)")
        XCTAssertEqual(word(store, a), "Stopped")
        await until { !store.checking }
    }

    func testAMutexStartTakesTheOtherOffLoading() async {
        let a = srv("a", group: "gpu"), b = srv("b", group: "gpu"), store = makeStore([a, b])
        runner.set("health a", exit: 1); runner.set("health b", exit: 1)
        store.perform(.start, on: b)
        await until { store.pending["b"] == nil && !store.checking }
        XCTAssertEqual(word(store, b), "Loading...")
        XCTAssertEqual(store.info(a).stopsNow, ["b"])
        store.perform(.start, on: a)
        XCTAssertEqual(word(store, b), "Stopped")
        await until { store.pending["a"] == nil && !store.checking }
        XCTAssertEqual(store.info(b).alsoStops, ["a"])
    }

    func testAFailedActionShowsItsLastLineUntilTheNextOne() async throws {
        let a = srv("a"), store = makeStore([a])
        runner.set("health a", exit: 1)
        runner.set("up a", exit: 1, out: "Starting\nport 9992 already in use\n")
        store.perform(.start, on: a)
        await until { store.pending["a"] == nil && !store.checking }
        XCTAssertEqual(store.info(a).problem?.text, "Start failed (exit 1): port 9992 already in use")
        XCTAssertEqual(word(store, a), "Stopped")
        XCTAssertEqual(store.failing.map(\.id), ["a"])
        let log = try String(contentsOfFile: logs + "/hummin-menubar-actions.log", encoding: .utf8)
        XCTAssertTrue(log.contains("a start exit=1 cmd=up a\n    Starting\n    port 9992 already in use\n"), log)
        store.perform(.start, on: a)
        XCTAssertNil(store.info(a).problem)
        await until { store.pending["a"] == nil && !store.checking }
        runner.set("health a", exit: 0) // someone started it elsewhere
        await round(store)
        XCTAssertNil(store.info(a).problem)
    }

    func testHealthLogRecordsOnlyChanges() async throws {
        let a = srv("a"), store = makeStore([a])
        for exit: Int32 in [0, 0, 1, 1, 255, 0] {
            runner.set("health a", exit: exit)
            await round(store)
        }
        let lines = try String(contentsOfFile: logs + "/hummin-menubar-health.log", encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines, ["[1000000] a new -> running (exit 0)", "[1000000] a running -> stopped (exit 1)",
                               "[1000000] a stopped -> no response (exit 255)", "[1000000] a no response -> running (exit 0)"])
    }

    func testStopAllStopsWhatIsOnAndRecentListsWhatIsNot() async {
        let servers = ["a", "b", "c"].map { srv($0) }, store = makeStore(servers)
        runner.set("health c", exit: 1)
        await round(store)
        store.stopAll(servers)
        runner.set("health a", exit: 1); runner.set("health b", exit: 1)
        await until { store.pending.isEmpty && !store.checking }
        XCTAssertEqual(Set(runner.actions), ["down a", "down b"])
        XCTAssertEqual(store.recent.map(\.id), ["b", "a"])
        XCTAssertEqual(makeStore(servers).recent.map(\.id), ["b", "a"]) // kept between launches
    }

    func testAHostIsOfflineOnlyWhenItsSensorIsSilentToo() async {
        let a = srv("a", host: "NAS"), b = srv("b", host: "NAS"), url = URL(string: "http://nas.local:9100")!
        for id in ["a", "b"] { runner.set("health \(id)", exit: 255) }
        let silent = makeStore([a, b], exporters: ["NAS": url])
        await round(silent)
        XCTAssertTrue(silent.isOffline("NAS"))
        XCTAssertTrue(silent.info(a).state.canStart)
        let alive = makeStore([a, b], exporters: ["NAS": url], telemetry: HostTelemetry(temperatureC: 40))
        await round(alive)
        await until { alive.telemetry["NAS"] != nil }
        XCTAssertFalse(alive.isOffline("NAS"))
    }

    func testModeIsTheLastLineAndGoesWhenItCannotBeRead() async {
        let a = Server(id: "a", label: "a", host: "Mac", health: "health a", modes: ["all", "off"], modeGet: "mode", modeSet: "set {mode}")
        let store = makeStore([a])
        runner.set("mode", exit: 0, out: "warning: x\noff\n")
        await round(store)
        XCTAssertEqual(store.info(a).mode, "off")
        store.setMode("all", on: a)
        XCTAssertEqual(store.info(a).mode, "all")
        XCTAssertTrue(store.info(a).modePending)
        runner.set("mode", exit: 1)
        await until { store.pendingMode["a"] == nil && !store.checking }
        XCTAssertNil(store.info(a).mode)
        XCTAssertTrue(runner.actions.contains("set all"))
    }
}
