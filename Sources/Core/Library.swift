import Foundation
import Observation

/// Overrides and a script, for one profile or for all of them.
struct Layer: Codable, Equatable, Sendable {
    var override = ""
    var script = ""
    var overrideOn = false
    var scriptOn = false
}

struct Profile: Codable, Equatable, Identifiable, Sendable {
    struct Usage: Codable, Equatable, Sendable { var used: Int; var total: Int; var expires: Date? }
    var id = UUID()
    var name: String
    /// Nil for a profile that was pasted or opened from a file.
    var url: String?
    /// When the content was downloaded or saved.
    var updated = Date.now
    /// When the overrides, the script or the pinned rules changed.
    var edited = Date.distantPast
    /// Hours between updates, as the subscription asks for.
    var interval: Int?
    var usage: Usage?
    var nodes = 0
    var groups = 0
    var rules = 0
    var providers = 0
    var layer = Layer()
    var pins: [String] = []
    /// Only for a profile composed from the node pool. Optional, because older files do not have it.
    var recipe: Recipe?

    var isDue: Bool { url != nil && interval.map { updated.addingTimeInterval(Double($0) * 3600) < .now } ?? false }
}

/// The profiles on this phone. They hold node passwords, so the files are encrypted while it is locked and never backed up.
@MainActor
@Observable
final class Library {
    private struct Saved: Codable {
        var profiles: [Profile] = []
        var selected: UUID?
        var global = Layer()
        /// When the overrides for all profiles changed.
        var changed = Date.distantPast
        /// When the selected profile was last given to the core.
        var applied = Date.distantPast
        /// Nodes the user added to the pool. Optional, because older files do not have it.
        var nodes: [PoolNode]?
        var sets: [RuleSet]?
    }

    private var saved = Saved()
    private(set) var busy: Set<UUID> = []
    private let folder: URL
    let engine: Engine

    init(folder: URL, engine: Engine) {
        self.folder = folder
        self.engine = engine
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        var target = folder; try? target.setResourceValues(values)
        if let data = try? Data(contentsOf: folder.appending(path: "library.json")), let old = try? JSONDecoder().decode(Saved.self, from: data) { saved = old }
    }

    var profiles: [Profile] { saved.profiles }
    var global: Layer { saved.global }

    var selected: Profile? { profiles.first { $0.id == saved.selected } }
    /// The running core does not have the latest state of the selected profile.
    var needsApply: Bool { selected.map { max($0.updated, $0.edited, saved.changed) > saved.applied } ?? false }
    func select(_ id: UUID) throws { saved.selected = id; saved.applied = .distantPast; try save() }
    func setApplied(at date: Date) { saved.applied = date; try? save() }

    private func write(_ data: Data, _ name: String) throws {
        #if os(iOS)
        try data.write(to: folder.appending(path: name), options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: folder.appending(path: name), options: .atomic)
        #endif
    }
    private func save() throws { try write(JSONEncoder().encode(saved), "library.json") }
    func source(_ id: UUID) throws -> String { try String(contentsOf: folder.appending(path: "\(id).yaml"), encoding: .utf8) }

    // MARK: Changes

    /// Reads the text before anything is saved, so a login page never replaces a working profile.
    private func store(_ text: String, in profile: Profile) async throws -> Int {
        let result = try await engine.read(text)
        var profile = profile
        (profile.nodes, profile.groups, profile.rules, profile.providers) = (result.nodes, result.groups, result.rules, result.providers)
        profile.updated = .now
        try write(Data(result.text.utf8), "\(profile.id).yaml")
        if let index = saved.profiles.firstIndex(where: { $0.id == profile.id }) { saved.profiles[index] = profile } else { saved.profiles.append(profile) }
        if selected == nil { saved.selected = profile.id }
        try save()
        return result.skipped
    }

    /// Returns how many links could not be used.
    @discardableResult
    func add(name: String, text: String) async throws -> Int { try await store(text, in: Profile(name: name.isEmpty ? L("本地配置") : name)) }

