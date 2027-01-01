import SwiftUI

@main
struct VergeApp: App {
    @State private var session = Session()
    @AppStorage("look") private var look = Look.system
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            MainView()
                .environment(session).environment(session.store).environment(session.library)
                .tint(Theme.primary)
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
    let vpn = VPN()
    let library: Library
    private(set) var store: Store
    private(set) var isDemo = false
    private(set) var settings = CoreSettings()
    private(set) var isWorking = false
    var tab = AppTab(rawValue: UserDefaults.standard.string(forKey: "tab") ?? "") ?? .home
    /// A subscription link from another app, waiting for the user to confirm it.
    var incoming: Incoming?
    struct Incoming: Identifiable { let id = UUID(); var name: String; var url: String }

    static let defaultTestURL = "https://www.gstatic.com/generate_204"

    init() {
        library = Library(folder: .applicationSupportDirectory.appending(path: "profiles"), engine: .app)
        store = Store(api: try! Controller(vpn.server))
        if let data = UserDefaults.standard.data(forKey: "settings"), let old = try? JSONDecoder().decode(CoreSettings.self, from: data) { settings = old }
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
            try await vpn.start()
            do {
                try await waitForCore()
                try await store.load(payload)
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
        return (try await library.compile(profile.id, keep: settings.keep).payload, date)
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
        settings = next
        UserDefaults.standard.set(try? JSONEncoder().encode(next), forKey: "settings")
        // The copy for starts without the app still has the old value.
        if vpn.isOn, !library.needsApply, let (payload, _) = try? await compile() { try? await store.api.save(payload) }
    }

    func setOnDemand(_ on: Bool) async { do { try await vpn.setOnDemand(on) } catch { store.problem = error.localizedDescription } }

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
