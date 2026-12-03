import XCTest
import FleetCore

final class TelemetryTests: XCTestCase {
    // Raspberry Pi: thermal zone wins over hwmon, Linux memory names.
    let pi = """
        # HELP node_memory_MemTotal_bytes Memory information field MemTotal_bytes.
        # TYPE node_memory_MemTotal_bytes gauge
        node_memory_MemTotal_bytes 1.6862232576e+10
        node_memory_MemAvailable_bytes 1.0307e+10
        node_memory_MemFree_bytes 8.0e+09
        # TYPE node_thermal_zone_temp gauge
        node_thermal_zone_temp{type="cpu_thermal",zone="0"} 52.6
        node_hwmon_chip_names{chip="thermal_thermal_zone0",chip_name="cpu_thermal"} 1
        node_hwmon_temp_celsius{chip="thermal_thermal_zone0",sensor="temp1"} 52.6
        node_cpu_seconds_total{cpu="0",mode="idle"} 123456.7
        """

    // NAS: no thermal zones; hwmon with a k10temp chip (named only through chip_names), an NVMe that runs hotter, a timestamp on one line.
    let nas = """
        node_memory_MemTotal_bytes 3.4359738368e+10
        node_memory_MemAvailable_bytes 2.4e+10 1700000000000
        node_hwmon_chip_names{chip="pci0000:00_0000:00:18_3",chip_name="k10temp"} 1
        node_hwmon_chip_names{chip="nvme_nvme0",chip_name="nvme"} 1
        node_hwmon_temp_celsius{chip="pci0000:00_0000:00:18_3",sensor="temp1"} 44.5
        node_hwmon_temp_celsius{chip="pci0000:00_0000:00:18_3",sensor="temp2"} 47.25
        node_hwmon_temp_celsius{chip="nvme_nvme0",sensor="temp1"} 58
        """

    // macOS exporter: no Linux names, free + inactive is available, thermal sensors use another metric (ignored).
    let mac = """
        node_memory_free_bytes 8.602632192e+09
        node_memory_inactive_bytes 9.785229312e+09
        node_memory_total_bytes 3.4359738368e+10
        node_thermal_temperature_celsius{sensor="NAND CH0 temp"} 41
        node_thermal_temperature_celsius{sensor="PMU tcal_13397538315810533376"} 51.850006103515625
        """

    func testRaspberryPi() {
        let t = parseNodeExporter(pi)
        XCTAssertEqual(t.temperatureC, 52.6)
        XCTAssertEqual(t.memoryTotalBytes, 1.6862232576e10)
        XCTAssertEqual(t.memoryUsedBytes ?? 0, 1.6862232576e10 - 1.0307e10, accuracy: 1)
        XCTAssertEqual(telemetryLine(t), "53 °C · 6.1 / 15.7 GB")
    }

    func testNasPicksCpuChipOverHotterNvme() {
        let t = parseNodeExporter(nas)
        XCTAssertEqual(t.temperatureC, 47.25)
        XCTAssertEqual(telemetryLine(t), "47 °C · 9.6 / 32.0 GB")
    }

    func testMacUsesFreePlusInactiveAndOmitsTemperature() {
        let t = parseNodeExporter(mac)
        XCTAssertNil(t.temperatureC)
        XCTAssertEqual(t.memoryUsedBytes ?? 0, 3.4359738368e10 - (8.602632192e9 + 9.785229312e9), accuracy: 1)
        XCTAssertEqual(telemetryLine(t), "14.9 / 32.0 GB")
    }

    func testHwmonWithoutCpuChipShowsNoTemperature() {
        let text = """
            node_hwmon_temp_celsius{chip="nvme_nvme0",sensor="temp1"} 58
            node_hwmon_temp_celsius{chip="acpitz",sensor="temp1"} 31
            """
        XCTAssertNil(parseNodeExporter(text).temperatureC)
    }

    func testThermalZoneBeatsHotterHwmonAndTakesMaxOfZones() {
        let text = """
            node_thermal_zone_temp{type="a",zone="0"} 40
            node_thermal_zone_temp{type="b",zone="1"} 61.5
            node_hwmon_temp_celsius{chip="platform_coretemp_0",sensor="temp1"} 90
            """
        XCTAssertEqual(parseNodeExporter(text).temperatureC, 61.5)
    }

    func testCoretempChipNameInChipLabel() {
        let text = """
            node_hwmon_temp_celsius{chip="platform_coretemp_0",sensor="temp1"} 55
            node_hwmon_temp_celsius{chip="nvme_nvme0",sensor="temp1"} 70
            """
        XCTAssertEqual(parseNodeExporter(text).temperatureC, 55)
    }

