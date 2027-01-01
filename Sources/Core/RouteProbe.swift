import Foundation

/// Finds the rule a domain or IP would match, from the rule list alone.
struct RouteProbe: Equatable {
    var index: Int?
    var rule: Rule?
    /// Rule sets, GEOIP and others that only the core can check and that come before the match.
    var unknown: [Rule]

    init(rules: [Rule], target text: String) {
        let target = Self.host(text)
        let address = Self.address(target)
        unknown = []
        for (index, rule) in rules.enumerated() where rule.extra?.disabled != true {
            let payload = rule.payload.lowercased()
            let matched: Bool
            switch rule.type {
            case "Domain": matched = address == nil && target == payload
            case "DomainSuffix":
                let suffix = payload.trimmingCharacters(in: CharacterSet(charactersIn: "."))
                matched = address == nil && !suffix.isEmpty && (target == suffix || target.hasSuffix("." + suffix))
            case "DomainKeyword": matched = address == nil && !payload.isEmpty && target.contains(payload)
            case "IPCIDR":
                // A domain may resolve into this range, which the list cannot tell.
                guard let address else { unknown.append(rule); continue }
                matched = Self.contains(payload, address)
            case "Match": matched = true
            default: unknown.append(rule); continue
            }
            if matched { (self.index, self.rule) = (index, rule); return }
        }
    }

    static func host(_ text: String) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.contains("://") { return (URL(string: text)?.host() ?? text).trimmingCharacters(in: CharacterSet(charactersIn: "[].")) }
        if address(text) != nil { return text }
        return String(text.prefix { $0 != "/" && $0 != ":" }).trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }
    static func address(_ text: String) -> [UInt8]? {
        var four = in_addr(), six = in6_addr()
        if inet_pton(AF_INET, text, &four) == 1 { return withUnsafeBytes(of: &four) { Array($0) } }
        if inet_pton(AF_INET6, text, &six) == 1 { return withUnsafeBytes(of: &six) { Array($0) } }
        return nil
    }
    static func contains(_ range: String, _ ip: [UInt8]) -> Bool {
        let parts = range.split(separator: "/")
        guard let first = parts.first, let base = address(String(first)), base.count == ip.count else { return false }
        let bits = parts.count > 1 ? Int(parts[1]) ?? -1 : base.count * 8
        guard (0...base.count * 8).contains(bits) else { return false }
        return zip(base, ip).enumerated().allSatisfy { index, pair in
            let mask = UInt8(truncatingIfNeeded: 0xff00 >> min(8, max(0, bits - index * 8)))
            return pair.0 & mask == pair.1 & mask
        }
    }
}

/// A rule that sends one site to a chosen exit, placed before all others.
struct PinnedRoute: Equatable {
    enum Kind: String, CaseIterable { case domain = "DOMAIN", suffix = "DOMAIN-SUFFIX", address = "IP-CIDR" }
    var kind: Kind
    var value: String
    var target: String

    init(_ connection: Connection) {
        target = connection.route.first ?? "DIRECT"
        if let bytes = RouteProbe.address(connection.host) {
            kind = .address; value = connection.host + (bytes.count == 4 ? "/32" : "/128")
        } else { kind = .domain; value = connection.host }
    }
    /// Nil while the value cannot be used.
    var rule: String? {
        let value = value.trimmingCharacters(in: .whitespaces).lowercased()
        guard !value.isEmpty, !target.isEmpty, !target.contains(","), !value.contains(where: { $0 == "," || $0.isWhitespace }) else { return nil }
        guard kind == .address else { return RouteProbe.address(value) == nil && !value.contains("/") ? "\(kind.rawValue),\(value),\(target)" : nil }
        let parts = value.split(separator: "/")
        guard parts.count == 2, let bytes = RouteProbe.address(String(parts[0])), let bits = Int(parts[1]), (0...bytes.count * 8).contains(bits) else { return nil }
        return "\(bytes.count == 4 ? "IP-CIDR" : "IP-CIDR6"),\(value),\(target),no-resolve"
    }
}
