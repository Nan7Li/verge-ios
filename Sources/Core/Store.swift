import Foundation
import Observation

/// Everything the pages show about one core.
@MainActor
@Observable
final class Store {
    enum Status: Equatable { case stopped, connecting, running, offline(String) }

    let api: any Controlling
    private(set) var status = Status.stopped
    private(set) var version = ""
    private(set) var config: CoreConfig?
    private(set) var snapshot = ProxySnapshot()
    private(set) var rules: [Rule] = []
    private(set) var providers: [RuleProvider] = []
    private(set) var updating: Set<String> = []

    static let samples = 40
    private(set) var history: [Traffic] = []
    private(set) var peak = Traffic(up: 0, down: 0)
    private(set) var total: Traffic?
    private(set) var memory: Int?
    private(set) var connections: [Connection] = []
    private(set) var closed: [Connection] = []
    var connectionsPaused = false { didSet { if !connectionsPaused { connections = latest } } }
    private var latest: [Connection] = []
    /// Every list of the connections costs the core memory and time, so it comes often only while it is looked at.
    private var interval = 5 { didSet { if interval != oldValue { intervalChanged?.yield() } } }
    private var intervalChanged: AsyncStream<Void>.Continuation?

    func watchConnections(_ closely: Bool) { interval = closely ? 1 : 5 }

    private(set) var logs: [LogLine] = []
    var logsPaused = false
    private(set) var logLevel = "info"
    private var logNumber = 0

    private(set) var measured: [String: Delay] = [:]
    private(set) var testing: Set<String> = []
    private(set) var progress: (done: Int, total: Int)?
    /// The last thing that went wrong; the main view shows it once.
    var problem: String?

    var testURL = "https://www.gstatic.com/generate_204"
    private var live: Task<Void, Never>?
    private var logTask: Task<Void, Never>?
    private var testTask: Task<Void, Never>?

    init(api: any Controlling) { self.api = api }

    var traffic: Traffic? { status == .running ? history.last : nil }
    var isOnline: Bool { status == .running }

    // MARK: Live data

    /// Connects, and connects again after every interruption, until `stop()`.
    func start() {
        guard live == nil else { return }
        status = .connecting
        live = Task { [weak self] in
            var wait = 1.0
            while !Task.isCancelled {
                guard let self else { return }
                do {
                    try await self.load()
                    self.status = .running
                    self.restartLogs()
                    wait = 1
                    try await self.follow()
                } catch is CancellationError {
                    return
                } catch {
                    if Task.isCancelled { return }
                    self.status = .offline(error.localizedDescription)
                }
                self.logTask?.cancel()
                try? await Task.sleep(for: .seconds(wait))
                wait = min(wait * 2, 15)
            }
        }
    }

    /// iOS stops the app in the background, so the streams are closed first.
    func stop() {
        live?.cancel(); live = nil
        logTask?.cancel(); logTask = nil
        stopTesting()
    }

    func retry() { stop(); start() }

    /// The VPN is off: what was live is over, the rest stays readable.
    func end() {
        stop()
        status = .stopped
        (history, peak, total, memory) = ([], Traffic(up: 0, down: 0), nil, nil)
        (latest, connections) = ([], [])
    }

    private func load() async throws {
        version = try await api.version()
        async let config = api.config()
        async let proxies = api.proxies()
        (self.config, snapshot) = try await (config, proxies)
        // The rest is useful without these, so a failure here does not stop it.
        rules = (try? await api.rules()) ?? rules
        providers = (try? await api.ruleProviders()) ?? providers
    }

