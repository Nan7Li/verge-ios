import Foundation

/// Where the core inside the VPN extension listens: this phone's loopback only.
struct Server: Codable, Equatable, Sendable {
    var port: Int
    var secret: String
    var host = "127.0.0.1"

    var url: URL? { URL(string: "http://\(host):\(port)") }

    /// Other apps can reach the loopback too, so the port is random and every request needs the secret.
    static func random() -> Server {
        Server(port: .random(in: 20_000...59_999), secret: (0..<4).map { _ in String(UInt64.random(in: .min ... .max), radix: 36) }.joined())
    }
}

/// What the user set in the app. It wins over what a subscription says.
struct CoreSettings: Codable, Equatable, Sendable {
    static let lanPort = 7890
    var mode = RunMode.rule
    /// Nil follows the subscription.
    var ipv6: Bool?
    var allowLan = false

    /// For the engine's `keep`. A port of zero stays closed; apps on the phone use the tunnel, not a port.
    var keep: String {
        var value: [String: Any] = ["mode": mode.rawValue, "allow-lan": allowLan, "bind-address": "*", "mixed-port": allowLan ? Self.lanPort : 0]
        for key in ["port", "socks-port", "redir-port", "tproxy-port"] { value[key] = 0 }
        if let ipv6 { value["ipv6"] = ipv6 }
        return String(decoding: try! JSONSerialization.data(withJSONObject: value), as: UTF8.self)
    }

    mutating func apply(_ change: ConfigChange) {
        switch change {
        case .mode(let mode): self.mode = mode
        case .allowLan(let on): allowLan = on
        case .ipv6(let on): ipv6 = on
        }
    }
}
