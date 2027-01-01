import Foundation

/// A list of sites with its own exit, for every profile.
struct RuleSet: Codable, Equatable, Identifiable, Sendable {
    enum Behavior: String, Codable, CaseIterable, Sendable { case domain, ipcidr, classical }
    var id: String
    var name: String
    var behavior = Behavior.domain
    var format = "mrs"
    var url: String?
    /// One rule per line, for a set without an address.
    var payload: String?
    var target = "DIRECT"
    var on = true

    /// The catalogue of the desktop app, from MetaCubeX/meta-rules-dat.
    static let catalog: [RuleSet] = {
        let base = "https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/meta/geo/"
        func site(_ id: String, _ name: String, _ file: String, _ target: String = "") -> RuleSet { RuleSet(id: id, name: name, url: base + "geosite/\(file).mrs", target: target) }
        return [
            RuleSet(id: "private", name: L("私有網絡"), behavior: .classical, format: "yaml", payload: """
            DOMAIN,localhost
            DOMAIN-SUFFIX,local
            DOMAIN-SUFFIX,localhost
            DOMAIN-SUFFIX,lan
            IP-CIDR,127.0.0.0/8,no-resolve
            IP-CIDR,10.0.0.0/8,no-resolve
            IP-CIDR,172.16.0.0/12,no-resolve
            IP-CIDR,192.168.0.0/16,no-resolve
            IP-CIDR,169.254.0.0/16,no-resolve
            IP-CIDR6,::1/128,no-resolve
            IP-CIDR6,fc00::/7,no-resolve
            IP-CIDR6,fe80::/10,no-resolve
            """),
            site("cn-domain", L("中國大陸網站"), "cn", "DIRECT"),
            RuleSet(id: "cn-ip", name: L("中國大陸 IP"), behavior: .ipcidr, url: base + "geoip/cn.mrs"),
            site("openai", "OpenAI", "openai"), site("anthropic", "Anthropic", "anthropic"), site("github", "GitHub", "github"),
            site("google", "Google", "google"), site("telegram", "Telegram", "telegram"), site("netflix", "Netflix", "netflix"),
            site("ads", L("廣告"), "category-ads-all", "REJECT"),
        ]
    }()
}

struct Fetched: Decodable, Sendable { var status: Int; var ms: Int; var body: String }

/// What the extension does by itself while the app is closed.
struct Automation: Codable, Equatable, Sendable {
    struct Failover: Codable, Equatable, Sendable {
        var on = false
        /// Empty follows the group that the last rule uses.
        var group = ""
        var threshold = 2
        var cooldown = 300
        var interval = 60
    }
    struct Scene: Codable, Equatable, Identifiable, Sendable {
        enum Network: String, Codable, CaseIterable, Sendable { case wifi, cellular }
        var network: Network
        var mode = ""
        var group = ""
        var node = ""
        var id: Network { network }
        var isEmpty: Bool { mode.isEmpty && (group.isEmpty || node.isEmpty) }
    }
    var failover = Failover()
    var scenes: [Scene] = []
}

struct AutomationStatus: Decodable, Equatable, Sendable {
    struct Event: Decodable, Equatable, Identifiable, Sendable {
        var id: String
        var time: Int
        var group: String
        var previous: String
        var selected: String
        var failures: Int
        var reverted: Bool
    }
    var events: [Event]
    var failures: Int
    var network: String
    var sceneProblem: String
}

struct TailscaleStatus: Decodable, Equatable, Sendable {
    struct Device: Decodable, Equatable, Sendable { var name: String; var ips: [String]; var online: Bool; var exit: Bool }
    var state: String
    var login: String
    var ips: [String]
    var devices: [Device]
}

struct CaptureOptions: Codable, Equatable, Sendable {
    /// Every HTTPS connection except `hosts`; otherwise only `hosts`.
    var all = false
    var hosts: [String] = []
    var blockQUIC = true
}

struct CaptureStatus: Decodable, Equatable, Sendable {
    var running: Bool
    var all: Bool?
    var hosts: [String]?
    var blockQUIC: Bool?
    var api: String?
    var token: String?
    var certificate: String?
}
