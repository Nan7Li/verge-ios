import Foundation
import Network

/// The app's conversation with the core inside the extension: JSON-RPC, one message per line, the secret first.
final class CoreLink: @unchecked Sendable {
    private let port: Int, secret: String
    private let queue = DispatchQueue(label: "verge.link")
    private var connection: NWConnection?
    private var buffer = Data()
    private var next = 0
    private var waiting: [Int: (Result<Data, Error>) -> Void] = [:]
    private var streams: [Int: (Data) -> Void] = [:]
    private var endings: [Int: () -> Void] = [:]

    init(port: Int, secret: String) { self.port = port; self.secret = secret }
    deinit { connection?.cancel() }

    private static func error(_ text: String) -> Error { ControllerError.unreachable(text) }

    // Everything private below runs on the queue.

    private func open() -> NWConnection {
        if let connection { return connection }
        let new = NWConnection(host: "127.0.0.1", port: .init(rawValue: UInt16(port)) ?? 1, using: .tcp)
        connection = new
        buffer = Data()
        new.stateUpdateHandler = { [weak self, weak new] state in
            guard let self, let new, connection === new else { return }
            switch state {
            case .failed(let error), .waiting(let error): close(error.localizedDescription)
            case .cancelled: close(L("連線中斷"))
            default: break
            }
        }
        new.start(queue: queue)
        new.send(content: Data((secret + "\n").utf8), completion: .idempotent)
        send(new, "core.hello", ["protocol": ["min": 1, "max": 1], "client": ["name": "Verge", "version": "1"]]) { _ in }
        read(new)
        return new
    }

    private func close(_ reason: String) {
        let (calls, ends, old) = (waiting.values, endings.values, connection)
        (waiting, streams, endings, connection) = ([:], [:], [:], nil)
        old?.cancel()
        calls.forEach { $0(.failure(Self.error(reason))) }
        ends.forEach { $0() }
    }

    private func read(_ from: NWConnection) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 256 << 10) { [weak self, weak from] data, _, finished, error in
            guard let self, let from, connection === from else { return }
            if let data {
                var searched = buffer.count
                buffer.append(data)
                while let end = buffer[(buffer.startIndex + searched)...].firstIndex(of: 10) {
                    take(Data(buffer[buffer.startIndex..<end]))
                    buffer = Data(buffer[(end + 1)...])
                    searched = 0
                }
            }
            if finished || error != nil { return close(error?.localizedDescription ?? L("連線中斷")) }
            read(from)
        }
    }

    private func take(_ line: Data) {
        guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
        if message["method"] as? String == "$/event", let params = message["params"] as? [String: Any], let sub = params["sub"] as? Int, let data = params["data"] {
            for item in data as? [Any] ?? [data] { if let item = try? JSONSerialization.data(withJSONObject: item, options: .fragmentsAllowed) { streams[sub]?(item) } }
            // The core stops after a few batches that nobody confirmed.
            if let connection, let more = try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "method": "$/credit", "params": ["sub": sub, "n": 1]]) { connection.send(content: more + [10], completion: .idempotent) }
        } else if let id = message["id"] as? Int, let done = waiting.removeValue(forKey: id) {
            if let error = message["error"] as? [String: Any] { done(.failure(ControllerError.refused(400, error["message"] as? String ?? ""))) }
            else { done(Result { try JSONSerialization.data(withJSONObject: message["result"] ?? [:], options: .fragmentsAllowed) }) }
        }
    }

    @discardableResult
    private func send(_ to: NWConnection, _ method: String, _ params: [String: Any], _ done: @escaping (Result<Data, Error>) -> Void) -> Int {
        next += 1
        let id = next
        guard let data = try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "method": method, "params": params]) else { done(.failure(ControllerError.notMihomo)); return id }
        waiting[id] = done
        to.send(content: data + [10], completion: .idempotent)
        return id
    }

    // MARK: Calls

    @discardableResult
    func call(_ method: String, _ params: [String: Any] = [:], timeout: Double = 15) async throws -> Data {
        nonisolated(unsafe) let params = params
        return try await withCheckedThrowingContinuation { done in
            queue.async {
                let id = self.send(self.open(), method, params) { done.resume(with: $0) }
                self.queue.asyncAfter(deadline: .now() + timeout) { self.waiting.removeValue(forKey: id)?(.failure(Self.error(L("內核沒有回應")))) }
            }
        }
    }

    func call<T: Decodable>(_ method: String, _ params: [String: Any] = [:], timeout: Double = 15, as: T.Type = T.self) async throws -> T {
        let data: Data = try await call(method, params, timeout: timeout)
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw ControllerError.notMihomo }
    }

    /// Ends with an error when the connection does. Each stream has its own connection, which ends with it.
    static func stream<T: Decodable & Sendable>(_ server: Server, _ method: String, as: T.Type = T.self) -> AsyncThrowingStream<T, Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(500)) { continuation in
            let link = CoreLink(port: server.port + 1, secret: server.secret)
            link.queue.async {
                let to = link.open()
                link.endings[0] = { continuation.finish(throwing: error(L("連線中斷"))) }
                link.send(to, method, [:]) { result in
                    switch result {
                    case .failure(let error): continuation.finish(throwing: error)
                    case .success(let data):
                        guard let sub = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["sub"] as? Int else { return continuation.finish(throwing: ControllerError.notMihomo) }
                        link.streams[sub] = { if let value = try? JSONDecoder().decode(T.self, from: $0) { continuation.yield(value) } }
                    }
                }
            }
            continuation.onTermination = { _ in link.queue.async { link.endings = [:]; link.close("") } }
        }
    }
}