    private func follow() async throws {
        let api = api
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { for try await value in api.traffic() { await self.add(value) } }
            group.addTask { try await self.followConnections() }
            group.addTask {
                // Some builds have no memory reading; the page then shows a dash.
                do { for try await value in api.memory() { await self.add(value) } } catch {}
                try await Task.sleep(for: .seconds(86_400 * 365))
            }
            // The first stream that ends means the connection is gone.
            defer { group.cancelAll() }
            _ = try await group.next()
            throw ControllerError.unreachable(L("連線中斷"))
        }
    }

    private func followConnections() async throws {
        let api = api
        let (changes, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        intervalChanged = continuation
        defer { continuation.finish() }
        while !Task.isCancelled {
            let seconds = interval
            // Whichever ends first: the stream, which is an error, or the wish for another interval.
            try await withThrowingTaskGroup(of: Bool.self) { group in
                group.addTask {
                    for try await value in api.connections(every: seconds) { await self.add(value, after: seconds) }
                    return false
                }
                group.addTask { for await _ in changes { return true }; return true }
                defer { group.cancelAll() }
                if try await group.next() == false { throw ControllerError.unreachable(L("連線中斷")) }
            }
        }
    }

    private func add(_ value: Traffic) {
        history.append(value)
        if history.count > Self.samples { history.removeFirst(history.count - Self.samples) }
        peak = Traffic(up: max(peak.up, value.up), down: max(peak.down, value.down))
    }

    private func add(_ value: Memory) { if value.inuse > 0 { memory = value.inuse } }

    func add(_ value: ConnectionSnapshot, after seconds: Int = 1) {
        total = Traffic(up: value.uploadTotal, down: value.downloadTotal)
        let before = Dictionary(latest.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        let now = (value.connections ?? []).map { connection in
            var connection = connection
            if let old = before[connection.id] {
                connection.upRate = max(0, connection.upload - old.upload) / seconds
                connection.downRate = max(0, connection.download - old.download) / seconds
            }
            return connection
        }
        let alive = Set(now.map(\.id))
        let gone = latest.filter { !alive.contains($0.id) }.map { var old = $0; old.upRate = 0; old.downRate = 0; return old }
        if !gone.isEmpty { closed = Array((gone + closed).prefix(300)) }
        latest = now
        if !connectionsPaused { connections = now }
    }

    // MARK: Logs

    func setLogLevel(_ level: String) { logLevel = level; restartLogs() }

    private func restartLogs() {
        logTask?.cancel()
        let (api, level) = (api, logLevel)
        logTask = Task { [weak self] in
            while !Task.isCancelled {
                do { for try await line in api.logs(level: level) { self?.add(line) } } catch {}
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    func add(_ line: RawLog) {
        guard !logsPaused else { return }
        logNumber += 1
        logs.append(LogLine(id: logNumber, time: .now, level: .init(rawValue: line.type) ?? .info, text: line.payload))
        if logs.count > 1000 { logs.removeFirst(logs.count - 1000) }
    }

    func clearLogs() { logs = [] }
    func clearClosed() { closed = [] }

    // MARK: Actions

    /// Runs one action, and reports a failure instead of hiding it.
    @discardableResult
    private func attempt(_ action: () async throws -> Void) async -> Bool {
        do { try await action(); return true } catch is CancellationError { return false } catch {
            problem = error.localizedDescription
            return false
        }
    }

    func refresh() async {
        guard status != .stopped else { return }
        await attempt {
            try await load()
            if !isOnline { retry() }
        }
    }

    @discardableResult
    func apply(_ change: ConfigChange) async -> Bool {
        await attempt {
            try await api.patch(change)
            // What is shown is what the core says, not what was asked for.
            config = try await api.config()
            if case .mode = change { snapshot = try await api.proxies() }
        }
    }

    @discardableResult
    @ObservationIgnored var closesOnSwitch = false

    func select(_ node: String, in group: String) async -> Bool {
        await attempt {
            try await api.select(node, in: group)
            if closesOnSwitch {
                for try await now in api.connections(every: 1) {
                    for connection in now.connections ?? [] where connection.chains.contains(group) { try? await api.close(connection: connection.id) }
                    break
                }
            }
            snapshot = try await api.proxies()
        }
    }

    func load(_ payload: String) async throws {
        try await api.load(payload)
        measured = [:]
        if isOnline { try await load() }
    }

    func close(_ connection: Connection) async { await attempt { try await api.close(connection: connection.id) } }
    func closeAll() async { await attempt { try await api.close(connection: nil) } }

    func update(_ provider: RuleProvider) async {
        guard updating.insert(provider.name).inserted else { return }
        defer { updating.remove(provider.name) }
        await attempt {
            try await api.updateRuleProvider(provider.name)
            providers = try await api.ruleProviders()
            rules = try await api.rules()
        }
    }

    // MARK: Delay

    /// A group shows the delay of the node it currently uses.
    func delay(of name: String) -> Delay {
        let leaf = snapshot.route(from: name).last ?? name
        return measured[leaf] ?? snapshot.nodes[leaf]?.delay ?? .untested
    }

    func tiers(_ names: [String]) -> [Delay.Tier: Int] {
        names.reduce(into: [:]) { $0[delay(of: $1).tier, default: 0] += 1 }
    }

    var allTestable: [String] {
        var seen: Set<String> = []
        return snapshot.groups.filter { $0.name != "GLOBAL" }.flatMap { snapshot.testable(in: $0) }.filter { seen.insert($0).inserted }
    }

    /// The fastest measured node of a group, or nil when nothing was measured.
    func fastest(in group: Proxy) -> String? {
        snapshot.testable(in: group).filter { if case .measured = delay(of: $0) { true } else { false } }
            .min { delay(of: $0).order < delay(of: $1).order }
    }

    /// Tests nodes one by one, ten at a time. The core's own group test is not used: it clears a manual choice.
    func test(_ names: [String]) {
        guard testTask == nil, !names.isEmpty else { return }
        testing = Set(names)
        progress = (0, names.count)
        let (api, url, nodes) = (api, testURL, snapshot.nodes)
        testTask = Task {
            do {
                try await withThrowingTaskGroup(of: (String, Delay).self) { group in
                    var waiting = names.makeIterator()
                    func next() {
                        guard let name = waiting.next() else { return }
                        group.addTask { (name, try await api.delay(of: name, provider: nodes[name]?.provider, url: url, timeout: 5000)) }
                    }
                    for _ in 0..<10 { next() }
                    while let (name, delay) = try await group.next() {
                        if Task.isCancelled { break }
                        measured[name] = delay
                        testing.remove(name)
                        progress?.done += 1
                        next()
                    }
                }
            } catch is CancellationError {} catch { if !Task.isCancelled { problem = error.localizedDescription } }
            // A test started after this one was stopped owns the state now.
            if !Task.isCancelled { finishTesting() }
        }
    }

    func stopTesting() { testTask?.cancel(); finishTesting() }
    private func finishTesting() { testTask = nil; testing = []; progress = nil }
}
