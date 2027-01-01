import SwiftUI

@main
struct VergeApp: App {
    @State private var session = Session()
    @AppStorage("look") private var look = Look.system
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                if let store = session.store {
                    MainView().environment(store).id(ObjectIdentifier(store))
                } else {
                    WelcomeView()
                }
            }
            .environment(session)
            .tint(Theme.primary)
            .preferredColorScheme(look.scheme)
            .onChange(of: phase) { _, phase in
                if phase == .active { session.store?.start() } else if phase == .background { session.store?.stop() }
            }
        }
    }
}

@MainActor
@Observable
final class Session {
    private(set) var servers: [Server] = []
    private(set) var current: Server?
    private(set) var store: Store?
    private(set) var isDemo = false

    static let defaultTestURL = "https://www.gstatic.com/generate_204"

    init() {
        if let data = UserDefaults.standard.data(forKey: "servers"), let saved = try? JSONDecoder().decode([Server].self, from: data) {
            servers = saved.map { var server = $0; server.secret = Keychain.read(server.id) ?? ""; return server }
        }
        if ProcessInfo.processInfo.arguments.contains("-demo") { startDemo(); return }
        let last = UserDefaults.standard.string(forKey: "current")
        if let server = servers.first(where: { $0.id.uuidString == last }) ?? servers.first { open(server) }
    }

    func open(_ server: Server) {
        guard let api = try? Controller(server) else { return }
        UserDefaults.standard.set(server.id.uuidString, forKey: "current")
        current = server
        isDemo = false
        use(api)
    }

    func startDemo() { current = nil; isDemo = true; use(Demo()) }

    func leave() { store?.stop(); store = nil; current = nil; isDemo = false }

    private func use(_ api: any Controlling) {
        store?.stop()
        let next = Store(api: api)
        if let url = UserDefaults.standard.string(forKey: "testURL"), !url.isEmpty { next.testURL = url }
        store = next
        next.start()
    }

    /// Asks the controller first, so a wrong address or secret is never saved.
    func add(_ server: Server) async throws {
        _ = try await Controller(server).version()
        guard Keychain.write(server.secret, for: server.id) else { throw SaveError() }
        if let index = servers.firstIndex(where: { $0.id == server.id }) { servers[index] = server } else { servers.append(server) }
        save()
        open(server)
    }

    func remove(_ server: Server) {
        Keychain.delete(server.id)
        servers.removeAll { $0.id == server.id }
        save()
        if current?.id == server.id { if let next = servers.first { open(next) } else { leave() } }
    }

    private func save() { UserDefaults.standard.set(try? JSONEncoder().encode(servers), forKey: "servers") }

    struct SaveError: LocalizedError { var errorDescription: String? { L("無法把密鑰存進鑰匙圈") } }
}

/// Secrets stay on this phone: not in backups, not synced.
enum Keychain {
    private static func query(_ id: UUID) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "Verge", kSecAttrAccount: id.uuidString]
    }
    static func read(_ id: UUID) -> String? {
        var query = query(id), item: CFTypeRef?
        query[kSecReturnData] = true
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func write(_ secret: String, for id: UUID) -> Bool {
        delete(id)
        guard !secret.isEmpty else { return true }
        var item = query(id)
        item[kSecValueData] = Data(secret.utf8)
        item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
    static func delete(_ id: UUID) { SecItemDelete(query(id) as CFDictionary) }
}
