import Foundation

/// One conversation with the core, in JSON-RPC.
final class CoreSession: @unchecked Sendable {
    struct Failure: LocalizedError { var message: String; var errorDescription: String? { message } }
    private final class Receiver {
        let take: @Sendable (Data) -> Void
        init(_ take: @escaping @Sendable (Data) -> Void) { self.take = take }
    }

    private let id: UInt64

    /// `take` runs on the core's threads.
    init(_ take: @escaping @Sendable (Data) -> Void) {
        id = concord_open_callback({ context, bytes, length in
            guard let context, let bytes else { return false }
            Unmanaged<Receiver>.fromOpaque(context).takeUnretainedValue().take(Data(bytes: bytes, count: length))
            return true
        }, Unmanaged.passRetained(Receiver(take)).toOpaque()) { context in
            if let context { Unmanaged<Receiver>.fromOpaque(context).release() }
        }
    }

    /// False when the session is not open.
    @discardableResult
    func send(_ message: Data) -> Bool { id != 0 && message.withUnsafeBytes { concord_send(id, $0.bindMemory(to: UInt8.self).baseAddress, message.count) } != 0 }
    func close() { concord_close(id) }
}

/// The extension's own calls to the core.
final class CoreClient: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [Int: CheckedContinuation<Any, Error>] = [:]
    private var next = 0
    /// Opens with the first call, because the core has to be started before.
    private lazy var session = CoreSession { [weak self] in self?.take($0) }
    /// Gets the data of every subscription.
    var event: @Sendable (Any) -> Void = { _ in }

    private func take(_ data: Data) {
        guard let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if message["method"] as? String == "$/event" {
            if let data = (message["params"] as? [String: Any])?["data"] { event(data) }
        } else if let id = message["id"] as? Int, let done = lock.withLock({ self.waiting.removeValue(forKey: id) }) {
            if let error = message["error"] as? [String: Any] { done.resume(throwing: CoreSession.Failure(message: error["message"] as? String ?? "\(error)")) }
            else { done.resume(returning: message["result"] ?? [:]) }
        }
    }

    @discardableResult
    func call(_ method: String, _ params: [String: Any] = [:]) async throws -> Any {
        let id = lock.withLock { next += 1; return next }
        let message = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        return try await withCheckedThrowingContinuation { done in
            lock.withLock { waiting[id] = done }
            if !lock.withLock({ session }).send(message), let done = lock.withLock({ waiting.removeValue(forKey: id) }) { done.resume(throwing: CoreSession.Failure(message: "the core does not listen")) }
        }
    }

    static let hello: [String: Any] = ["protocol": ["min": 1, "max": 1], "client": ["name": "Verge", "version": "1"]]
}
