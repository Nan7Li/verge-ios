import XCTest
@testable import VergeCore

final class CoreTests: XCTestCase {
    func testServerAddresses() {
        func url(_ text: String) -> String? { Server(address: text).url?.absoluteString }
        XCTAssertEqual(url(" 192.168.1.2 "), "http://192.168.1.2:9090")
        XCTAssertEqual(url("192.168.1.2:9097"), "http://192.168.1.2:9097")
        XCTAssertEqual(url("https://core.example.com/"), "https://core.example.com")
        XCTAssertEqual(url("http://10.0.0.1:9090/ui/?hostname=a#/proxies"), "http://10.0.0.1:9090")
        XCTAssertEqual(url("https://example.com/mihomo/"), "https://example.com/mihomo")
        XCTAssertEqual(url("[fd00::1]:9090"), "http://[fd00::1]:9090")
        XCTAssertNil(url("")); XCTAssertNil(url("ftp://a")); XCTAssertNil(url("http://"))
    }

    func testExposedOnlyForPlainPublicAddresses() {
        for safe in ["192.168.1.2", "10.1.1.1", "172.31.0.1", "100.100.1.1", "router", "mac.local", "[fd00::1]:9090", "https://example.com"] {
            XCTAssertFalse(Server(address: safe).isExposed, safe)
        }
        for open in ["8.8.8.8", "172.32.0.1", "example.com:9090", "100.128.0.1"] { XCTAssertTrue(Server(address: open).isExposed, open) }
    }

    func testSecretIsNotInTheSavedList() throws {
        let data = try JSONEncoder().encode(Server(name: "a", address: "b", secret: "hidden"))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("hidden"))
    }

    func testDelayTiersMatchVerge() {
        XCTAssertEqual([0, 1, 199, 200, 799, 800].map { Delay(milliseconds: $0).tier }, [.failed, .low, .low, .slow, .slow, .high])
        XCTAssertEqual(Delay.untested.tier, .untested)
    }

    func testNumbers() {
        XCTAssertEqual(bytes(0).text, "0 B")
        XCTAssertEqual(bytes(1023).text, "1.0 KB")
        XCTAssertEqual(bytes(1_288_490_188).text, "1.2 GB")
        XCTAssertEqual(rate(2_516_582).text, "2.4 MB/s")
    }

    func testChartScaleCoversThePeak() {
        for peak in [0, 1, 1500, 999_999, 23_488_102, 5_000_000_000] {
            let scale = ChartScale(peak: peak)
            XCTAssertGreaterThanOrEqual(scale.top * scale.divisor, Double(peak))
            XCTAssertEqual(scale.labels.count, 5)
            XCTAssertEqual(scale.labels[0], "0")
        }
    }

    func testCurveStaysFlatAtPeaks() {
        XCTAssertEqual(slopes([0, 5, 0]), [0, 0, 0])
        XCTAssertEqual(slopes([0, 1, 2])[1], 1)
        XCTAssertEqual(slopes([3]), [0])
    }

    func testDates() {
        XCTAssertNotNil(parseDate("2027-01-02T00:42:14.5956707+08:00"))
        XCTAssertNil(parseDate("1970-01-01T08:00:00+08:00"))
        XCTAssertNil(parseDate("0001-01-01T00:00:00Z"))
    }

    func testRouteStopsAtALoop() {
        let snapshot = ProxySnapshot(proxies: ["A": Proxy(name: "A", type: "Selector", now: "B", all: ["B"]), "B": Proxy(name: "B", type: "Selector", now: "A", all: ["A"])], providers: [])
        XCTAssertEqual(snapshot.route(from: "A"), ["A", "B"])
    }

    func testProviderNodesAndOrder() {
        let proxies = [
            "GLOBAL": Proxy(name: "GLOBAL", type: "Selector", all: ["Z", "B"]), "Z": Proxy(name: "Z", type: "Selector", all: ["P", "Twice"]),
            "B": Proxy(name: "B", type: "Selector", all: ["P"]), "Hidden": Proxy(name: "Hidden", type: "Selector", hidden: true, all: []),
        ]
        func provider(_ name: String, _ nodes: [String]) -> ProxyProvider { ProxyProvider(name: name, vehicleType: "HTTP", proxies: nodes.map { Proxy(name: $0, type: "Vless") }) }
        let snapshot = ProxySnapshot(proxies: proxies, providers: [provider("one", ["P", "Twice"]), provider("two", ["Twice"])])
        XCTAssertEqual(snapshot.visibleGroups(mode: .rule).map(\.name), ["Z", "B"])
        XCTAssertEqual(snapshot.nodes["P"]?.provider, "one")
        XCTAssertNil(snapshot.nodes["Twice"])
    }

    @MainActor
    func testConnectionRatesAndClosedList() throws {
        func snapshot(_ items: [(String, Int)]) throws -> ConnectionSnapshot {
            let list = items.map { #"{"id":"\#($0.0)","metadata":{"host":"a.test","destinationPort":"443"},"upload":0,"download":\#($0.1),"start":"2027-01-02T00:42:14.5+08:00","chains":["HK","Main"],"rule":"Match","rulePayload":""}"# }
            return try JSONDecoder().decode(ConnectionSnapshot.self, from: Data(#"{"downloadTotal":9,"uploadTotal":1,"connections":[\#(list.joined(separator: ","))]}"#.utf8))
        }
        let store = Store(api: Demo())
        store.add(try snapshot([("1", 100), ("2", 5)]))
        store.add(try snapshot([("1", 350)]))
        XCTAssertEqual(store.connections.map(\.downRate), [250])
        XCTAssertEqual(store.connections[0].route, ["Main", "HK"])
        XCTAssertEqual(store.closed.map(\.id), ["2"])
        store.connectionsPaused = true
        store.add(try JSONDecoder().decode(ConnectionSnapshot.self, from: Data(#"{"downloadTotal":0,"uploadTotal":0,"connections":null}"#.utf8)))
        XCTAssertEqual(store.connections.count, 1)
        store.connectionsPaused = false
        XCTAssertEqual(store.connections.count, 0)
    }
}
