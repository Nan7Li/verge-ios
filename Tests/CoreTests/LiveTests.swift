import XCTest
@testable import VergeCore

/// Runs against a real Mihomo when CI started one (see tools/live-test.sh).
final class LiveTests: XCTestCase {
    private var api: Controller!
    private let site = "http://127.0.0.1:19091/"

    override func setUpWithError() throws {
        guard let address = ProcessInfo.processInfo.environment["MIHOMO"] else { throw XCTSkip("no core") }
        api = try Controller(Server(address: address, secret: "test"))
    }

    func testReadsEverything() async throws {
        let version = try await api.version()
        XCTAssertTrue(version.hasPrefix("v1."))
        let config = try await api.config()
        XCTAssertEqual(config.listenPort, 17890)
        let snapshot = try await api.proxies()
        XCTAssertEqual(snapshot.visibleGroups(mode: .rule).map(\.name), ["Main", "Auto"])
        XCTAssertNotNil(snapshot.nodes["P 1/香港"])
        let rules = try await api.rules()
        XCTAssertEqual(rules.map(\.type), ["RuleSet", "DomainSuffix", "Match"])
        let providers = try await api.ruleProviders()
        XCTAssertEqual(providers.map(\.name), ["ads"])
    }

    func testChanges() async throws {
        for node in ["P 1/香港", "DIRECT"] {
            try await api.select(node, in: "Main")
            let now = try await api.proxies().nodes["Main"]?.now
            XCTAssertEqual(now, node)
        }
        for change in [ConfigChange.allowLan(true), .ipv6(false), .mode(.global)] { try await api.patch(change) }
        var config = try await api.config()
        XCTAssertEqual(config.allowLan, true); XCTAssertEqual(config.ipv6, false); XCTAssertEqual(config.runMode, .global)
        try await api.patch(.mode(.rule))
        config = try await api.config()
        XCTAssertEqual(config.runMode, .rule)
        try await api.close(connection: nil)
    }

    func testDelay() async throws {
        let direct = try await api.delay(of: "DIRECT", provider: nil, url: site, timeout: 3000)
        guard case .measured = direct else { return XCTFail("\(direct)") }
        let dead = try await api.delay(of: "HK 01", provider: nil, url: site, timeout: 1000)
        XCTAssertEqual(dead, .failed)
        let provided = try await api.delay(of: "P 1/香港", provider: "sub", url: site, timeout: 1000)
        XCTAssertEqual(provided, .failed)
    }

    func testWrongSecretAndNoServer() async throws {
        let wrong = try Controller(Server(address: api.base.absoluteString, secret: "no"))
        do { _ = try await wrong.version(); XCTFail("accepted") } catch { XCTAssertEqual(error as? ControllerError, .unauthorized) }
        let nobody = try Controller(Server(address: "127.0.0.1:19099"))
        do { _ = try await nobody.version(); XCTFail("accepted") } catch { guard case .unreachable = error as? ControllerError else { return XCTFail("\(error)") } }
    }

    func testStreams() async throws {
        for try await _ in api.traffic() { break }
        for try await value in api.memory() where value.inuse > 0 { break }
        for try await _ in api.connections() { break }
        let lines = api.logs(level: "debug")
        let poke = Task { while !Task.isCancelled { _ = try? await api.delay(of: "DIRECT", provider: nil, url: site, timeout: 1000); _ = try? await URLSession(configuration: proxied).data(from: URL(string: site)!); try? await Task.sleep(for: .milliseconds(300)) } }
        for try await line in lines { XCTAssertFalse(line.payload.isEmpty); break }
        poke.cancel()
    }

    private var proxied: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = ["HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": 17890, "ExceptionsList": [String]()]
        return configuration
    }

    @MainActor
    func testStoreGoesOnlineAndTests() async throws {
        let store = Store(api: api)
        store.testURL = site
        store.start()
        for _ in 0..<50 where store.history.isEmpty || !store.isOnline { try await Task.sleep(for: .milliseconds(200)) }
        XCTAssertTrue(store.isOnline)
        store.test(store.allTestable)
        for _ in 0..<50 where store.progress != nil { try await Task.sleep(for: .milliseconds(200)) }
        XCTAssertNil(store.progress)
        XCTAssertEqual(store.delay(of: "HK 01"), .failed)
        let main = try XCTUnwrap(store.snapshot.nodes["Main"])
        XCTAssertEqual(store.fastest(in: main), "DIRECT")
        XCTAssertNil(store.problem)
        store.stop()
    }
}
