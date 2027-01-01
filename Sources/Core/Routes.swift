import Foundation

/// What of the phone's traffic goes into the VPN. The app writes it into the VPN entry and the extension reads it at the start.
struct Routes: Codable, Equatable, Sendable {
    struct Range: Equatable, Sendable {
        var address: String, prefix: Int
        var isV6: Bool { address.contains(":") }
        var mask: String { let bits = prefix == 0 ? 0 : UInt32.max << (32 - prefix); return [24, 16, 8, 0].map { String(bits >> $0 & 255) }.joined(separator: ".") }

        /// "10.0.0.0/8", or an address alone.
        init?(_ text: String) {
            let parts = text.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard let first = parts.first, parts.count <= 2 else { return nil }
            var room = in6_addr()
            let most = inet_pton(AF_INET6, first, &room) == 1 ? 128 : inet_pton(AF_INET, first, &room) == 1 ? 32 : 0
            guard most > 0 else { return nil }
            guard let length = parts.count == 2 ? Int(parts[1]) : most, (0...most).contains(length) else { return nil }
            (address, prefix) = (first, length)
        }
    }
    /// Also what the system sends around a VPN by itself.
    var system = false
    /// Two halves in place of a default route.
    var split = false
    var hideIcon = false
    var bypass: [String] = []
}
