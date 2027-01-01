import Foundation
import Network

/// Lets the app talk to the core over this phone's loopback: one message per line, the secret first.
/// An App Group would be the usual way, but the signing tools of most users cannot provide one.
final class Gate: @unchecked Sendable {
    /// Answers the methods that begin with `verge.`.
    typealias Own = @Sendable (_ method: String, _ params: [String: Any]) async throws -> Any
    private static let limit = 32 << 20
    static let certificatePath = "/Verge.cer"
    /// Safari gets it without the secret: it is public, the key never leaves the core.
    var certificate: Data? { get { queue.sync { file } } set { queue.sync { file = newValue } } }
    private var file: Data?
    private let listener: NWListener
    private let queue = DispatchQueue(label: "verge.gate")
    private let secret: String
    private let own: Own
    private var guests: [ObjectIdentifier: Guest] = [:]

    init(port: Int, secret: String, own: @escaping Own) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .init(rawValue: UInt16(port))!)
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters)
        self.secret = secret
        self.own = own
    }

    /// Returns when the port is open.
    func open() async throws {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self, guests.count < 16 else { return connection.cancel() }
            let guest = Guest(connection, self)
            guests[ObjectIdentifier(guest)] = guest
            guest.start()
        }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            var waiting: CheckedContinuation<Void, Error>? = done
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: waiting?.resume(); waiting = nil
                case .failed(let error), .waiting(let error): waiting?.resume(throwing: error); waiting = nil
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func close() { queue.async { self.listener.cancel(); self.guests.values.forEach { $0.end() } } }

    /// Everything here runs on the gate's queue.
    private final class Guest: @unchecked Sendable {
        private let connection: NWConnection
        private unowned let gate: Gate
        private var buffer = Data()
        private var session: CoreSession?
        private var answered = false

        init(_ connection: NWConnection, _ gate: Gate) { self.connection = connection; self.gate = gate }

        func start() {
            connection.stateUpdateHandler = { [weak self] state in
                switch state { case .failed, .cancelled: self?.end(); default: break }
            }
            connection.start(queue: gate.queue)
            gate.queue.asyncAfter(deadline: .now() + 5) { [weak self] in if let self, session == nil { end() } }
            read()
        }

        func end() {
            session?.close(); session = nil
            connection.cancel()
            gate.guests[ObjectIdentifier(self)] = nil
        }

        private func read() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 << 10) { [weak self] data, _, finished, error in
                guard let self else { return }
                if let data {
                    var searched = buffer.count
                    buffer.append(data)
                    while let end = buffer[(buffer.startIndex + searched)...].firstIndex(of: 10) {
                        let line = Data(buffer[buffer.startIndex..<end])
                        buffer = Data(buffer[(end + 1)...])
                        searched = 0
                        guard take(line) else { return self.end() }
                    }
                }
                // Before the secret only a short line is taken.
                if finished || error != nil || buffer.count > (session == nil ? 256 : Gate.limit) { return end() }
                read()
            }
        }

        private func take(_ line: Data) -> Bool {
            guard let session else {
                if let file = gate.file, line.starts(with: Data("GET \(Gate.certificatePath) ".utf8)) {
                    let head = "HTTP/1.1 200 OK\r\nContent-Type: application/x-x509-ca-cert\r\nContent-Length: \(file.count)\r\nConnection: close\r\n\r\n"
                    answered = true
                    connection.send(content: Data(head.utf8) + file, contentContext: .finalMessage, completion: .contentProcessed { [weak self] _ in self?.end() })
                    return true
                }
                if answered { return true } // the rest of Safari's request
                let right = Data(gate.secret.utf8)
                guard line.count == right.count, zip(line, right).reduce(0, { $0 | ($1.0 ^ $1.1) }) == 0 else { return false }
                session = CoreSession { [weak self] message in self?.reply(message) }
                return true
            }
            if let call = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let method = call["method"] as? String, method.hasPrefix("verge.") {
                let id = call["id"] ?? NSNull(), params = call["params"] as? [String: Any] ?? [:], own = gate.own
                Task { [weak self] in
                    var answer: [String: Any] = ["jsonrpc": "2.0", "id": id]
                    do { answer["result"] = try await own(method, params) } catch { answer["error"] = ["code": 1, "message": error.localizedDescription] }
                    if let data = try? JSONSerialization.data(withJSONObject: answer) { self?.reply(data) }
                }
            } else { session.send(line) }
            return true
        }

        /// JSON has no raw line breaks, so a line is a message.
        private func reply(_ message: Data) { connection.send(content: message + [10], completion: .idempotent) }
    }
}
