import XCTest
@testable import VergeCore

final class CoreTests: XCTestCase {
    func testServerIsDifferentEveryTime() {
        let (a, b) = (Server.random(), Server.random())
        XCTAssertNotEqual(a.secret, b.secret); XCTAssertGreaterThan(a.secret.count, 24)
        XCTAssertEqual(Server(port: 1234, secret: "").url?.absoluteString, "http://127.0.0.1:1234")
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

final class ProfileTests: XCTestCase {
    static let engine = try! Engine(directory: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Resources/Engine").standardizedFileURL)
    static let text = "proxies: [{name: HK, type: ss, server: a.test, port: 1, cipher: aes-128-gcm, password: \"0123\"}]\nproxy-groups: [{name: Main, type: select, proxies: [HK]}]\nrules: [\"MATCH,Main\"]\n"

    @MainActor
    func testLibrary() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library(folder: folder, engine: Self.engine)
        try await library.add(name: "One", text: Self.text)
        do { try await library.add(name: "Bad", text: "<html>login</html>"); XCTFail("accepted") } catch {}
        XCTAssertEqual(library.profiles.map(\.name), ["One"])
        let id = library.profiles[0].id
        XCTAssertEqual(library.selected?.id, id)
        XCTAssertTrue(library.needsApply)
        library.setApplied(at: .now)
        XCTAssertFalse(library.needsApply)
        try library.change(id) { $0.pins = ["DOMAIN,a.com,DIRECT"]; $0.layer.script = "function main(c){c.x=1;return c}"; $0.layer.scriptOn = true }
        XCTAssertTrue(library.needsApply)
        let again = Library(folder: folder, engine: Self.engine)
        XCTAssertEqual(again.profiles, library.profiles)
        let result = try await again.compile(id, settings: CoreSettings(mode: .global, allowLan: true))
        let config = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.payload.utf8)) as? [String: Any])
        XCTAssertEqual(config["rules"] as? [String], ["DOMAIN,a.com,DIRECT", "MATCH,Main"])
        XCTAssertEqual(config["x"] as? Int, 1); XCTAssertEqual(config["mixed-port"] as? Int, CoreSettings.lanPort); XCTAssertEqual(config["mode"] as? String, "global"); XCTAssertNil(config["ipv6"])
        // A backup brings everything back, also on a phone that has other profiles.
        try again.setSets([RuleSet(id: "x", name: "X", payload: "a.test", target: "Main")])
        let backup = try again.backup(settings: ["look": Data([1])])
        let other = Library(folder: folder.appending(path: "other"), engine: Self.engine)
        try await other.add(name: "Two", text: Self.text)
        let gone = other.profiles[0].id
        XCTAssertThrowsError(try other.restore(Data("{}".utf8)))
        XCTAssertEqual(other.profiles.map(\.name), ["Two"])
        XCTAssertEqual(try other.restore(backup), ["look": Data([1])])
        XCTAssertEqual(other.profiles, again.profiles); XCTAssertEqual(other.sets, again.sets); XCTAssertTrue(other.needsApply)
        XCTAssertEqual(try other.source(id), try again.source(id)); XCTAssertThrowsError(try other.source(gone))
        try again.remove(id)
        XCTAssertNil(again.selected)
        XCTAssertThrowsError(try again.source(id))
    }

    @MainActor
    func testNodePool() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        // A file from 0.1.0, which knew no pool, is still read.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"profiles":[],"global":{"override":"","script":"","overrideOn":true,"scriptOn":false},"changed":0,"applied":0}"#.utf8).write(to: folder.appending(path: "library.json"))
        let library = Library(folder: folder, engine: Self.engine)
        XCTAssertTrue(library.global.overrideOn)
        try await library.add(name: "One", text: Self.text)
        try await library.addNodes("socks5://1.2.3.4:5#Home")
        try await library.addNodes("socks5://1.2.3.4:6#Home")
        XCTAssertEqual(library.manualNodes.map(\.address), ["1.2.3.4:6"])
        let found = await library.profileNodes()
        XCTAssertEqual(found.map { $0.nodes.map(\.name) }, [["HK"]])
        let first = Recipe.Item(node: found[0].nodes[0], name: "")
        let recipe = Recipe(items: [first, .init(node: library.manualNodes[0], name: "Exit", dialer: first.id)], rules: .all)
        try await library.compose(recipe, name: "Mine")
        let made = library.profiles[1]
        XCTAssertEqual(made.recipe, recipe); XCTAssertEqual(made.nodes, 2)
        XCTAssertTrue(try library.source(made.id).contains("dialer-proxy: HK"))
        let again = await library.profileNodes()
        XCTAssertEqual(again.count, 1)
        try await library.compose(recipe, name: "Renamed", id: made.id)
        XCTAssertEqual(Library(folder: folder, engine: Self.engine).profiles.map(\.name), ["One", "Renamed"])
    }

    func testEndlessScriptIsGivenUp() async {
        do {
            _ = try await Self.engine.compile(.init(source: Self.text, name: "", id: "", scripts: ["function main(c){while(true){}}"]))
            XCTFail("finished")
        } catch { XCTAssertTrue(error is EngineError) }
    }

    func testSubscriptionHeaders() {
        let usage = Library.usage("upload=1; download=2; total=10; expire=1800000000")
        XCTAssertEqual(usage, .init(used: 3, total: 10, expires: Date(timeIntervalSince1970: 1_800_000_000)))
        XCTAssertNil(Library.usage("upload=1")); XCTAssertNil(Library.usage(nil))
        XCTAssertEqual(Library.fileName("attachment; filename*=UTF-8''%E9%A6%99%E6%B8%AF.yaml"), "香港")
        XCTAssertEqual(Library.fileName("attachment; filename=\"My Sub.yaml\""), "My Sub")
    }

    func testRouteProbe() {
        func rule(_ type: String, _ payload: String) -> Rule { Rule(type: type, payload: payload, proxy: "X") }
        let rules = [rule("RuleSet", "ads"), rule("DomainSuffix", "b.com"), rule("IPCIDR", "10.0.0.0/9"), rule("IPCIDR", "fd00::/8"), rule("Match", "")]
        func index(_ text: String) -> Int? { RouteProbe(rules: rules, target: text).index }
        XCTAssertEqual(index("https://a.B.com/path"), 1); XCTAssertEqual(index("b.com:443"), 1); XCTAssertEqual(index("ab.com"), 4)
        XCTAssertEqual(index("10.127.0.1"), 2); XCTAssertEqual(index("10.128.0.1"), 4); XCTAssertEqual(index("fd12::1"), 3)
        XCTAssertEqual(RouteProbe(rules: rules, target: "ab.com").unknown.count, 3)
        XCTAssertEqual(RouteProbe(rules: rules, target: "b.com").unknown.map(\.payload), ["ads"])
    }

    func testPinnedRoute() {
        func connection(_ host: String) -> Connection { Connection(id: "", metadata: .init(host: host), upload: 0, download: 0, chains: ["HK", "Main"], rule: "") }
        XCTAssertEqual(PinnedRoute(connection("A.com")).rule, "DOMAIN,a.com,Main")
        XCTAssertEqual(PinnedRoute(connection("1.2.3.4")).rule, "IP-CIDR,1.2.3.4/32,Main,no-resolve")
        XCTAssertEqual(PinnedRoute(connection("fd00::1")).rule, "IP-CIDR6,fd00::1/128,Main,no-resolve")
        var route = PinnedRoute(connection("a.com")); route.value = "a.com,DIRECT"
        XCTAssertNil(route.rule)
        route.kind = .address; route.value = "1.2.3.4/33"
        XCTAssertNil(route.rule)
    }
}