    @discardableResult
    func add(name: String, url: String) async throws -> Int {
        var profile = Profile(name: name, url: url.trimmingCharacters(in: .whitespacesAndNewlines))
        let text = try await download(&profile)
        return try await store(text, in: profile)
    }

    func update(_ id: UUID) async throws {
        guard var profile = profiles.first(where: { $0.id == id }), profile.url != nil, busy.insert(id).inserted else { return }
        defer { busy.remove(id) }
        let text = try await download(&profile)
        // Keep what was edited while the download ran.
        guard let now = profiles.first(where: { $0.id == id }) else { return }
        (profile.name, profile.layer, profile.pins, profile.edited) = (now.name, now.layer, now.pins, now.edited)
        _ = try await store(text, in: profile)
    }

    func edit(_ id: UUID, source: String) async throws {
        guard let profile = profiles.first(where: { $0.id == id }) else { return }
        _ = try await store(source, in: profile)
    }

    func change(_ id: UUID, _ change: (inout Profile) -> Void) throws {
        guard let index = saved.profiles.firstIndex(where: { $0.id == id }) else { return }
        let old = saved.profiles[index]
        change(&saved.profiles[index])
        if old.layer != saved.profiles[index].layer || old.pins != saved.profiles[index].pins { saved.profiles[index].edited = .now }
        try save()
    }

    func setGlobal(_ layer: Layer) throws { saved.global = layer; saved.changed = .now; try save() }

    func remove(_ id: UUID) throws {
        saved.profiles.removeAll { $0.id == id }
        if saved.selected == id { saved.selected = saved.profiles.first?.id; saved.applied = .distantPast }
        try save()
        try? FileManager.default.removeItem(at: folder.appending(path: "\(id).yaml"))
    }

    // MARK: Node pool

    var manualNodes: [PoolNode] { saved.nodes ?? [] }

    func addNodes(_ text: String) async throws {
        let new = try await engine.nodes(in: text)
        guard !new.isEmpty else { throw EngineError(message: L("裡面沒有節點")) }
        // The same node added again replaces the old one.
        saved.nodes = manualNodes.filter { old in !new.contains { $0.name == old.name } } + new
        try save()
    }

    func removeNode(_ name: String) throws { saved.nodes = manualNodes.filter { $0.name != name }; try save() }

    /// The static nodes of every profile that was not composed here. Their originals are already in the list.
    func profileNodes() async -> [(profile: Profile, nodes: [PoolNode])] {
        var result: [(profile: Profile, nodes: [PoolNode])] = []
        for profile in profiles where profile.recipe == nil {
            if let text = try? source(profile.id), let nodes = try? await engine.nodes(in: text), !nodes.isEmpty { result.append((profile, nodes)) }
        }
        return result
    }

    /// Writes a new composed profile, or the given one again.
    func compose(_ recipe: Recipe, name: String, id: UUID? = nil) async throws {
        let text = try await engine.compose(recipe).text
        var profile = id.flatMap { id in profiles.first { $0.id == id } } ?? Profile(name: "")
        profile.name = name.isEmpty ? L("組合配置") : name
        profile.recipe = recipe
        _ = try await store(text, in: profile)
    }

    // MARK: Rule sets

    var sets: [RuleSet] { saved.sets ?? [] }
    func setSets(_ sets: [RuleSet]) throws { saved.sets = sets; saved.changed = .now; try save() }

    // MARK: Backup

    private struct Backup: Codable { var version = 1; var library: Saved; var sources: [String: String]; var settings: [String: Data] }

    /// Everything except what belongs to this phone only. It holds node passwords.
    func backup(settings: [String: Data]) throws -> Data {
        let sources = Dictionary(uniqueKeysWithValues: try profiles.map { ($0.id.uuidString, try source($0.id)) })
        return try JSONEncoder().encode(Backup(library: saved, sources: sources, settings: settings))
    }

