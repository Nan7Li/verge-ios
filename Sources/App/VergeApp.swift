import SwiftUI

@main
struct VergeApp: App {
    @State private var session = Session.shared
    @AppStorage("accent") private var accent = ""
    @AppStorage("look") private var look = Look.system
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            MainView()
                .environment(session).environment(session.store).environment(session.library)
                .tint(Theme.primary)
                .id(accent)
                .preferredColorScheme(look.scheme)
                .onChange(of: phase, initial: true) { _, phase in
                    if phase == .active { session.appear() } else if phase == .background { session.store.stop() }
                }
                .onOpenURL { session.open($0) }
        }
    }
}

@MainActor
@Observable
final class Session {
    /// Shortcuts use the same one as the window.
    static let shared = Session()
    let vpn = VPN()
    let library: Library
    private(set) var store: Store
    private(set) var isDemo = false
    private(set) var settings = CoreSettings()
    private(set) var isWorking = false
    var tab = AppTab(rawValue: UserDefaults.standard.string(forKey: "tab") ?? "") ?? .home
    /// What is open inside the last tab.
    var morePath: [MorePage] = UserDefaults.standard.string(forKey: "page").flatMap { MorePage(rawValue: $0) }.map { [$0] } ?? []
    private(set) var automation = Automation()
    private(set) var trustedWiFi = UserDefaults.standard.stringArray(forKey: "trustedWiFi") ?? []
    /// A subscription link from another app, waiting for the user to confirm it.
    var incoming: Incoming?
    struct Incoming: Identifiable { let id = UUID(); var name: String; var url: String }

    static let defaultTestURL = "https://www.gstatic.com/generate_204"

    init() {
        library = Library(folder: .applicationSupportDirectory.appending(path: "profiles"), engine: .app)
        store = Store(api: try! Controller(vpn.server))
        if let data = UserDefaults.standard.data(forKey: "settings"), let old = try? JSONDecoder().decode(CoreSettings.self, from: data) { settings = old }
        if let data = UserDefaults.standard.data(forKey: "automation"), let old = try? JSONDecoder().decode(Automation.self, from: data) { automation = old }
        setTestURL()
        vpn.changed = { [weak self] in self?.follow() }
        if ProcessInfo.processInfo.arguments.contains("-demo") { setDemo(true) }
    }

    var isOn: Bool { isDemo || vpn.isOn }

    func appear() {
        Task {
            await vpn.refresh()
            follow()
            await updateDue()
        }
    }

    /// Keeps the live data in step with the VPN, which can also be switched in the system's settings.
    private func follow() {
        guard !isDemo else { return store.start() }
        guard vpn.isOn else { return store.end() }
        guard !isWorking else { return }
        store.start()
        // The app was closed between the start of the tunnel and the configuration.
        Task { if (try? await store.api.isLoaded()) == false { await apply() } }
    }

    func setDemo(_ on: Bool) {
        store.end()
        isDemo = on
        store = Store(api: on ? Demo() : try! Controller(vpn.server))
        setTestURL()
        follow()
    }

    func setTestURL() {
        let url = UserDefaults.standard.string(forKey: "testURL") ?? ""
        store.testURL = url.isEmpty ? Self.defaultTestURL : url
        store.closesOnSwitch = settings.extra?.closeOnSwitch ?? false
    }

    // MARK: VPN

    func toggle() async { if isDemo { setDemo(false) } else if vpn.isOn || vpn.isBusy { vpn.stop() } else { await connect() } }

    private func connect() async {
        guard !isWorking else { return }
        guard library.selected != nil else { tab = .profiles; return }
        isWorking = true
        defer { isWorking = false; follow() }
        do {
            // A mistake in the profile shows up before anything is started.
            let (payload, date) = try await compile()
            try await vpn.start(settings.routes ?? .init())
            do {
                try await waitForCore()
                try await store.load(payload)
                // It is kept for starts without the app; the connection is useful without it.
                try? await store.api.setAutomation(automation)
            } catch {
                vpn.stop()
                throw error
            }
            library.setApplied(at: date)
        } catch { store.problem = error.localizedDescription }
    }

    /// The core opens its port a moment after the tunnel is up.
    private func waitForCore() async throws {
        for _ in 0..<20 {
            if (try? await store.api.isLoaded()) != nil { return }
            try await Task.sleep(for: .milliseconds(250))
        }
        _ = try await store.api.isLoaded()
    }

    private func compile() async throws -> (String, Date) {
        guard let profile = library.selected else { throw EngineError(message: L("還沒有選擇配置")) }
        let date = Date.now
        return (try await library.compile(profile.id, settings: settings).payload, date)
    }

