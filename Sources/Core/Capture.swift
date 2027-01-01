import Foundation

/// One request that the capture saw.
struct Flow: Decodable, Equatable, Identifiable, Sendable {
    struct Hit: Decodable, Equatable, Sendable { var group: String; var action: String }
    var id: Int
    var method: String
    var scheme: String
    var host: String
    var path: String
    var status: Int
    var `protocol`: String
    var contentType: String
    var reqSize: Int
    var resSize: Int
    var duration: Int
    var isWebSocket: Bool
    var isSSE: Bool
    var hits: [Hit]?
    var created: String

    enum CodingKeys: String, CodingKey {
        case id, method, scheme, host, path, status, `protocol`
        case contentType = "content_type", reqSize = "req_size", resSize = "res_size", duration = "duration_ms"
        case isWebSocket = "is_websocket", isSSE = "is_sse", hits = "matched_rules", created = "created_at"
    }
    var url: String { "\(scheme)://\(host)\(path)" }
}

struct FlowDetail: Decodable, Sendable {
    struct Event: Decodable, Sendable { var event: String; var data: String }
    var requestHeaders: [String: [String]]?
    var responseHeaders: [String: [String]]?
    var error: String?
    var events: [Event]?
    enum CodingKeys: String, CodingKey { case error; case requestHeaders = "request_headers", responseHeaders = "response_headers", events = "sse_events" }
}

struct BodyPage: Decodable, Sendable {
    var data: String
    var encoding: String
    var more: Bool
    var truncated: Bool
    enum CodingKeys: String, CodingKey { case data, encoding, truncated; case more = "has_more" }
}

struct Frame: Decodable, Identifiable, Sendable {
    var seq: Int
    var direction: String
    var opcode: String
    var size: Int
    var preview: String
    var id: Int { seq }
    enum CodingKeys: String, CodingKey { case seq, direction, opcode, size; case preview = "payload_preview" }
}

/// Changes requests and answers on the way, in the format of Whistle.
struct CaptureRules: Codable, Equatable, Sendable {
    struct Group: Codable, Equatable, Identifiable, Sendable { var id = UUID().uuidString.lowercased(); var name: String; var enabled = true; var source = "" }
    struct Breakpoint: Codable, Equatable, Identifiable, Sendable { var id = UUID().uuidString.lowercased(); var pattern = ""; var stage = "response"; var enabled = true }
    var groups: [Group] = []
    var values: [String: String] = [:]
    var breakpoints: [Breakpoint] = []
}

/// A request to send, or what to change in one that waits at a breakpoint.
struct Draft: Codable, Equatable, Sendable {
    var method: String?
    var url: String?
    var headers: [String: [String]]?
    var body: String?
    var status: Int?
}

struct Pending: Decodable, Identifiable, Sendable {
    var id: String
    var stage: String
    var method: String?
    var url: String?
    var headers: [String: [String]]?
    var body: String?
    var status: Int?
    var bodyEditable: Bool
    enum CodingKeys: String, CodingKey { case id, stage, method, url, headers, body, status; case bodyEditable = "body_editable" }
}

/// The capture engine's own interface on this phone's loopback.
struct CaptureClient: Sendable {
    let api: String
    let token: String
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration)
    }()

    private func send(_ path: String, _ method: String = "GET", _ body: Data? = nil, timeout: TimeInterval = 15) async throws -> Data {
        guard let url = URL(string: "http://\(api)/api/\(path)") else { throw ControllerError.badAddress }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = timeout
        request.setValue(token, forHTTPHeaderField: "X-Tap-Token")
        if method != "GET" { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await Self.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw ControllerError.refused(status, String(decoding: data.prefix(300), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return data
    }

    func flows(before: Int? = nil) async throws -> [Flow] {
        struct Reply: Decodable { var flows: [Flow]? }
        return try JSONDecoder().decode(Reply.self, from: try await send("flows?limit=250" + (before.map { "&cursor=\($0)" } ?? ""))).flows ?? []
    }
    func detail(_ id: Int) async throws -> FlowDetail { try JSONDecoder().decode(FlowDetail.self, from: try await send("flows/\(id)")) }
    func body(_ id: Int, _ side: String) async throws -> BodyPage { try JSONDecoder().decode(BodyPage.self, from: try await send("flows/\(id)/body?side=\(side)&decode=true")) }
    func frames(_ id: Int) async throws -> [Frame] {
        struct Reply: Decodable { var frames: [Frame]? }
        return try JSONDecoder().decode(Reply.self, from: try await send("flows/\(id)/ws-frames")).frames ?? []
    }
    func curl(_ id: Int) async throws -> String { String(decoding: try await send("flows/\(id)/curl"), as: UTF8.self) }
    func clear() async throws { _ = try await send("flows/clear", "POST", Data("{}".utf8)) }
    func rules() async throws -> CaptureRules { try JSONDecoder().decode(CaptureRules.self, from: try await send("rules")) }
    func set(_ rules: CaptureRules) async throws { _ = try await send("rules", "PUT", JSONEncoder().encode(rules)) }
    func pending() async throws -> [Pending] { try JSONDecoder().decode([Pending]?.self, from: try await send("breakpoints/pending")) ?? [] }
    func resume(_ id: String, with draft: Draft) async throws { _ = try await send("breakpoints/pending/\(id)/resume", "POST", JSONEncoder().encode(draft)) }
    func abort(_ id: String) async throws { _ = try await send("breakpoints/pending/\(id)/abort", "POST", Data("{}".utf8)) }
    /// Returns when the answer is there.
    func send(_ draft: Draft) async throws -> Int {
        struct Reply: Decodable { var flow_id: Int }
        return try JSONDecoder().decode(Reply.self, from: try await send("compose", "POST", JSONEncoder().encode(draft), timeout: 60)).flow_id
    }
}
