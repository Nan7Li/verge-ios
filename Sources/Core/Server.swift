import Foundation

/// A Mihomo controller, such as Verge on a computer or the core on a router.
struct Server: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name = ""
    var address = ""
    /// Saved in the keychain, never in the list.
    var secret = ""

    enum CodingKeys: String, CodingKey { case id, name, address }
    init(name: String = "", address: String = "", secret: String = "") {
        self.name = name; self.address = address; self.secret = secret
    }

    var title: String { name.isEmpty ? (url?.host() ?? address) : name }

    /// Accepts "192.168.1.2", "host:9097", "http://…" and the address of a web panel on the controller.
    var url: URL? {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let typedScheme = text.contains("://")
        if !typedScheme { text = "http://" + text }
        guard var parts = URLComponents(string: text), let host = parts.host, !host.isEmpty,
              parts.scheme == "http" || parts.scheme == "https", parts.user == nil else { return nil }
        if parts.port == nil, !typedScheme { parts.port = 9090 }
        parts.query = nil
        parts.fragment = nil
        if let panel = parts.path.range(of: "/ui", options: .anchored),
           parts.path.endIndex == panel.upperBound || parts.path[panel.upperBound] == "/" { parts.path = "" }
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        return parts.url
    }

    /// Plain HTTP to a public address shows the secret to everyone on the way.
    var isExposed: Bool {
        guard let url, url.scheme == "http", let host = url.host() else { return false }
        return !Self.isPrivate(host)
    }

    static func isPrivate(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".lan") || host.hasSuffix(".ts.net") { return true }
        if host.contains(":") { return host == "::1" || host.hasPrefix("fe80:") || host.hasPrefix("fc") || host.hasPrefix("fd") }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        guard parts.count == 4, let a = parts[0], let b = parts[1], parts[2] != nil, parts[3] != nil else {
            return !host.contains(".") // a bare name can only be on the local network
        }
        return a == 10 || a == 127 || (a == 192 && b == 168) || (a == 172 && (16...31).contains(b))
            || (a == 169 && b == 254) || (a == 100 && (64...127).contains(b))
    }
}
