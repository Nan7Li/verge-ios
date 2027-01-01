import Foundation

/// Made-up data, so the app can be tried without a core.
actor Demo: Controlling {
    private var current = CoreConfig(mode: "rule", port: 0, socksPort: 0, mixedPort: 7897, allowLan: true, ipv6: false, logLevel: "info", tun: .init(enable: true))
    private var selected = ["默認代理": "香港 01", "流媒體": "日本 01", "AI 服務": "美國 01", "自動選擇": "香港 02", "GLOBAL": "默認代理"]
    private var closedIDs: Set<String> = []
    private static let nodes: [(String, String, Int?)] = [
        ("香港 01", "Hysteria2", 42), ("香港 02", "Vless", 38), ("香港 03", "Trojan", 65), ("日本 01", "Hysteria2", 58), ("日本 02", "Vless", 91),
        ("新加坡 01", "Shadowsocks", 76), ("新加坡 02", "Trojan", 212), ("美國 01", "Vless", 168), ("美國 02", "Tuic", 340), ("德國 01", "WireGuard", 905),
        ("英國 01", "Trojan", 0), ("台灣 01", "Hysteria2", nil),
    ]

    func version() -> String { "v1.19.36" }
    func config() -> CoreConfig { current }
    func patch(_ change: ConfigChange) {
        switch change {
        case .mode(let mode): current.mode = mode.rawValue
        case .allowLan(let on, _): current.allowLan = on
        case .ipv6(let on): current.ipv6 = on
        }
    }

    func proxies() -> ProxySnapshot {
        let names = Self.nodes.map(\.0)
        var all = Dictionary(uniqueKeysWithValues: Self.nodes.map { name, type, delay in
            (name, Proxy(name: name, type: type, udp: type != "Trojan", history: delay.map { [.init(delay: $0)] }))
        })
        all["DIRECT"] = Proxy(name: "DIRECT", type: "Direct", udp: true, history: [.init(delay: 9)])
        all["REJECT"] = Proxy(name: "REJECT", type: "Reject", udp: true)
        func group(_ name: String, _ type: String, _ members: [String]) {
            all[name] = Proxy(name: name, type: type, udp: true, now: selected[name], all: members)
        }
        group("默認代理", "Selector", ["自動選擇"] + names + ["DIRECT"])
        group("流媒體", "Selector", ["默認代理"] + names.filter { !$0.hasPrefix("德") })
        group("AI 服務", "Selector", ["美國 01", "美國 02", "日本 01", "日本 02", "新加坡 01"])
        group("自動選擇", "URLTest", names)
        group("GLOBAL", "Selector", ["默認代理", "流媒體", "AI 服務", "自動選擇", "DIRECT", "REJECT"] + names)
        return ProxySnapshot(proxies: all, providers: [])
    }

    func select(_ node: String, in group: String) { selected[group] = node }
    func delay(of node: String, provider: String?, url: String, timeout: Int) async throws -> Delay {
        try await Task.sleep(for: .milliseconds(.random(in: 200...900)))
        if url != "https://www.gstatic.com/generate_204" { return .measured(.random(in: 60...420)) }
        guard let base = Self.nodes.first(where: { $0.0 == node })?.2 else { return node == "DIRECT" ? .measured(9) : .measured(133) }
        return Delay(milliseconds: base == 0 ? 0 : max(1, base + .random(in: -8...12)))
    }

    func rules() -> [Rule] {
        let some: [(String, String, String, Int)] = [
            ("RuleSet", "reject", "REJECT", 132), ("RuleSet", "private", "DIRECT", 871), ("RuleSet", "ai", "AI 服務", 64), ("RuleSet", "streaming", "流媒體", 210),
            ("DomainSuffix", "github.com", "默認代理", 48), ("DomainSuffix", "apple.com", "DIRECT", 95), ("DomainKeyword", "google", "默認代理", 377),
            ("Domain", "api.telegram.org", "默認代理", 21), ("IPCIDR", "91.108.4.0/22", "默認代理", 12), ("ProcessName", "ssh", "DIRECT", 3),
            ("GeoSite", "cn", "DIRECT", 1204), ("GeoIP", "CN", "DIRECT", 356), ("Match", "", "默認代理", 540),
        ]
        return some.map { Rule(type: $0.0, payload: $0.1, proxy: $0.2, size: -1, extra: .init(hitCount: $0.3)) }
    }

    func ruleProviders() -> [RuleProvider] {
        let time = ISO8601DateFormatter().string(from: .now.addingTimeInterval(-7200))
        return [("ai", "Domain", 128), ("private", "Classical", 146), ("reject", "Domain", 98_213), ("streaming", "Domain", 1_532)]
            .map { RuleProvider(name: $0.0, behavior: $0.1, vehicleType: "HTTP", ruleCount: $0.2, updatedAt: time) }
    }
    func updateRuleProvider(_ name: String) async throws { try await Task.sleep(for: .seconds(1)) }
    func close(connection id: String?) { if let id { closedIDs.insert(id) } else { closedIDs.formUnion((0..<12).map { "demo-\($0)" }) } }
    func isLoaded() -> Bool { true }
    func save(_ payload: String) {}
    func load(_ payload: String) async throws { try await Task.sleep(for: .seconds(1)) }
    func resolve(_ name: String) -> [String] { ["198.18.0.12"] }
    func fetch(_ url: String, via node: String) async throws -> Fetched {
        try await Task.sleep(for: .milliseconds(400))
        let home = node == "DIRECT"
        if url.contains("api6") { throw ControllerError.refused(400, "no IPv6") }
        if url.contains("trace") { return Fetched(status: 200, ms: 88, body: "ip=\(home ? "203.0.113.24" : "198.51.100.7")\nloc=\(home ? "CN" : "JP")\ncolo=\(home ? "HKG" : "NRT")\n") }
        if url.contains("ipinfo") { return Fetched(status: 200, ms: 120, body: #"{"ip":"198.51.100.7","city":"Tokyo","country":"\#(home ? "CN" : "JP")","org":"AS64500 Example Network"}"#) }
        return Fetched(status: 200, ms: 90, body: home ? "203.0.113.24" : "198.51.100.7")
    }
    private var events = [AutomationStatus.Event(id: "1", time: 1_767_200_000, group: "默認代理", previous: "英國 01", selected: "香港 02", failures: 2, reverted: false)]
    func automation() -> AutomationStatus { AutomationStatus(events: events, failures: 0, network: "wifi", sceneProblem: "") }
    func setAutomation(_ automation: Automation) {}
    func revert(_ event: String) { for index in events.indices where events[index].id == event { events[index].reverted = true } }
    func tailscale() -> TailscaleStatus {
        func device(_ name: String, _ address: String, exit: Bool = false) -> TailscaleStatus.Device { .init(id: name, name: name, addrs: [address], online: true, exitOption: exit) }
        return TailscaleStatus(state: "running", login: .init(state: "idle"), own: device("verge-iphone", "100.101.102.103"), peers: [device("macbook", "100.64.0.2"), device("home-server", "100.64.0.3", exit: true)])
    }
    func updateLists() {}
    private var capturing = true
    func isCapturing() -> Bool { capturing }
    func setCapturing(_ on: Bool) { capturing = on }
    func flows() -> [Flow] {
        [Flow(id: 2, method: "GET", url: "https://api.example.com/v1/feed?page=1", host: "api.example.com", path: "/v1/feed?page=1", status: 200, duration: 86, reqSize: 0, resSize: 18_240, rewritten: true),
         Flow(id: 1, method: "POST", url: "https://www.example.com/login", host: "www.example.com", path: "/login", status: 302, duration: 141, reqSize: 320, resSize: 0)]
    }
    func detail(_ id: Int) -> FlowDetail? {
        FlowDetail(proto: "HTTP/2.0", requestHeaders: ["Accept": ["application/json"]], responseHeaders: ["Content-Type": ["application/json"]], actions: id == 2 ? [.init(kind: "body-rewrite", module: "No ads")] : [])
    }
    func body(_ id: Int, response: Bool) -> FlowBody? { response ? FlowBody(data: Data(#"{"items":[1,2,3]}"#.utf8).base64EncodedString()) : nil }
    func certificate() throws -> URL { throw ControllerError.badAddress }
    func read(module: Mitm.Module) -> ModuleInfo { ModuleInfo(format: "surge", meta: .init(name: module.name), arguments: [], issues: [:], ignored: [], rules: []) }
    func moduleStates() -> [ModuleState] { [] }
    nonisolated func queries() -> AsyncThrowingStream<DNSEntry, Error> {
        let names = ["www.youtube.com", "api.github.com", "claude.ai", "www.bilibili.com"]
        return every { DNSEntry(domain: names[$0 % 4], type: $0 % 3 == 0 ? "AAAA" : "A", upstream: "https://223.5.5.5/dns-query", cached: $0 % 5 == 0, answers: ["198.18.0.\($0 % 200 + 1)"], rcode: "NOERROR", delay: 8 + $0 % 30, time: 0) }
    }
    private func isClosed(_ id: String) -> Bool { closedIDs.contains(id) }

    private static func wave(_ tick: Int) -> Traffic {
        let t = Double(tick)
        let down = 6.2 + 5 * sin(t / 3.1) + 3.5 * sin(t / 1.3 + 1) + 2 * sin(t / 7)
        let up = 1.3 + 0.8 * sin(t / 2.3) + 0.4 * sin(t / 1.1)
        return Traffic(up: Int(max(0.1, up) * 1_048_576), down: Int(max(0.3, down) * 1_048_576))
    }

    nonisolated func traffic() -> AsyncThrowingStream<Traffic, Error> {
        every { tick in Self.wave(tick + Store.samples) } before: { (0..<Store.samples).map(Self.wave) }
    }
    nonisolated func memory() -> AsyncThrowingStream<Memory, Error> { every { _ in Memory(inuse: 75_900_000) } }
    nonisolated func connections(every seconds: Int) -> AsyncThrowingStream<ConnectionSnapshot, Error> {
        let hosts: [(String, String, [String], String, String)] = [
            ("www.youtube.com", "Safari", ["日本 01", "流媒體"], "RuleSet", "streaming"), ("rr3---sn-i3b.googlevideo.com", "Safari", ["日本 01", "流媒體"], "RuleSet", "streaming"),
            ("api.github.com", "git", ["香港 01", "默認代理"], "DomainSuffix", "github.com"), ("claude.ai", "Chrome", ["美國 01", "AI 服務"], "RuleSet", "ai"),
            ("gateway.icloud.com", "cloudd", ["DIRECT"], "DomainSuffix", "apple.com"), ("www.bilibili.com", "Chrome", ["DIRECT"], "GeoSite", "cn"),
            ("api.telegram.org", "Telegram", ["香港 01", "默認代理"], "Domain", "api.telegram.org"), ("registry.npmjs.org", "node", ["香港 01", "默認代理"], "Match", ""),
            ("weixin.qq.com", "WeChat", ["DIRECT"], "GeoSite", "cn"), ("ads.example.com", "Chrome", ["REJECT"], "RuleSet", "reject"),
            ("cdn.jsdelivr.net", "Chrome", ["香港 01", "默認代理"], "Match", ""), ("192.168.1.1", "ssh", ["DIRECT"], "ProcessName", "ssh"),
        ]
        let begin = Date.now.addingTimeInterval(-340)
        return AsyncThrowingStream { continuation in
            let task = Task {
                var tick = 0
                while !Task.isCancelled {
                    var list: [Connection] = []
                    for (index, item) in hosts.enumerated() where !(await self.isClosed("demo-\(index)")) {
                        let speed = index == 1 ? 9_400_000 : 190_000 / (index + 1)
                        list.append(Connection(
                            id: "demo-\(index)",
                            metadata: .init(network: index == 1 ? "udp" : "tcp", type: "Mixed", sourceIP: "192.168.1.\(20 + index % 3)", sourcePort: "\(51000 + index * 37)",
                                            destinationPort: index == 11 ? "22" : "443", host: item.0, process: item.1),
                            upload: (tick + 60) * speed / 9, download: (tick + 60) * speed,
                            start: ISO8601DateFormatter().string(from: begin.addingTimeInterval(Double(index) * 21)),
                            chains: item.2, rule: item.3, rulePayload: item.4))
                    }
                    continuation.yield(ConnectionSnapshot(downloadTotal: 1_288_490_188 + tick * 6_000_000, uploadTotal: 299_892_736 + tick * 1_300_000, connections: list))
                    tick += 1
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    nonisolated func logs(level: String) -> AsyncThrowingStream<RawLog, Error> {
        let lines = [
            ("info", "[TCP] 192.168.1.20:51037(Safari) --> www.youtube.com:443 match RuleSet(streaming) using 流媒體[日本 01]"),
            ("info", "[TCP] 192.168.1.21:51074(git) --> api.github.com:443 match DomainSuffix(github.com) using 默認代理[香港 01]"),
            ("warning", "[TCP] dial 默認代理 (match Match/) 192.168.1.22:51111 --> example.org:443 error: connect timeout"),
            ("info", "[UDP] 192.168.1.20:51148 --> weixin.qq.com:443 match GeoSite(cn) using DIRECT"),
            ("error", "[Provider] streaming pull error: context deadline exceeded"),
            ("debug", "[DNS] resolve claude.ai A from tls://1.1.1.1:853"),
        ]
        return every { RawLog(type: lines[$0 % lines.count].0, payload: lines[$0 % lines.count].1) } before: {
            (0..<18).map { RawLog(type: lines[$0 % lines.count].0, payload: lines[$0 % lines.count].1) }
        }
    }

    private nonisolated func every<T: Sendable>(_ make: @escaping @Sendable (Int) -> T, before: () -> [T] = { [] }) -> AsyncThrowingStream<T, Error> {
        let first = before()
        return AsyncThrowingStream { continuation in
            first.forEach { continuation.yield($0) }
            let task = Task {
                var tick = 0
                while !Task.isCancelled {
                    continuation.yield(make(tick))
                    tick += 1
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
