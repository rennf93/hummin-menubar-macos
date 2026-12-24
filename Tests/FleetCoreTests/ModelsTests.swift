import FleetCore
import XCTest

final class ModelsTests: XCTestCase {
    func srv(_ id: String, _ label: String, _ host: String, port: UInt16? = nil, health: String = "", ip: String? = nil) -> Server {
        Server(id: id, label: label, host: host, port: port, health: health, hostIp: ip)
    }

    func testRowsWithTheSameLabelAreOneModel() {
        let groups = modelGroups([srv("n2-q", "Qwen3.5 9B Q4_0", "N2"), srv("nas-e", "Embeddings", "NAS"), srv("x-q", "qwen3.5 9b q4_0 ", "Zed"),
                                  srv("mac-q", "Qwen3.5 9B Q4_0", "Mac"), srv("mac-q8", "Qwen3.5 9B Q8_0", "Mac")], hosts: ["Mac", "NAS", "N2", "Zed"])
        XCTAssertEqual(groups.map { $0.servers.map(\.id) }, [["nas-e"], ["mac-q", "n2-q", "x-q"], ["mac-q8"]])
        XCTAssertEqual(groups.map(\.chip), [nil, "9B \u{00B7} Q4_0", "9B \u{00B7} Q8_0"])
        XCTAssertEqual(groups.map(\.name), ["Embeddings", "Qwen3.5", "Qwen3.5"])
    }

    func testAddress() {
        let web = "curl -sf -m 2 http://127.0.0.1:9998/health >/dev/null"
        XCTAssertEqual(address(of: srv("a", "A", "Mac", port: 9998, health: web)), "http://127.0.0.1:9998")
        XCTAssertEqual(address(of: srv("a", "A", "NAS", port: 9992, health: web, ip: "nas.local")), "http://nas.local:9992")
        XCTAssertEqual(address(of: srv("a", "A", "HQ", health: "curl -sf https://hq.local/glm/health >/dev/null")), "https://hq.local")
        XCTAssertNil(address(of: srv("a", "A", "HQ", port: 1, health: "ssh hq curl -sf http://127.0.0.1:1/health")))
    }

    func testRecentServersFromTheActionsLog() {
        let log = """
            [01:29:45] mac-qwen warm exit=200
            [01:29:48] mac-qwen start exit=0 cmd=launchctl kickstart gui/501/x
            [01:29:51] nas-embed stop exit=1 cmd=ssh nas stop
              nas-gone start exit=0 cmd=x
            [01:30:00] nas-gone start exit=0 cmd=x
            [01:30:01] mac-trim mode=all cmd=echo all
            [11:39:18] mac-qwen restart exit=-1 cmd=x
            """
        XCTAssertEqual(recentServerIDs(fromLog: log, known: ["mac-qwen", "nas-embed", "mac-trim"]), ["mac-qwen", "nas-embed"])
        XCTAssertEqual(recentServerIDs(fromLog: "", known: ["a"]), [])
    }

    func testPushRecentMovesToTheFrontAndKeepsTen() {
        let ten = (0..<10).map { "s\($0)" }
        XCTAssertEqual(pushRecent("s3", onto: ten), ["s3"] + ten.filter { $0 != "s3" })
        XCTAssertEqual(pushRecent("new", onto: ten), ["new"] + ten.dropLast())
    }
}
