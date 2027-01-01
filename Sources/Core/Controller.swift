import Foundation

enum ControllerError: LocalizedError, Equatable {
    case badAddress, unauthorized, unreachable(String), refused(Int, String), notMihomo

    var errorDescription: String? {
        switch self {
        case .badAddress: L("內核地址不對")
        case .unauthorized: L("內核拒絕了這個 App，請斷開後重新連接")
        case .unreachable(let reason): L("連不到內核：\(reason)")
        case .refused(let status, let message): L("內核拒絕了這個操作（\(status)）\(message)")
        case .notMihomo: L("內核的回應看不懂")
        }
    }
}

/// What the app needs from a core. The demo is the other implementation.
protocol Controlling: Sendable {
    func version() async throws -> String
    func config() async throws -> CoreConfig
    func patch(_ change: ConfigChange) async throws
    func proxies() async throws -> ProxySnapshot
    func select(_ node: String, in group: String) async throws
    /// Returns `.failed` when the node did not answer; throws only when the controller itself did not.
    func delay(of node: String, provider: String?, url: String, timeout: Int) async throws -> Delay
    func rules() async throws -> [Rule]
    func ruleProviders() async throws -> [RuleProvider]
    func updateRuleProvider(_ name: String) async throws
    func close(connection id: String?) async throws
    /// False while the tunnel waits for its first configuration and lets nothing through.
    func isLoaded() async throws -> Bool
    /// Replaces the running configuration. The core checks it first and keeps the old one when it is wrong.
    func load(_ payload: String) async throws
    /// Only keeps it for starts without the app.
    func save(_ payload: String) async throws
    func resolve(_ name: String) async throws -> [String]
    /// Reads a small page through one node, whatever the rules say.
    func fetch(_ url: String, via node: String) async throws -> Fetched
    func automation() async throws -> AutomationStatus
    func setAutomation(_ automation: Automation) async throws
    func revert(_ event: String) async throws
    func tailscale() async throws -> TailscaleStatus
    /// Makes the core download the country, network and site lists again.
    func updateLists() async throws
    /// Whether requests are kept for looking at. Reading them needs `Mitm.on`.
    func isCapturing() async throws -> Bool
    func setCapturing(_ on: Bool) async throws
    func flows() async throws -> [Flow]
    func detail(_ id: Int) async throws -> FlowDetail?
    func body(_ id: Int, response: Bool) async throws -> FlowBody?
    /// Where Safari finds the certificate; it is made the first time.
    func certificate() async throws -> URL
    func read(module: Mitm.Module) async throws -> ModuleInfo
    func moduleStates() async throws -> [ModuleState]
    func queries() -> AsyncThrowingStream<DNSEntry, Error>
    func traffic() -> AsyncThrowingStream<Traffic, Error>
    func memory() -> AsyncThrowingStream<Memory, Error>
    func connections(every seconds: Int) -> AsyncThrowingStream<ConnectionSnapshot, Error>
    func logs(level: String) -> AsyncThrowingStream<RawLog, Error>
}

enum ConfigChange: Equatable, Sendable {
    case mode(RunMode), allowLan(Bool, port: Int = CoreSettings.lanPort), ipv6(Bool)
    var body: Data {
        let value: [String: Any] = switch self {
        case .mode(let mode): ["mode": mode.rawValue]
        case .allowLan(let on, let port): ["allow-lan": on, "mixed-port": on ? port : 0]
        case .ipv6(let on): ["ipv6": on]
        }
        return try! JSONSerialization.data(withJSONObject: value)
    }
}

struct Controller: Controlling {
    let base: URL
    let secret: String
    private let server: Server
    private let link: CoreLink
    private var port: Int { server.port }
    private let session: URLSession

    init(_ server: Server) throws {
        guard let url = server.url else { throw ControllerError.badAddress }
        base = url
        secret = server.secret
        self.server = server
        link = CoreLink(port: server.port + 1, secret: server.secret)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.waitsForConnectivity = false
        configuration.httpMaximumConnectionsPerHost = 16
        // The phone may itself use a proxy; the controller must be reached directly.
        configuration.connectionProxyDictionary = [:]
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    private static let segment = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    private static func encode(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: segment) ?? text }

