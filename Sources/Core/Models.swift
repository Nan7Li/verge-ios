import Foundation

struct CoreVersion: Decodable { var version: String }

enum RunMode: String, Codable, CaseIterable, Sendable { case rule, global, direct }

struct CoreConfig: Decodable, Equatable, Sendable {
    struct Tun: Decodable, Equatable, Sendable { var enable: Bool }
    var mode: String
    var port: Int?
    var socksPort: Int?
    var mixedPort: Int?
    var allowLan: Bool?
    var ipv6: Bool?
    var logLevel: String?
    var tun: Tun?

    enum CodingKeys: String, CodingKey {
        case mode, port, ipv6, tun
        case socksPort = "socks-port", mixedPort = "mixed-port", allowLan = "allow-lan", logLevel = "log-level"
    }

    var runMode: RunMode? { RunMode(rawValue: mode.lowercased()) }
    /// The port other programs use. Nil when the core reports none.
    var listenPort: Int? { [mixedPort, port, socksPort].compactMap { $0 }.first { $0 > 0 } }
}

/// One line of `/proxies`: a node, or a group when `all` is present.
struct Proxy: Decodable, Equatable, Sendable, Identifiable {
    struct Sample: Decodable, Equatable, Sendable { var delay: Int }
    var name: String
    var type: String
    var udp: Bool?
    var hidden: Bool?
    var now: String?
    var all: [String]?
    var history: [Sample]?
    var testUrl: String?
    /// Filled in by the client for nodes that only exist inside a provider.
    var provider: String?

    var id: String { name }
    var isGroup: Bool { all != nil }
    var delay: Delay { history?.last.map { Delay(milliseconds: $0.delay) } ?? .untested }
    /// The core only lets people choose inside these; a load balancer has no single choice.
    var isSelectable: Bool { ["Selector", "URLTest", "Fallback"].contains(type) }
    var isBuiltIn: Bool { ["Direct", "Reject", "RejectDrop", "Compatible", "Pass", "Dns"].contains(type) }
}

/// A missing measurement is unknown, never 0 ms.
enum Delay: Equatable, Hashable, Sendable {
    case untested, failed, measured(Int)
    init(milliseconds: Int) { self = milliseconds > 0 ? .measured(milliseconds) : .failed }

    enum Tier: CaseIterable, Sendable { case low, slow, high, failed, untested }
    /// Same limits as Verge on the desktop.
    var tier: Tier {
        switch self {
        case .untested: .untested
        case .failed: .failed
        case .measured(let ms): ms < 200 ? .low : ms < 800 ? .slow : .high
        }
    }
    /// Smaller is better; nodes without a result go last.
    var order: Int {
        switch self {
        case .measured(let ms): ms
        case .failed: .max - 1
        case .untested: .max
        }
    }
}

struct ProxySnapshot: Equatable, Sendable {
    var groups: [Proxy] = []
    var nodes: [String: Proxy] = [:]

    init() {}
    init(proxies: [String: Proxy], providers: [ProxyProvider]) {
        nodes = proxies
        // A name that two providers share cannot be resolved, so its details stay unknown.
        var found: [String: Proxy] = [:], repeated: Set<String> = []
        for provider in providers where provider.vehicleType != "Compatible" {
            for var node in provider.proxies ?? [] where proxies[node.name] == nil {
                if found[node.name] != nil { repeated.insert(node.name) }
                node.provider = provider.name
                found[node.name] = node
            }
        }
        for (name, node) in found where !repeated.contains(name) { nodes[name] = node }

        // GLOBAL lists everything in the order of the configuration file.
        var order: [String: Int] = [:]
        for (index, name) in (proxies["GLOBAL"]?.all ?? []).enumerated() where order[name] == nil { order[name] = index }
        groups = proxies.values.filter { $0.isGroup && $0.hidden != true }.sorted {
            (order[$0.name] ?? .max, $0.name) < (order[$1.name] ?? .max, $1.name)
        }
    }

    func visibleGroups(mode: RunMode?) -> [Proxy] {
        switch mode {
        case .global: groups.filter { $0.name == "GLOBAL" }
        case .direct: []
        default: groups.filter { $0.name != "GLOBAL" }
        }
    }

