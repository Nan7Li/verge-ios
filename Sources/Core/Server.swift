import Foundation

/// Where the core inside the VPN extension listens: this phone's loopback only.
struct Server: Codable, Equatable, Sendable {
    var port: Int
    var secret: String
    var host = "127.0.0.1"

    var url: URL? { URL(string: "http://\(host):\(port)") }

    /// The port after this one belongs to the core's own sessions. Other apps can reach the loopback too, so the port is random and every request needs the secret.
    static func random() -> Server {
        Server(port: .random(in: 20_000...59_999), secret: (0..<4).map { _ in String(UInt64.random(in: .min ... .max), radix: 36) }.joined())
    }
}

/// What the user set in the app. It wins over what a subscription says.
struct CoreSettings: Codable, Equatable, Sendable {
    static let lanPort = 7890
    struct DNS: Codable, Equatable, Sendable { var servers: [String]; var realIP = false }
    struct Tailscale: Codable, Equatable, Sendable {
        var hostname = "verge-iphone"
        var exitNode = ""
        var subnets: [String] = []
    }
    /// Single switches that the engine adds to the configuration.
    struct Extra: Codable, Equatable, Sendable {
        var closeOnSwitch = false
        /// Reads the host name from connections that only have an address.
        var sniff = false
        var blockQUIC = false
        /// These get their real addresses in fake-IP mode.
        var realIP: [String] = []
        /// "name address" or "name other-name".
        var hosts: [String] = []
    }
    var mode = RunMode.rule
    /// Nil follows the subscription.
    var ipv6: Bool?
    var allowLan = false
    // All of these are optional, because older settings do not have them.
    var port: Int?
    var logLevel: String?
    var unifiedDelay: Bool?
    var dns: DNS?
    var dnsOn: Bool?
    var tailscale: Tailscale?
    var tailscaleOn: Bool?
    var mitm: Mitm?
    var routes: Routes?
    var extra: Extra?

    var usedDNS: DNS? { dnsOn == true ? dns.flatMap { $0.servers.isEmpty ? nil : $0 } : nil }
    var usedTailscale: Tailscale? { tailscaleOn == true ? tailscale ?? .init() : nil }

    /// For the engine's `keep`. A port of zero stays closed; apps on the phone use the tunnel, not a port.
    var keep: String {
        var value: [String: Any] = ["mode": mode.rawValue, "allow-lan": allowLan, "bind-address": "*", "mixed-port": allowLan ? port ?? Self.lanPort : 0]
        for key in ["port", "socks-port", "redir-port", "tproxy-port"] { value[key] = 0 }
        if let ipv6 { value["ipv6"] = ipv6 }
        if let logLevel { value["log-level"] = logLevel }
        if let unifiedDelay { value["unified-delay"] = unifiedDelay }
        return String(decoding: try! JSONSerialization.data(withJSONObject: value), as: UTF8.self)
    }

    mutating func apply(_ change: ConfigChange) {
        switch change {
        case .mode(let mode): self.mode = mode
        case .allowLan(let on, _): allowLan = on
        case .ipv6(let on): ipv6 = on
        }
    }
}