    func testGarbageYieldsEmpty() {
        XCTAssertEqual(parseNodeExporter(""), .empty)
        XCTAssertEqual(parseNodeExporter("<html>502 Bad Gateway</html>"), .empty)
        XCTAssertEqual(parseNodeExporter("node_memory_MemTotal_bytes NaN\nnode_hwmon_temp_celsius{chip=\"x\" 5"), .empty)
        XCTAssertNil(telemetryLine(.empty))
    }

    func testMemoryNeedsBothTotalAndAvailable() {
        let t = parseNodeExporter("node_memory_MemTotal_bytes 1e9")
        XCTAssertNil(t.memoryTotalBytes)
        XCTAssertNil(telemetryLine(t))
    }

    func testTemperatureAloneStillFormats() {
        XCTAssertEqual(telemetryLine(HostTelemetry(temperatureC: 51.4)), "51 °C")
    }

    // ---- hosts.json ------------------------------------------------------------------

    func testHostExportersGood() {
        let json = #"{"hosts": {"Mac": {"exporter": "http://127.0.0.1:9100"}, "NAS": {"exporter": " http://192.168.50.111:9100 "}, "Laptop": {}, "Bad": {"exporter": "not a url"}, "Ftp": {"exporter": "ftp://x:1"}}}"#
        let (map, problems) = parseHostExporters(Data(json.utf8))
        XCTAssertEqual(map["Mac"]?.absoluteString, "http://127.0.0.1:9100")
        XCTAssertEqual(map["NAS"]?.absoluteString, "http://192.168.50.111:9100")
        XCTAssertEqual(Set(map.keys), ["Mac", "NAS"])
        XCTAssertEqual(problems.count, 2) // Bad and Ftp; Laptop without a key is not a problem
    }

    func testHostExportersSkipOnlyTheBadEntry() {
        let json = #"{"hosts": {"Mac": {"exporter": "http://127.0.0.1:9100"}, "A": 5, "B": {"exporter": 7}, "C": ["x"], "N1": {"exporter": "http://192.168.50.101:9100"}}}"#
        let (map, problems) = parseHostExporters(Data(json.utf8))
        XCTAssertEqual(Set(map.keys), ["Mac", "N1"])
        XCTAssertEqual(problems.count, 3)
        XCTAssertTrue(problems.contains { $0.hasPrefix("A:") } && problems.contains { $0.hasPrefix("B:") } && problems.contains { $0.hasPrefix("C:") })
    }

    func testHostExportersMalformedFile() {
        for text in ["nope", "{}", #"{"hosts": [1]}"#, "[]"] {
            let (map, problems) = parseHostExporters(Data(text.utf8))
            XCTAssertTrue(map.isEmpty, text)
            XCTAssertEqual(problems.count, 1, text)
        }
    }

