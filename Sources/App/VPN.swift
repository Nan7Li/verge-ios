import NetworkExtension
import Observation

/// The VPN entry this app keeps in the iPhone's settings.
@MainActor
@Observable
final class VPN {
    private(set) var status = NEVPNStatus.invalid
    private(set) var startedAt: Date?
    private(set) var onDemand = false
    private var manager: NETunnelProviderManager?
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored var changed: () -> Void = {}

    /// Chosen once per installation. The extension reads both from the VPN entry.
    let server: Server = {
        if let data = UserDefaults.standard.data(forKey: "core"), let old = try? JSONDecoder().decode(Server.self, from: data) { return old }
        let new = Server.random()
        UserDefaults.standard.set(try? JSONEncoder().encode(new), forKey: "core")
        return new
    }()

    var isOn: Bool { status == .connected || status == .reasserting }
    var isBusy: Bool { status == .connecting || status == .disconnecting }

    /// Signing tools change the identifiers, so the extension's is read from the installed app.
    private static let extensionID: String? = {
        guard let folder = Bundle.main.builtInPlugInsURL, let items = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return nil }
        return items.lazy.filter { $0.pathExtension == "appex" }.compactMap { Bundle(url: $0)?.bundleIdentifier }.first
    }()

    /// Finds an entry from an earlier start. Never asks for permission.
    func refresh() async {
        if manager == nil { manager = try? await NETunnelProviderManager.loadAllFromPreferences().first } else { try? await manager?.loadFromPreferences() }
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: .NEVPNStatusDidChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.read() }
            }
        }
        read()
    }

    private func read() {
        let old = status
        status = manager?.connection.status ?? .invalid
        startedAt = isOn ? manager?.connection.connectedDate : nil
        onDemand = manager?.isOnDemandEnabled ?? false
        if old != status { changed() }
    }

    /// The first call makes the system ask whether the app may add a VPN.
    private func prepare(_ routes: Routes) async throws -> NETunnelProviderManager {
        await refresh()
        guard let id = Self.extensionID else { throw Failure.noExtension }
        let manager = manager ?? NETunnelProviderManager()
        let settings = NETunnelProviderProtocol()
        settings.providerBundleIdentifier = id
        settings.serverAddress = "Verge"
        settings.providerConfiguration = ["port": server.port, "secret": server.secret, "routes": try JSONEncoder().encode(routes)]
        settings.includeAllNetworks = routes.system
        settings.excludeLocalNetworks = true
        // Push messages and calls keep the way that Apple gives them.
        settings.excludeAPNs = true
        settings.excludeCellularServices = true
        manager.protocolConfiguration = settings
        manager.localizedDescription = "Verge"
        manager.isEnabled = true
        do {
            try await manager.saveToPreferences()
            // Without this the first start fails with "configuration is stale".
            try await manager.loadFromPreferences()
        } catch { throw Failure.refused(error.localizedDescription) }
        self.manager = manager
        return manager
    }

    /// Returns when the tunnel runs. The core lets nothing through until it gets its configuration.
    func start(_ routes: Routes, saved: Bool = false) async throws {
        let manager = try await prepare(routes)
        do { try manager.connection.startVPNTunnel(options: saved ? nil : ["app": NSNumber(value: true)]) } catch { throw Failure.refused(error.localizedDescription) }
        read()
        for _ in 0..<150 {
            try await Task.sleep(for: .milliseconds(200))
            read()
            if status == .connected { return }
            if status == .disconnected || status == .invalid { break }
        }
        let reason = await withCheckedContinuation { done in
            manager.connection.fetchLastDisconnectError { done.resume(returning: $0?.localizedDescription) }
        }
        stop()
        throw Failure.stopped(reason ?? L("系統沒有說明原因"))
    }

    func stop() {
        // With on-demand the system would start it again at once.
        if let manager, manager.isOnDemandEnabled {
            Task {
                manager.isOnDemandEnabled = false
                try? await manager.saveToPreferences()
                manager.connection.stopVPNTunnel()
                read()
            }
        } else { manager?.connection.stopVPNTunnel() }
    }

    /// On the Wi-Fi networks in `trusted` the system disconnects, everywhere else it connects.
    func setOnDemand(_ on: Bool, except trusted: [String] = []) async throws {
        guard let manager else { return }
        let home = NEOnDemandRuleDisconnect()
        home.interfaceTypeMatch = .wiFi
        home.ssidMatch = trusted
        manager.onDemandRules = (trusted.isEmpty ? [] : [home]) + [NEOnDemandRuleConnect()]
        manager.isOnDemandEnabled = on
        do { try await manager.saveToPreferences(); try await manager.loadFromPreferences() } catch { throw Failure.refused(error.localizedDescription) }
        read()
    }

    enum Failure: LocalizedError {
        case noExtension, refused(String), stopped(String)
        var errorDescription: String? {
            switch self {
            case .noExtension: L("安裝包裡沒有 VPN 擴充功能。簽名時請保留 PlugIns，不要移除擴充功能。")
            case .refused(let reason): L("系統不允許建立 VPN：\(reason)。如果你剛才按了允許，多半是簽名憑證沒有 Network Extension 權限，要換支援 VPN 的憑證重新簽名。")
            case .stopped(let reason): L("VPN 沒有啟動成功：\(reason)")
            }
        }
    }
}
