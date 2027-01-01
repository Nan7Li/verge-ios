import XCTest
@testable import VergeCore

/// Runs against the real core when CI started one (see tools/live-test.sh).
final class LiveTests: XCTestCase {
    private var api: Controller!
    private let site = "http://127.0.0.1:19081/"

    override func setUpWithError() throws {
        guard let address = ProcessInfo.processInfo.environment["CORE"] else { throw XCTSkip("no core") }
        api = try Self.controller(address)
    }
    private static func controller(_ address: String, secret: String = "test") throws -> Controller {
        try Controller(Server(port: URL(string: address)?.port ?? 0, secret: secret))
    }

    func testReadsEverything() async throws {
        let version = try await api.version()
        XCTAssertFalse(version.isEmpty)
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
        for change in [ConfigChange.ipv6(false), .mode(.global)] { try await api.patch(change) }
        var config = try await api.config()
        XCTAssertEqual(config.ipv6, false); XCTAssertEqual(config.runMode, .global)
        try await api.patch(.mode(.rule))
        config = try await api.config()
        XCTAssertEqual(config.runMode, .rule)
        try await api.close(connection: nil)
    }

    func testFirstConfiguration() async throws {
        let core = try Self.controller(ProcessInfo.processInfo.environment["FRESH"]!)
        var loaded = try await core.isLoaded()
        XCTAssertFalse(loaded)
        // A subscription cannot move the controller or open a port.
        let source = "mixed-port: 1\nallow-lan: true\nsecret: other\nexternal-controller: 0.0.0.0:1\n" + ProfileTests.text
        let compiled = try await ProfileTests.engine.compile(.init(source: source, name: "", id: ""), keep: CoreSettings().keep)
        try await core.load(compiled.payload)
        loaded = try await core.isLoaded()
        XCTAssertTrue(loaded)
        try await core.patch(.allowLan(true))
        var config = try await core.config()
        XCTAssertEqual(config.listenPort, CoreSettings.lanPort); XCTAssertEqual(config.allowLan, true)
        try await core.patch(.allowLan(false))
        config = try await core.config()
        XCTAssertEqual(config.mixedPort, 0); XCTAssertEqual(config.allowLan, false)
        // A wrong one is refused and changes nothing.
        do { try await core.load(#"{"rules":["MATCH,Nobody"]}"#); XCTFail("accepted") } catch { guard case .refused = error as? ControllerError else { return XCTFail("\(error)") } }
        let groups = try await core.proxies().visibleGroups(mode: .rule).map(\.all)
        XCTAssertEqual(groups, [["HK"]])
    }

    func testFeatures() async throws {
        try await api.setAutomation(Automation(scenes: [.init(network: .cellular, mode: "direct")]))
        let automation = try await api.automation()
        XCTAssertTrue(automation.events.isEmpty)
        do { _ = try await api.fetch(site, via: "nobody"); XCTFail("no error") } catch { guard case .refused = error as? ControllerError else { return XCTFail("\(error)") } }
        try await api.setCapturing(true)
        let capturing = try await api.isCapturing()
        XCTAssertTrue(capturing)
        let (certificate, _) = try await URLSession.shared.data(from: api.certificate())
        XCTAssertEqual(certificate.first, 0x30)
        let flows = try await api.flows(), states = try await api.moduleStates()
        XCTAssertTrue(flows.isEmpty); XCTAssertTrue(states.isEmpty)
        let text = "#!name=Test\n#!arguments=key:1\n[URL Rewrite]\n^http://a\\.test _ reject\n[MITM]\nhostname = a.test\n"
        let info = try await api.read(module: .init(name: "Test", text: text))
        XCTAssertEqual(info.meta.name, "Test"); XCTAssertTrue(info.issues.isEmpty)
        try await api.setCapturing(false)
        // Every question to the DNS reaches the log.
        let poke = Task { while !Task.isCancelled { _ = try? await api.resolve("localhost"); try? await Task.sleep(for: .milliseconds(300)) } }
        var seen = 0
        for try await entry in api.queries() { XCTAssertFalse(entry.domain.isEmpty); seen += 1; if seen == 10 { break } }
        poke.cancel()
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
        let wrong = try Self.controller(api.base.absoluteString, secret: "no")
        do { _ = try await wrong.version(); XCTFail("accepted") } catch { XCTAssertEqual(error as? ControllerError, .unauthorized) }
        let nobody = try Self.controller("http://127.0.0.1:19099")
        do { _ = try await nobody.version(); XCTFail("accepted") } catch { guard case .unreachable = error as? ControllerError else { return XCTFail("\(error)") } }
    }

    func testStreams() async throws {
        for try await _ in api.traffic() { break }
        for try await value in api.memory() where value.inuse > 0 { break }
        for try await _ in api.connections(every: 1) { break }
        let lines = api.logs(level: "debug")
        // URLSession goes around a proxy for loopback addresses, curl does not.
        let poke = Task {
            while !Task.isCancelled {
                let curl = Process()
                curl.executableURL = URL(filePath: "/usr/bin/curl")
                curl.arguments = ["-s", "-m", "2", "-o", "/dev/null", "-x", "http://127.0.0.1:17890", site]
                try? curl.run()
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        for try await line in lines { XCTAssertFalse(line.payload.isEmpty); break }
        poke.cancel()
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
