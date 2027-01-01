import Foundation
import JavaScriptCore

struct Compiled: Decodable, Sendable {
    var payload: String
    var yaml: String
    var log: [String]
    var warnings: [String]
    var nodes: Int
    var providers: Int
    var groups: Int
    var rules: Int
}

struct Imported: Decodable, Sendable {
    var text: String
    var skipped: Int
    var nodes: Int
    var providers: Int
    var groups: Int
    var rules: Int
}

/// A node the user can compose a profile from. `definition` is its configuration as JSON.
struct PoolNode: Codable, Equatable, Sendable {
    var name: String
    var type: String
    var address: String
    var definition: String
}

/// How a composed profile was made, so it can be changed later.
struct Recipe: Codable, Equatable, Sendable {
    enum Rules: String, Codable, CaseIterable, Sendable { case china, all }
    struct Item: Codable, Equatable, Identifiable, Sendable {
        var id = UUID()
        var node: PoolNode
        var name: String
        /// The item this one connects through.
        var dialer: UUID?
    }
    var items: [Item] = []
    var rules = Rules.china
}

struct EngineError: LocalizedError, Equatable {
    var message: String
    var errorDescription: String? { message == "not-a-configuration" ? L("內容不是 Clash／Mihomo 配置，也不是節點連結") : message }
}

/// Runs engine.js. Every call gets a new context, so a script leaves nothing behind.
struct Engine: Sendable {
    let sources: [String]

    init(directory: URL) throws {
        sources = try ["js-yaml.min.js", "engine.js"].map { try String(contentsOf: directory.appending(path: $0), encoding: .utf8) }
    }
    static let app = try! Engine(directory: Bundle.main.bundleURL)

    struct Input: Encodable, Sendable {
        var source: String
        var name: String
        var id: String
        var pipelines: [String] = []
        var scripts: [String] = []
        var pins: [String] = []
        var sets: [RuleSet] = []
        var dns: CoreSettings.DNS?
        var tailscale: CoreSettings.Tailscale?
        var mitm: Mitm?
        var extra: CoreSettings.Extra?
    }

    /// `keep` is the JSON from `CoreSettings.keep`.
    func compile(_ input: Input, keep: String = "{}") async throws -> Compiled {
        var value = try JSONSerialization.jsonObject(with: JSONEncoder().encode(input)) as! [String: Any]
        value["keep"] = try JSONSerialization.jsonObject(with: Data(keep.utf8))
        return try await call("compile", value)
    }

    func read(_ text: String) async throws -> Imported { try await call("importText", ["text": text]) }

    func nodes(in text: String) async throws -> [PoolNode] {
        struct Reply: Decodable, Sendable { var nodes: [PoolNode] }
        let reply: Reply = try await call("nodes", ["text": text])
        return reply.nodes
    }

    func compose(_ recipe: Recipe) async throws -> Imported {
        let items = recipe.items.map { item -> [String: Any] in
            ["definition": item.node.definition, "name": item.name.isEmpty ? item.node.name : item.name,
             "dialer": item.dialer.flatMap { id in recipe.items.firstIndex { $0.id == id } } as Any? ?? NSNull()]
        }
        return try await call("compose", ["items": items, "rules": recipe.rules.rawValue])
    }

    private struct Failure: Decodable { var error: String }
    private func call<T: Decodable & Sendable>(_ name: String, _ value: [String: Any]) async throws -> T {
        let input = String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
        let output = try await run(name, input)
        let data = Data(output.utf8)
        if let failure = try? JSONDecoder().decode(Failure.self, from: data) { throw EngineError(message: failure.error) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func run(_ name: String, _ input: String) async throws -> String {
        let sources = sources
        let once = Once()
        return try await withCheckedThrowingContinuation { continuation in
            let thread = Thread {
                let context = JSContext()!
                for source in sources { context.evaluateScript(source) }
                let result = context.objectForKeyedSubscript("engine")?.objectForKeyedSubscript(name)?.call(withArguments: [input])
                let text = context.exception == nil && result?.isString == true ? result?.toString() : nil
                once.run { continuation.resume(with: text.map { .success($0) } ?? .failure(EngineError(message: context.exception?.toString() ?? "engine"))) }
            }
            thread.stackSize = 4 << 20 // deeply nested configurations
            thread.start()
            // JavaScriptCore has no public way to stop a script, so an endless one is left behind until the app closes.
            DispatchQueue.global().asyncAfter(deadline: .now() + 10) {
                once.run { continuation.resume(throwing: EngineError(message: L("處理超過 10 秒，可能是腳本沒有結束"))) }
            }
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func run(_ action: () -> Void) {
            let first = lock.withLock { defer { done = true }; return !done }
            if first { action() }
        }
    }
}
