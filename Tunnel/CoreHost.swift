import Foundation

/// What the extension does with the core: configuration, tunnel, and what the app asks for.
actor CoreHost {
    static let addresses = (v4: "172.19.0.1", v6: "fdfe:dcba:9876::1", dns: "172.19.0.2", mtu: 4064)
    let client = CoreClient()
    let automation: Automation
    private let home: URL, port: Int, secret: String
    private var loaded = false, capturing = false
    private var gate: Gate?
    private var saved: URL { home.appending(path: "config.json") }
    private var running: URL { home.appending(path: "running.json") }

    /// The Clash interface listens on `port`, the core's own sessions on the one after it.
    init(home: URL, port: Int, secret: String) { self.home = home; self.port = port; self.secret = secret; automation = Automation(client: client, home: home) }

    /// `fresh`: the app sends the configuration in a moment. Until then nothing may leave the phone unproxied.
    func start(fresh: Bool, dns: [String], tunnel: Int32?, workers: UInt32 = 0) async throws {
        if !fresh, !FileManager.default.fileExists(atPath: saved.path) { throw CoreSession.Failure(message: "no configuration yet, open the app first") }
        var options = ConcordIosOptions()
        options.worker_threads = workers
        guard concord_start(&options) == 0 else { throw CoreSession.Failure(message: "the core did not start") }
        try await client.call("core.hello", CoreClient.hello)
        try await client.call("core.init", ["home": home.path])
        if !dns.isEmpty { try await client.call("network.update", ["dnsServers": dns]) }
        if fresh { try await client.call("config.apply", ["source": ["fallback": ["reason": "waiting for the app", "host": host]]]) }
        else { try await apply(Data(contentsOf: saved)) }
        try await client.call("engine.start")
        if let tunnel {
            let own = Self.addresses
            try await client.call("tun.start", ["source": ["kind": "inherited", "handle": concord_adopt_fd(tunnel)], "mtu": own.mtu,
                                                "address": [own.v4 + "/30", own.v6 + "/126"], "dns": [own.dns]])
        }
        let gate = try Gate(port: port + 1, secret: secret) { [weak self] method, params in
            guard let self else { throw CoreSession.Failure(message: "stopped") }
            return try await answer(method, params)
        }
        try await gate.open()
        self.gate = gate
        await automation.start()
    }

    func stop() async {
        await automation.stop()
        gate?.close()
        _ = try? await client.call("tun.stop")
        _ = try? await client.call("engine.stop")
    }

    func sleep() async { _ = try? await client.call("network.closeIdle") }

    func networkChanged(interface: String?, dns: [String]) async {
        var change: [String: Any] = ["interfaceChanged": true, "dnsServers": dns]
        change["defaultInterface"] = interface
        _ = try? await client.call("network.update", change)
    }

    private var host: [String: Any] { ["externalController": "127.0.0.1:\(port)", "secret": secret] }

    private func answer(_ method: String, _ params: [String: Any]) async throws -> Any {
        switch method {
        case "verge.state": return ["loaded": loaded, "capturing": capturing]
        case "verge.capture":
            let on = params["on"] as? Bool ?? false
            try await client.call("config.patch", ["options": ["mitmCapture": on]])
            capturing = on
            return [:] as [String: Any]
        case "verge.certificate":
            func pem(_ answer: Any) -> String? { ((answer as? [String: Any])?["certificate"] as? [String: Any])?["pem"] as? String }
            var text = pem(try await client.call("mitm.certificate"))
            if text == nil { text = pem(try await client.call("mitm.generateCertificate")) }
            guard let der = text.flatMap({ Data(base64Encoded: $0.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("-") }.joined()) }) else { throw CoreSession.Failure(message: "no certificate") }
            gate?.certificate = der
            return ["path": Gate.certificatePath]
        case "verge.load", "verge.save":
            guard let text = params["config"] as? String else { throw CoreSession.Failure(message: "no configuration") }
            let data = Data(text.utf8)
            if method == "verge.load" { try await apply(data, selection: params["selection"] as? [String: String]) }
            try data.write(to: saved, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return [:] as [String: Any]
        case "verge.automation": return try await automation.status
        case "verge.setAutomation":
            try await automation.set(JSONSerialization.data(withJSONObject: params), keep: true)
            return [:] as [String: Any]
        case "verge.revert":
            try await automation.revert(params["id"] as? String ?? "")
            return [:] as [String: Any]
        default: throw CoreSession.Failure(message: "unknown method \(method)")
        }
    }

    private func apply(_ data: Data, selection: [String: String]? = nil) async throws {
        guard let config = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CoreSession.Failure(message: "the configuration is not an object") }
        let before = try? Data(contentsOf: running)
        try JSONSerialization.data(withJSONObject: Self.clean(config)).write(to: running, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var whole: [String: Any] = ["path": running.path, "host": host, "options": ["mitmCapture": capturing]]
        var kept = selection
        if kept == nil, loaded { kept = ((try? await client.call("config.general")) as? [String: Any])?["selections"] as? [String: String] }
        if let kept { whole["selection"] = kept }
        do {
            try await client.call("config.apply", ["source": ["whole": whole]])
            loaded = true
            // Scripts that modules name by address are downloaded beside the traffic.
            if let mitm = config["mitm"] as? [String: Any], (mitm["modules"] as? [Any])?.isEmpty == false { Task { [client] in _ = try? await client.call("mitm.fetchModule") } }
        } catch {
            // A refused configuration leaves the core with none, so the one before comes back.
            if loaded, let before, (try? before.write(to: running, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil {
                _ = try? await client.call("config.apply", ["source": ["whole": whole]])
            }
            throw error
        }
    }

    /// The app decides how the core is reached and what listens; a subscription does not.
    static func clean(_ config: [String: Any]) -> [String: Any] {
        var config = config
        for key in ["external-controller", "external-controller-tls", "external-controller-unix", "external-controller-pipe", "external-controller-cors", "external-ui",
                    "external-ui-url", "external-ui-name", "external-doh-server", "secret", "listeners", "tunnels", "ss-config", "vmess-config", "tuic-server",
                    "interface-name", "routing-mark", "ntp", "tun"] { config[key] = nil }
        config["find-process-mode"] = "off" // iOS does not tell which app a connection belongs to
        config["geo-auto-update"] = false
        var profile = config["profile"] as? [String: Any] ?? [:]
        profile["store-selected"] = true
        config["profile"] = profile
        // The tunnel sends every DNS query here, so the core must answer them.
        var dns = config["dns"] as? [String: Any] ?? [:]
        if dns["enable"] as? Bool != true {
            dns["enable"] = true
            dns["enhanced-mode"] = "fake-ip"
            dns["nameserver"] = ["https://223.5.5.5/dns-query", "https://1.12.12.12/dns-query"]
            dns["fake-ip-filter"] = (dns["fake-ip-filter"] as? [String] ?? []) + ["*.lan", "*.local", "+.push.apple.com", "captive.apple.com", "time.*.com", "+.stun.*.*"]
        }
        dns["listen"] = nil
        config["dns"] = dns
        return config
    }
}