    /// Follows the selections down to the real node, for example Main → Auto → HK 01. Stops at a loop.
    func route(from name: String) -> [String] {
        var route = [name], seen: Set = [name]
        while let next = nodes[route[route.count - 1]]?.now, !next.isEmpty, seen.insert(next).inserted { route.append(next) }
        return route
    }

    /// What can be tested inside a group: its real nodes, not other groups or REJECT.
    func testable(in group: Proxy) -> [String] {
        (group.all ?? []).filter { name in
            guard let node = nodes[name] else { return false }
            return !node.isGroup && (!node.isBuiltIn || node.type == "Direct")
        }
    }
}

struct ProxyProvider: Decodable, Sendable {
    var name: String
    var vehicleType: String
    var proxies: [Proxy]?
    var updatedAt: String?
}

struct RuleProvider: Decodable, Equatable, Sendable, Identifiable {
    var name: String
    var behavior: String?
    var vehicleType: String
    var ruleCount: Int?
    var updatedAt: String?
    var id: String { name }
}

struct Rule: Decodable, Equatable, Sendable {
    struct Extra: Decodable, Equatable, Sendable { var hitCount: Int?; var disabled: Bool? }
    var type: String
    var payload: String
    var proxy: String
    var size: Int?
    var extra: Extra?
}

enum Outbound: Hashable, CaseIterable, Sendable {
    case proxy, direct, reject
    init(target: String) {
        switch target.uppercased() {
        case "DIRECT": self = .direct
        case "REJECT", "REJECT-DROP": self = .reject
        default: self = .proxy
        }
    }
}

struct Traffic: Decodable, Equatable, Sendable { var up: Int; var down: Int }
struct Memory: Decodable, Sendable { var inuse: Int }

struct ConnectionSnapshot: Decodable, Sendable {
    var downloadTotal: Int
    var uploadTotal: Int
    /// The core sends null when there are none.
    var connections: [Connection]?
}

struct Connection: Decodable, Equatable, Sendable, Identifiable {
    struct Metadata: Decodable, Equatable, Sendable {
        var network: String?
        var type: String?
        var sourceIP: String?
        var sourcePort: String?
        var destinationIP: String?
        var destinationPort: String?
        var host: String?
        var sniffHost: String?
        var process: String?
        var processPath: String?
    }
    var id: String
    var metadata: Metadata
    var upload: Int
    var download: Int
    var start: String?
    /// The core lists the real node first and the group the rule named last.
    var chains: [String]
    var rule: String
    var rulePayload: String?

    // Worked out by the app from two snapshots.
    var upRate = 0
    var downRate = 0

    enum CodingKeys: String, CodingKey { case id, metadata, upload, download, start, chains, rule, rulePayload }

    var host: String {
        [metadata.host, metadata.sniffHost, metadata.destinationIP].compactMap { $0 }.first { !$0.isEmpty } ?? "—"
    }
    var target: String {
        let host = host.contains(":") ? "[\(host)]" : host
        return (metadata.destinationPort).map { "\(host):\($0)" } ?? host
    }
    var source: String { [metadata.sourceIP, metadata.sourcePort].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ":") }
    var process: String? {
        if let name = metadata.process, !name.isEmpty { return name }
        guard let path = metadata.processPath, !path.isEmpty else { return nil }
        return path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init)
    }
    var route: [String] { chains.reversed() }
    var outbound: Outbound { Outbound(target: chains.first ?? "DIRECT") }
    var ruleText: String { (rulePayload ?? "").isEmpty ? rule : "\(rule) · \(rulePayload!)" }
    var startDate: Date? { start.flatMap(parseDate) }

    func matches(_ text: String) -> Bool {
        text.isEmpty || ([target, source, process ?? "", ruleText] + chains).contains { $0.localizedCaseInsensitiveContains(text) }
    }
}

struct LogLine: Equatable, Sendable, Identifiable {
    enum Level: String, CaseIterable, Sendable { case error, warning, info, debug }
    var id: Int
    var time: Date
    var level: Level
    var text: String
}

struct RawLog: Decodable, Sendable {
    var type: String
    var payload: String
}

/// The core writes up to nine digits after the seconds, which the system parser refuses.
func parseDate(_ text: String) -> Date? {
    let short = text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
    guard let date = ISO8601DateFormatter().date(from: short), date.timeIntervalSince1970 > 86400 else { return nil }
    return date
}
