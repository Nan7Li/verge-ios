import Foundation

/// Reading and changing HTTPS. Part of the configuration, so it also works while the app is closed.
struct Mitm: Codable, Equatable, Sendable {
    struct Module: Codable, Equatable, Identifiable, Sendable {
        var id = UUID()
        var name: String
        /// Nil for a module the user wrote or pasted.
        var url: String?
        var text: String
        var on = true
        var arguments: [String: String] = [:]
        var updated = Date.now
    }
    var on = false
    /// Every HTTPS connection except `hosts`; otherwise only `hosts` and what the modules ask for.
    var all = false
    var hosts: [String] = []
    var blockQUIC = true
    var modules: [Module] = []
}

/// One request that the capture saw.
struct Flow: Decodable, Equatable, Identifiable, Sendable {
    var id: Int
    var method: String
    var url: String
    var host: String
    var path: String
    var status: Int
    var pending: Bool?
    var duration: Int
    var reqSize: Int
    var resSize: Int
    var error: String?
    var rewritten: Bool?
    enum CodingKeys: String, CodingKey { case id, method, url, host, path, status, pending, duration, error, rewritten; case reqSize = "request-size", resSize = "response-size" }
}

struct FlowDetail: Decodable, Sendable {
    struct Action: Decodable, Sendable { var kind: String; var phase: String?; var detail: String?; var module: String? }
    struct Route: Decodable, Sendable { var chains: [String]? }
    var proto: String?
    var error: String?
    var reason: String?
    var requestHeaders: [String: [String]]?
    var responseHeaders: [String: [String]]?
    var actions: [Action]?
    var route: Route?
    enum CodingKeys: String, CodingKey { case proto, error, reason, actions, route; case requestHeaders = "request-header", responseHeaders = "response-header" }
}

struct FlowBody: Decodable, Sendable {
    var data: String
    var truncated: Bool?
    var encoding: String?
    /// Nil when it is not text.
    var text: String? { encoding?.isEmpty ?? true ? Data(base64Encoded: data).flatMap { String(data: $0, encoding: .utf8) } : nil }
}

/// A request to send again.
struct Draft: Equatable, Sendable {
    var method: String
    var url: String
    var headers: [String: [String]]?
    var body: String?

    /// The app's own traffic goes through the VPN too, so the answer shows up in the capture when the site is read.
    func send() async throws -> Int {
        guard let url = URL(string: url), ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil else { throw ControllerError.badAddress }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = method
        for (name, values) in headers ?? [:] { for value in values { request.addValue(value, forHTTPHeaderField: name) } }
        request.httpBody = body.map { Data($0.utf8) }
        let (_, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }

    var curl: String {
        func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }
        var parts = ["curl", "-X", method, quote(url)]
        for (name, values) in (headers ?? [:]).sorted(by: { $0.key < $1.key }) { for value in values { parts += ["-H", quote("\(name): \(value)")] } }
        if let body, !body.isEmpty { parts += ["--data-raw", quote(body)] }
        return parts.joined(separator: " ")
    }
}

/// What a module says about itself.
struct ModuleInfo: Decodable, Sendable {
    struct Meta: Decodable, Sendable { var name: String?; var desc: String?; var author: String?; var homepage: String? }
    struct Argument: Decodable, Identifiable, Sendable {
        struct Kind: Decodable, Sendable { var type: String; var options: [String]? }
        var name: String; var kind: Kind; var `default`: String; var label: String?; var desc: String?
        var id: String { name }
    }
    struct Issue: Decodable, Sendable { var message: String }
    struct Ignored: Decodable, Sendable { var line: Int; var text: String; var reason: String }
    struct Rule: Decodable, Sendable { var rule: String }
    var format: String
    var meta: Meta
    var arguments: [Argument]
    var issues: [String: [Issue]]
    var ignored: [Ignored]
    var rules: [Rule]
}

struct ModuleState: Decodable, Sendable {
    struct Resource: Decodable, Sendable { struct Failure: Decodable, Sendable {}; var url: String; var error: Failure? }
    var name: String
    var inForce: Bool
    var resources: [Resource]
}

/// One question to the DNS.
struct DNSEntry: Decodable, Identifiable, Sendable {
    let key = UUID()
    var domain: String
    var type: String
    var upstream: String?
    var cached: Bool?
    var answers: [String]
    var rcode: String?
    var error: String?
    var delay: Int
    var time: Int
    var id: UUID { key }
    enum CodingKeys: String, CodingKey { case domain, type, upstream, cached, answers, rcode, error, delay, time }
}