    private func request(_ path: String, method: String = "GET", body: Data? = nil) throws -> URLRequest {
        guard let url = URL(string: base.absoluteString + path) else { throw ControllerError.badAddress }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if !secret.isEmpty { request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization") }
        return request
    }

    private func send(_ request: URLRequest) async throws -> (Int, Data) {
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401 { throw ControllerError.unauthorized }
            return (status, data)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            throw ControllerError.unreachable(error.localizedDescription)
        }
    }

    private func message(_ data: Data) -> String {
        struct Failure: Decodable { var message: String }
        return (try? JSONDecoder().decode(Failure.self, from: data))?.message ?? ""
    }

    private func get<T: Decodable>(_ path: String, as type: T.Type = T.self) async throws -> T {
        let (status, data) = try await send(request(path))
        guard (200..<300).contains(status) else { throw ControllerError.refused(status, message(data)) }
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw ControllerError.notMihomo }
    }

    private func run(_ path: String, method: String, body: Data? = nil, timeout: TimeInterval = 8) async throws {
        var request = try request(path, method: method, body: body)
        request.timeoutInterval = timeout
        let (status, data) = try await send(request)
        guard (200..<300).contains(status) else { throw ControllerError.refused(status, message(data)) }
    }

    func version() async throws -> String { try await get("/version", as: CoreVersion.self).version }
    func config() async throws -> CoreConfig { try await get("/configs") }
    func patch(_ change: ConfigChange) async throws { try await run("/configs", method: "PATCH", body: change.body) }

    func proxies() async throws -> ProxySnapshot {
        struct Reply: Decodable { var proxies: [String: Proxy] }
        struct Providers: Decodable { var providers: [String: ProxyProvider] }
        let proxies = try await get("/proxies", as: Reply.self).proxies
        let missing = proxies.values.contains { $0.all?.contains { proxies[$0] == nil } ?? false }
        let providers = missing ? (try? await get("/providers/proxies", as: Providers.self).providers.values).map(Array.init) ?? [] : []
        return ProxySnapshot(proxies: proxies, providers: providers)
    }

    func select(_ node: String, in group: String) async throws {
        try await run("/proxies/\(Self.encode(group))", method: "PUT", body: JSONEncoder().encode(["name": node]))
    }

    func delay(of node: String, provider: String?, url: String, timeout: Int) async throws -> Delay {
        struct Reply: Decodable { var delay: Int }
        let name = Self.encode(node)
        let path = provider.map { "/providers/proxies/\(Self.encode($0))/\(name)/healthcheck" } ?? "/proxies/\(name)/delay"
        var request = try request("\(path)?timeout=\(timeout)&url=\(Self.encode(url))")
        request.timeoutInterval = Double(timeout) / 1000 + 3
        let (status, data) = try await send(request)
        // 503: the node failed. 504: it took too long. 404: it was removed meanwhile.
        guard status == 200 else { return .failed }
        return Delay(milliseconds: (try? JSONDecoder().decode(Reply.self, from: data))?.delay ?? 0)
    }

    func rules() async throws -> [Rule] {
        struct Reply: Decodable { var rules: [Rule]? }
        return try await get("/rules", as: Reply.self).rules ?? []
    }

    func ruleProviders() async throws -> [RuleProvider] {
        struct Reply: Decodable { var providers: [String: RuleProvider] }
        return try await get("/providers/rules", as: Reply.self).providers.values.sorted { $0.name < $1.name }
    }

    func updateRuleProvider(_ name: String) async throws {
        try await run("/providers/rules/\(Self.encode(name))", method: "PUT", timeout: 60)
    }

    func close(connection id: String?) async throws {
        try await run("/connections" + (id.map { "/" + Self.encode($0) } ?? ""), method: "DELETE")
    }

    func isLoaded() async throws -> Bool {
        struct Reply: Decodable { var loaded: Bool }
        return try await link.call("verge.state", timeout: 5, as: Reply.self).loaded
    }
    func save(_ payload: String) async throws { try await link.call("verge.save", ["config": payload]) as Data }
    /// Loading can download node lists and rule sets first.
    func load(_ payload: String) async throws { try await link.call("verge.load", ["config": payload], timeout: 120) as Data }

    func resolve(_ name: String) async throws -> [String] {
        struct Reply: Decodable { struct Answer: Decodable { var data: String }; var Answer: [Answer]? }
        return try await get("/dns/query?name=\(Self.encode(name))&type=A", as: Reply.self).Answer?.map(\.data) ?? []
    }

    func fetch(_ url: String, via node: String) async throws -> Fetched {
        struct Reply: Decodable { var body: String; var delay: Int; var error: String? }
        let reply = try await link.call("probe.outboundIp", ["proxy": node, "urls": [url], "timeout": 10_000], as: Reply.self)
        if let error = reply.error { throw ControllerError.refused(400, error) }
        return Fetched(status: 200, ms: reply.delay, body: reply.body)
    }
    private static func object<T: Encodable>(_ value: T) throws -> [String: Any] { try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any] ?? [:] }
    func automation() async throws -> AutomationStatus { try await link.call("verge.automation") }
    func setAutomation(_ automation: Automation) async throws { try await link.call("verge.setAutomation", Self.object(automation)) as Data }
    func revert(_ event: String) async throws { try await link.call("verge.revert", ["id": event]) as Data }
    func tailscale() async throws -> TailscaleStatus { try await link.call("mesh.status", ["network": "tailscale"]) }
    func updateLists() async throws { try await run("/configs/geo", method: "POST", timeout: 180) }
    func isCapturing() async throws -> Bool {
        struct Reply: Decodable { var capturing: Bool }
        return try await link.call("verge.state", timeout: 5, as: Reply.self).capturing
    }
    func setCapturing(_ on: Bool) async throws { try await link.call("verge.capture", ["on": on]) as Data }
    func flows() async throws -> [Flow] {
        struct Reply: Decodable { var exchanges: [Flow] }
        return try await link.call("mitm.query", ["limit": 250], as: Reply.self).exchanges
    }
    func detail(_ id: Int) async throws -> FlowDetail? {
        struct Reply: Decodable { var result: FlowDetail? }
        return try await link.call("mitm.exchange", ["id": id], as: Reply.self).result
    }
    func body(_ id: Int, response: Bool) async throws -> FlowBody? {
        struct Reply: Decodable { var result: FlowBody? }
        return try await link.call("mitm.body", ["id": id, "response": response, "length": 256 << 10], as: Reply.self).result
    }
    func certificate() async throws -> URL {
        struct Reply: Decodable { var path: String }
        let path = try await link.call("verge.certificate", as: Reply.self).path
        return URL(string: "http://127.0.0.1:\(port + 1)\(path)")!
    }
    func read(module: Mitm.Module) async throws -> ModuleInfo { try await link.call("mitm.readModule", ["text": module.text, "arguments": module.arguments]) }
    func moduleStates() async throws -> [ModuleState] {
        struct Reply: Decodable { var modules: [ModuleState] }
        return try await link.call("mitm.moduleStatus", as: Reply.self).modules
    }
    func queries() -> AsyncThrowingStream<DNSEntry, Error> { CoreLink.stream(server, "dns.watch") }

    func traffic() -> AsyncThrowingStream<Traffic, Error> { stream("/traffic") }
    func memory() -> AsyncThrowingStream<Memory, Error> { stream("/memory") }
    func connections(every seconds: Int) -> AsyncThrowingStream<ConnectionSnapshot, Error> { stream("/connections?interval=\(seconds * 1000)") }
    func logs(level: String) -> AsyncThrowingStream<RawLog, Error> { stream("/logs?level=\(Self.encode(level))") }

    private func stream<T: Decodable & Sendable>(_ path: String) -> AsyncThrowingStream<T, Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(500)) { continuation in
            guard var request = try? request(path), let url = request.url,
                  var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                return continuation.finish(throwing: ControllerError.badAddress)
            }
            parts.scheme = parts.scheme == "https" ? "wss" : "ws"
            request.url = parts.url
            let socket = session.webSocketTask(with: request)
            socket.maximumMessageSize = 32 << 20 // thousands of connections fit in one message
            let reader = Task {
                do {
                    while !Task.isCancelled {
                        let data: Data = switch try await socket.receive() {
                        case .string(let text): Data(text.utf8)
                        case .data(let data): data
                        @unknown default: Data()
                        }
                        if let value = try? JSONDecoder().decode(T.self, from: data) { continuation.yield(value) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: ControllerError.unreachable(error.localizedDescription))
                }
            }
            continuation.onTermination = { _ in
                reader.cancel()
                socket.cancel(with: .goingAway, reason: nil)
            }
            socket.resume()
        }
    }
}

/// A redirect would carry the secret to another address.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}