    func testLoaderLogsProblemsOnce() throws {
        let dir = NSTemporaryDirectory() + "hmb-hosts-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let file = dir + "/hosts.json"
        try Data(#"{"hosts": {"Mac": {"exporter": "http://127.0.0.1:9100"}, "Bad": {"exporter": 7}}}"#.utf8).write(to: URL(fileURLWithPath: file))
        setenv("HUMMIN_MENUBAR_HOSTS", file, 1); setenv("HUMMIN_MENUBAR_LOGS", dir, 1)
        defer { unsetenv("HUMMIN_MENUBAR_HOSTS"); unsetenv("HUMMIN_MENUBAR_LOGS") }
        XCTAssertEqual(Set(Config.loadHostExporters().keys), ["Mac"])
        let log = try String(contentsOfFile: dir + "/hummin-menubar.log", encoding: .utf8)
        XCTAssertEqual(log.split(separator: "\n").count, 1)
        XCTAssertTrue(log.contains("Bad: exporter is not a string"))
    }

    // ---- telemetry state ----------------------------------------------------------------

    func testTelemetryStateKeepsLastGoodThroughOneFailure() {
        let good = HostTelemetry(temperatureC: 50, memoryUsedBytes: 1_073_741_824, memoryTotalBytes: 2_147_483_648)
        var state = HostTelemetryState()
        XCTAssertNil(state.text)                       // nothing fetched yet
        state.record(good)
        XCTAssertEqual(state.text, "50 °C · 1.0 / 2.0 GB")
        state.record(nil)                              // one miss: keep the numbers
        XCTAssertEqual(state.text, "50 °C · 1.0 / 2.0 GB")
        state.record(nil)                              // two in a row: "-"
        XCTAssertEqual(state.text, "-")
        state.record(good)                             // recovered
        XCTAssertEqual(state.text, "50 °C · 1.0 / 2.0 GB")
        state.record(nil); state.record(good); state.record(nil)
        XCTAssertEqual(state.text, "50 °C · 1.0 / 2.0 GB") // failures must be consecutive
    }

    func testTelemetryStateDashWhenNeverGood() {
        var state = HostTelemetryState()
        state.record(nil)
        XCTAssertEqual(state.text, "-")
        var empty = HostTelemetryState()
        empty.record(.empty)                           // answered, nothing usable: also a failure
        XCTAssertEqual(empty.text, "-")
    }

    func testMissingHostsFileIsEmpty() {
        setenv("HUMMIN_MENUBAR_HOSTS", "/nonexistent/hosts.json", 1)
        defer { unsetenv("HUMMIN_MENUBAR_HOSTS") }
        XCTAssertTrue(Config.loadHostExporters().isEmpty)
    }

    // ---- chip ---------------------------------------------------------------------------

    func testChipQuantTokens() {
        for token in ["Q4_0", "Q4_K_M", "Q6_K", "Q8_0", "IQ2_XXS", "IQ4_NL", "BF16", "PQ2_0", "MXFP4"] {
            XCTAssertEqual(modelChipText("Model \(token)"), token, token)
            XCTAssertEqual(modelChipText("Model \(token) (gguf)"), token, token)
        }
    }

    func testChipSizeAndQuant() {
        XCTAssertEqual(modelChipText("Qwen3.5 9B Q4_0"), "9B \u{00B7} Q4_0")
        XCTAssertEqual(modelChipText("Qwen3-35B-A3B Q4_K_M"), "35B-A3B \u{00B7} Q4_K_M")
        XCTAssertEqual(modelChipText("Gemma 2B IQ4_NL"), "2B \u{00B7} IQ4_NL")
        XCTAssertEqual(modelChipText("Tiny 0.8B BF16"), "0.8B \u{00B7} BF16")
    }

    func testChipSizeOnlyAndNone() {
        XCTAssertEqual(modelChipText("Ornith 1.5 35B"), "35B")
        XCTAssertNil(modelChipText("Replay Trimmer"))
        XCTAssertNil(modelChipText("Qwen 3.8"))
        XCTAssertNil(modelChipText("Router 4100"))
    }

    func testChipIsCaseSensitive() {
        XCTAssertNil(modelChipText("model q4_0"))
        XCTAssertNil(modelChipText("model bf16"))
        XCTAssertNil(modelChipText("3b model"))
    }

    func testChipDoesNotMatchInsideWords() {
        XCTAssertNil(modelChipText("QwenQ4_0x"))
        XCTAssertNil(modelChipText("Q4_K_Mx"))
    }

    func testDisplayNameDropsTheChipTokens() {
        let cases: [(label: String, name: String, chip: String?)] = [
            ("Qwen3.5 9B Q4_0", "Qwen3.5", "9B \u{00B7} Q4_0"),
            ("Cyber-Ornith 9B i1 Q6_K", "Cyber-Ornith", "9B \u{00B7} i1 Q6_K"),
            ("Cyber-Ornith 9B i1 IQ2_XXS", "Cyber-Ornith", "9B \u{00B7} i1 IQ2_XXS"),
            ("Qwen3 30B-A3B UD-Q4_K_XL", "Qwen3", "30B-A3B \u{00B7} UD-Q4_K_XL"),
            ("Qwen3.8 9B Q6K", "Qwen3.8", "9B \u{00B7} Q6K"),
            ("Qwen3.8 9B Q4K_M", "Qwen3.8", "9B \u{00B7} Q4K_M"),
            ("Model i1 no quant", "Model i1 no quant", nil),
            ("Cyber-Tiel Coder 35B-A3B MTP Q4_K_M", "Cyber-Tiel Coder MTP", "35B-A3B \u{00B7} Q4_K_M"),
            ("Replay Trimmer", "Replay Trimmer", nil),
            ("Phi 4 BF16", "Phi 4", "BF16"),
            ("Ornith 1.5 35B", "Ornith 1.5", "35B"),
            ("Model - 9B - Q4_0", "Model", "9B \u{00B7} Q4_0"),
            ("Model (9B Q4_0) turbo", "Model turbo", "9B \u{00B7} Q4_0"),
            ("Q4_0", "Q4_0", "Q4_0"), // would end up empty: keep the label
        ]
        for c in cases {
            XCTAssertEqual(modelDisplayName(c.label), c.name, c.label)
            XCTAssertEqual(modelChipText(c.label), c.chip, c.label)
        }
    }

    // ---- host order -----------------------------------------------------------------------

    func testOrderedHosts() {
        func srv(_ host: String) -> Server { Server(id: host + "1", label: "z", host: host) }
        let servers = ["Zed", "NAS", "Mac", "alpha", "N1"].map(srv)
        XCTAssertEqual(orderedHosts(hostOrder: ["Mac", "Laptop", "NAS", "Mac"], servers: servers), ["Mac", "NAS", "alpha", "N1", "Zed"])
    }
}
