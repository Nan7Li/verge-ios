import Network
import NetworkExtension
import os

/// The VPN itself. The core reads packets from the system's tunnel and the app talks to it on this phone's loopback.
final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "verge.tunnel")
    private var pressure: DispatchSourceMemoryPressure?
    private var network: String?

    override func startTunnel(options: [String: NSObject]?) async throws {
        let values = (protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration
        guard let port = values?["port"] as? Int, let secret = values?["secret"] as? String else { throw Failure(message: "no configuration") }
        try await setTunnelNetworkSettings(Self.settings)

        let home = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "core")
        try prepare(home)
        // The app sends the configuration right after it started the tunnel; the system's own switch uses the saved one.
        let fresh: Int32 = options?["app"] == nil ? 0 : 1
        if let error = home.path.withMutableCString({ home in secret.withMutableCString { VergeStart(home, Int32(port), $0, fresh) } }) {
            defer { free(error) }
            let message = String(cString: error)
            Logger().error("start: \(message, privacy: .public)")
            throw Failure(message: message)
        }
        watch()
    }

    override func stopTunnel(with reason: NEProviderStopReason) async {
        monitor.cancel()
        pressure?.cancel()
        VergeStop()
    }

    private static var settings: NEPacketTunnelNetworkSettings {
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        // The same addresses as in Go/main.go.
        settings.ipv4Settings = NEIPv4Settings(addresses: ["172.19.0.1"], subnetMasks: ["255.255.255.252"])
        settings.ipv4Settings?.includedRoutes = [.default()]
        // IPv6 always goes into the tunnel, or it would go around the proxy.
        settings.ipv6Settings = NEIPv6Settings(addresses: ["fdfe:dcba:9876::1"], networkPrefixLengths: [126])
        settings.ipv6Settings?.includedRoutes = [.default()]
        settings.dnsSettings = NEDNSSettings(servers: ["172.19.0.2"])
        settings.dnsSettings?.matchDomains = [""]
        settings.mtu = 4064
        return settings
    }

    /// Puts the lists that came with the app where the core looks for them, again after every app update.
    private func prepare(_ home: URL) throws {
        let files = FileManager.default
        // Readable while the phone is locked, so the VPN can come back by itself.
        try files.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        // The saved configuration holds node passwords.
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        var folder = home; try? folder.setResourceValues(values)
        for name in ["geoip.metadb", "geosite.dat"] {
            guard let source = Bundle.main.url(forResource: name, withExtension: nil) else { continue }
            let target = home.appending(path: name)
            func stamp(_ url: URL) -> [AnyHashable] {
                let values = try? files.attributesOfItem(atPath: url.path)
                return [values?[.size] as? Int, values?[.modificationDate] as? Date]
            }
            if stamp(source) != stamp(target) {
                try? files.removeItem(at: target)
                try files.copyItem(at: source, to: target)
                try? files.setAttributes([.modificationDate: stamp(source)[1].base as? Date ?? .now], ofItemAtPath: target.path)
            }
        }
    }

    private func watch() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self, path.status == .satisfied else { return }
            // The tunnel is one of the interfaces; only the one below it matters.
            let name = path.availableInterfaces.first { $0.type != .other }.map { "\($0.name) \(path.gateways)" }
            guard let name, name != self.network else { return }
            if self.network != nil { VergeNetworkChanged() }
            self.network = name
        }
        monitor.start(queue: queue)
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: queue)
        pressure.setEventHandler { VergeTrim() }
        pressure.resume()
        self.pressure = pressure
    }

    private struct Failure: LocalizedError { var message: String; var errorDescription: String? { message } }
}

private extension String {
    func withMutableCString<T>(_ body: (UnsafeMutablePointer<CChar>) -> T) -> T {
        var copy = Array(utf8CString)
        return copy.withUnsafeMutableBufferPointer { body($0.baseAddress!) }
    }
}
