import Foundation

/// What keeps working while the app is closed: failover and network scenes.
actor Automation {
    struct Options: Codable {
        struct Failover: Codable { var on = false; var group = ""; var threshold = 2; var cooldown = 300; var interval = 60 }
        struct Scene: Codable { var network: String; var mode = ""; var group = ""; var node = "" }
        var failover = Failover()
        var scenes: [Scene] = []
    }
    struct Event: Codable { var id: String, time: Int, group: String, previous: String, selected: String, failures: Int, reverted: Bool }
    private struct Group { var name: String; var active: String; var members: [String] }

    private static let urls = ["https://www.gstatic.com/generate_204", "https://cp.cloudflare.com/generate_204"]
    private let client: CoreClient, home: URL
    private var options = Options(), events: [Event] = []
    private var failures = 0, node = "", cursor = 0, switched = Date.distantPast
    private var network = "", sceneProblem = ""
    private var loop: Task<Void, Never>?, scene: Task<Void, Never>?

    init(client: CoreClient, home: URL) { self.client = client; self.home = home }

    func start() {
        if let data = try? Data(contentsOf: home.appending(path: "failover.json")) { events = (try? JSONDecoder().decode([Event].self, from: data)) ?? [] }
        if let data = try? Data(contentsOf: home.appending(path: "options.json")) { try? set(data, keep: false) }
    }
    func stop() { loop?.cancel(); scene?.cancel() }

    func set(_ data: Data, keep: Bool) throws {
        var next = try JSONDecoder().decode(Options.self, from: data)
        next.failover.threshold = min(max(next.failover.threshold, 2), 10)
        next.failover.cooldown = min(max(next.failover.cooldown, 60), 3600)
        if next.failover.interval <= 0 { next.failover.interval = 60 }
        if keep { try write(data, "options.json") }
        (options, failures) = (next, 0)
        loop?.cancel()
        guard next.failover.on else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled, let wait = await self?.wait {
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                await self?.check()
            }
        }
    }
    /// Looks again soon after a first failure.
    private var wait: Int { failures > 0 ? min(10, options.failover.interval) : options.failover.interval }

    private func write(_ data: Data, _ name: String) throws {
        try data.write(to: home.appending(path: name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    private func object(_ method: String, _ params: [String: Any] = [:]) async -> [String: Any] { (try? await client.call(method, params)) as? [String: Any] ?? [:] }

    /// The group the user's choice sits in: groups in between are followed.
    private func target(_ wanted: String) async -> Group? {
        let all = await object("proxy.groups")
        var groups: [String: [String: Any]] = [:], types: [String: String] = [:]
        for group in all["groups"] as? [[String: Any]] ?? [] { if let name = group["name"] as? String { groups[name] = group; types[name] = group["type"] as? String } }
        for node in all["nodes"] as? [[String: Any]] ?? [] { if let name = node["name"] as? String { types[name] = node["type"] as? String } }
        var name = wanted
        if name.isEmpty {
            switch await object("config.general")["mode"] as? String {
            case "global": name = "GLOBAL"
            case "rule":
                var offset = 0, last = ""
                while true {
                    let page = await object("rule.list", ["offset": offset, "limit": 2000]), rules = page["rules"] as? [[String: Any]] ?? []
                    last = rules.last?["target"] as? String ?? last
                    offset += rules.count
                    if rules.isEmpty || page["more"] as? Int ?? 0 == 0 { break }
                }
                name = last
            default: return nil
            }
        }
        func choice(_ name: String) -> Bool { types[name]?.lowercased() == "selector" || types[name]?.lowercased() == "select" }
        func usable(_ name: String) -> Bool {
            let type = (types[name] ?? name).lowercased().replacingOccurrences(of: "-", with: "")
            return !["direct", "reject", "rejectdrop", "compatible", "pass", "dns", "tailscale"].contains(type) && name != "TAILSCALE"
        }
        for _ in 0..<8 {
            guard choice(name), let group = groups[name], let now = group["now"] as? String else { return nil }
            if choice(now) { name = now; continue }
            guard usable(now) else { return nil }
            return Group(name: name, active: now, members: (group["all"] as? [String] ?? []).filter { $0 != now && usable($0) })
        }
        return nil
    }

    /// Nil means that no address answered, or with `all` that one of them did not.
    private func measure(_ name: String, all: Bool) async -> Int? {
        var total = 0
        for url in Self.urls {
            let delay = await object("delay.test", ["proxy": name, "url": url, "timeout": 5000])["value"] as? Int ?? 0
            if delay > 0 { if !all { return delay }; total += delay } else if all { return nil }
        }
        return total > 0 ? total / Self.urls.count : nil
    }

    func check() async {
        let policy = options.failover
        guard let group = await target(policy.group) else { return }
        let alive = await measure(group.active, all: false) != nil
        if node != group.active { (node, failures) = (group.active, 0) }
        failures = alive ? 0 : failures + 1
        guard failures >= policy.threshold, Date().timeIntervalSince(switched) >= Double(policy.cooldown), !group.members.isEmpty else { return }
        // Four in each round, the next four in the next one.
        var best: (name: String, delay: Int)?
        let round = (0..<min(4, group.members.count)).map { group.members[(cursor + $0) % group.members.count] }
        cursor = (cursor + round.count) % group.members.count
        for name in round { if let delay = await measure(name, all: true), delay < best?.delay ?? .max { best = (name, delay) } }
        // When nothing answers, the network is down rather than the node. And the user may have chosen in the meantime.
        guard let best, !Task.isCancelled, await target(group.name)?.active == group.active, (try? await select(best.name, in: group.name)) != nil else { return }
        events.insert(Event(id: UUID().uuidString, time: Int(Date().timeIntervalSince1970), group: group.name, previous: group.active, selected: best.name, failures: failures, reverted: false), at: 0)
        events = Array(events.prefix(24))
        (failures, switched) = (0, Date())
        save()
    }

    private func select(_ node: String, in group: String) async throws { try await client.call("proxy.select", ["group": group, "proxy": node]) }
    private func save() { if let data = try? JSONEncoder().encode(events) { try? write(data, "failover.json") } }

    func revert(_ id: String) async throws {
        guard let event = events.first(where: { $0.id == id && !$0.reverted }) else { throw CoreSession.Failure(message: "no such event") }
        let group = (await object("proxy.groups", ["group": event.group])["groups"] as? [[String: Any]])?.first { $0["name"] as? String == event.group }
        guard group?["now"] as? String == event.selected else { throw CoreSession.Failure(message: "the group was changed since") }
        try await select(event.previous, in: event.group)
        if let index = events.firstIndex(where: { $0.id == id }) { events[index].reverted = true }
        save()
    }

    var status: [String: Any] {
        get throws {
            ["events": try JSONSerialization.jsonObject(with: JSONEncoder().encode(events)), "failures": failures, "network": network, "sceneProblem": sceneProblem]
        }
    }

    /// Runs a scene when the kind of network really changed, never against what the user chose since.
    func networkIs(_ kind: String) {
        scene?.cancel()
        guard !kind.isEmpty, kind != network else { return }
        if network.isEmpty { network = kind; return } // the start of the tunnel is not a change
        scene = Task {
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            network = kind
            var problems: [String] = []
            for scene in options.scenes where scene.network == kind {
                do {
                    if !scene.mode.isEmpty { try await client.call("config.patch", ["mode": scene.mode]) }
                    if !scene.group.isEmpty, !scene.node.isEmpty { try await select(scene.node, in: scene.group) }
                } catch { problems.append(error.localizedDescription) }
            }
            sceneProblem = problems.joined(separator: "; ")
        }
    }
}