    /// Gives the running core the latest state of the selected profile. It keeps the old one when the new one is wrong.
    func apply() async {
        guard !isDemo, vpn.isOn, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let (payload, date) = try await compile()
            try await store.load(payload)
            library.setApplied(at: date)
            store.start()
        } catch { store.problem = error.localizedDescription }
    }

    /// Runs a change in the library, then hands the result to the core when it concerns what is running.
    func change(_ action: () async throws -> Void) async {
        do { try await action() } catch is CancellationError { return } catch { store.problem = error.localizedDescription; return }
        // The last profile was deleted, so there is nothing left to run.
        if library.selected == nil, vpn.isOn { vpn.stop() } else if library.needsApply { await apply() }
    }

    func set(_ change: ConfigChange) async {
        var next = settings
        next.apply(change)
        // The switch must not show something the core refused.
        if isOn { guard await store.apply(change) else { return } }
        if isDemo { return }
        keep(next)
        // The copy for starts without the app still has the old value.
        if vpn.isOn, !library.needsApply, let (payload, _) = try? await compile() { try? await store.api.save(payload) }
    }

    private func keep(_ next: CoreSettings) {
        settings = next
        store.closesOnSwitch = next.extra?.closeOnSwitch ?? false
        UserDefaults.standard.set(try? JSONEncoder().encode(next), forKey: "settings")
    }

    /// For settings that are part of the configuration. Returns false when the configuration does not work with them.
    func setSettings(_ next: CoreSettings) async -> Bool {
        do {
            if let id = library.selected?.id { _ = try await library.compile(id, settings: next) }
            let old = settings
            keep(next)
            guard !isDemo, vpn.isOn else { return true }
            do { try await reload() } catch { keep(old); throw error }
            return true
        } catch { store.problem = error.localizedDescription; return false }
    }

    private func reload() async throws {
        let (payload, date) = try await compile()
        try await store.load(payload)
        library.setApplied(at: date)
        store.retry()
    }

    func setAutomation(_ next: Automation) async {
        do {
            if isOn { try await store.api.setAutomation(next) }
            automation = next
            UserDefaults.standard.set(try? JSONEncoder().encode(next), forKey: "automation")
        } catch { store.problem = error.localizedDescription }
    }

    func setOnDemand(_ on: Bool) async { do { try await vpn.setOnDemand(on, except: trustedWiFi) } catch { store.problem = error.localizedDescription } }
    func setTrustedWiFi(_ names: [String]) async {
        trustedWiFi = names
        UserDefaults.standard.set(names, forKey: "trustedWiFi")
        if vpn.onDemand { await setOnDemand(true) }
    }

    // MARK: Shortcuts

    func turn(on: Bool) async throws {
        if isDemo { setDemo(false) }
        await vpn.refresh()
        guard on != vpn.isOn else { return }
        guard on else { return vpn.stop() }
        // The profiles cannot be read while the phone is locked, but the core has its own copy.
        guard UIApplication.shared.isProtectedDataAvailable else { return try await vpn.start(settings.routes ?? .init(), saved: true) }
        guard library.selected != nil else { throw EngineError(message: L("還沒有選擇配置")) }
        store.problem = nil
        await connect()
        if let problem = store.problem { store.problem = nil; throw EngineError(message: problem) }
    }

    // MARK: Backup

    private static let backedUp = ["settings", "automation", "look", "accent", "testURL", "sites", "trustedWiFi"]
    func backup() throws -> Data {
        var values: [String: Data] = [:]
        for key in Self.backedUp {
            guard let value = UserDefaults.standard.object(forKey: key) else { continue }
            values[key] = try PropertyListSerialization.data(fromPropertyList: [value], format: .binary, options: 0)
        }
        return try library.backup(settings: values)
    }
    func restore(_ data: Data) async throws {
        let values = try library.restore(data)
        for key in Self.backedUp {
            let value = values[key].flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [Any] }?.first
            UserDefaults.standard.set(value, forKey: key)
        }
        settings = UserDefaults.standard.data(forKey: "settings").flatMap { try? JSONDecoder().decode(CoreSettings.self, from: $0) } ?? .init()
        automation = UserDefaults.standard.data(forKey: "automation").flatMap { try? JSONDecoder().decode(Automation.self, from: $0) } ?? .init()
        trustedWiFi = UserDefaults.standard.stringArray(forKey: "trustedWiFi") ?? []
        setTestURL()
        if vpn.isOn, !isDemo { if library.selected == nil { vpn.stop() } else { await setAutomation(automation); await apply() } }
    }

    func open(_ page: MorePage) { morePath = [page]; tab = .more }

    private func updateDue() async {
        for profile in library.profiles where profile.isDue { try? await library.update(profile.id) }
        if library.needsApply { await apply() }
    }

    /// clash://install-config?url=…&name=…
    func open(_ link: URL) {
        guard link.host() == "install-config", let items = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems,
              let url = items.first(where: { $0.name == "url" })?.value else { return }
        tab = .profiles
        incoming = Incoming(name: items.first { $0.name == "name" }?.value ?? "", url: url)
    }
}