    /// Replaces everything and returns the settings. Nothing changes when the file is not a complete backup.
    func restore(_ data: Data) throws -> [String: Data] {
        guard let backup = try? JSONDecoder().decode(Backup.self, from: data), backup.version == 1,
              backup.library.profiles.allSatisfy({ backup.sources[$0.id.uuidString] != nil }) else { throw EngineError(message: L("這不是 Verge 的備份檔")) }
        for profile in backup.library.profiles { try write(Data(backup.sources[profile.id.uuidString]!.utf8), "\(profile.id).yaml") }
        let gone = profiles.filter { old in !backup.library.profiles.contains { $0.id == old.id } }
        saved = backup.library
        saved.applied = .distantPast
        try save()
        for profile in gone { try? FileManager.default.removeItem(at: folder.appending(path: "\(profile.id).yaml")) }
        return backup.settings
    }

    // MARK: Compile

    func compile(_ id: UUID, settings: CoreSettings? = nil, layer: Layer? = nil, global: Layer? = nil) async throws -> Compiled {
        guard let profile = profiles.first(where: { $0.id == id }) else { throw EngineError(message: "not-a-configuration") }
        let layers = [global ?? saved.global, layer ?? profile.layer]
        return try await engine.compile(.init(
            source: source(id), name: profile.name, id: id.uuidString,
            pipelines: layers.filter(\.overrideOn).map(\.override), scripts: layers.filter(\.scriptOn).map(\.script), pins: profile.pins,
            sets: sets.filter(\.on), dns: settings?.usedDNS, tailscale: settings?.usedTailscale, mitm: settings?.mitm, extra: settings?.extra), keep: settings?.keep ?? "{}")
    }

    // MARK: Download

    private func download(_ profile: inout Profile) async throws -> String {
        guard let text = profile.url, let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil else { throw EngineError(message: L("訂閱網址格式不對")) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        // Providers choose the format by this name.
        configuration.httpAdditionalHeaders = ["User-Agent": "clash.meta"]
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await URLSession(configuration: configuration).data(from: url) } catch let error as URLError {
            throw EngineError(message: L("下載訂閱失敗：\(error.localizedDescription)"))
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw EngineError(message: L("訂閱伺服器回應 \((response as? HTTPURLResponse)?.statusCode ?? 0)")) }
        guard data.count < 12 << 20 else { throw EngineError(message: L("訂閱內容超過 12 MB")) }
        profile.usage = Self.usage(http.value(forHTTPHeaderField: "subscription-userinfo"))
        profile.interval = http.value(forHTTPHeaderField: "profile-update-interval").flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil }
        if profile.name.isEmpty { profile.name = Self.fileName(http.value(forHTTPHeaderField: "content-disposition")) ?? url.host() ?? L("訂閱") }
        return String(decoding: data, as: UTF8.self)
    }

    nonisolated static func usage(_ header: String?) -> Profile.Usage? {
        guard let header else { return nil }
        var values: [String: Int] = [:]
        for part in header.split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2, let number = Double(pair[1]), number.isFinite, abs(number) < 1e18 { values[pair[0].lowercased()] = Int(number) }
        }
        guard let total = values["total"] else { return nil }
        return .init(used: (values["upload"] ?? 0) + (values["download"] ?? 0), total: total,
                     expires: values["expire"].flatMap { $0 > 0 ? Date(timeIntervalSince1970: Double($0)) : nil })
    }

    nonisolated static func fileName(_ header: String?) -> String? {
        guard let header else { return nil }
        for (pattern, encoded) in [(#"filename\*=(?:UTF-8|utf-8)''([^;]+)"#, true), (#"filename="?([^";]+)"?"#, false)] {
            guard let match = header.range(of: pattern, options: .regularExpression) else { continue }
            var name = String(header[match])
            name = encoded ? String(name[name.range(of: "''")!.upperBound...]) : name.replacingOccurrences(of: "filename=", with: "").replacingOccurrences(of: "\"", with: "")
            name = name.removingPercentEncoding ?? name
            for ending in [".yaml", ".yml", ".txt"] where name.hasSuffix(ending) { name.removeLast(ending.count) }
            if !name.isEmpty { return name }
        }
        return nil
    }
}
