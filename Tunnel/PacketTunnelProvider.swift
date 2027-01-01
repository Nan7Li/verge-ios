import Network
import NetworkExtension
import os

/// The VPN itself. The core reads packets from the system's tunnel and the app talks to it on this phone's loopback.
final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "verge.tunnel")
    private var pressure: DispatchSourceMemoryPressure?
    private var network: String?
    private var host: CoreHost?

    override func startTunnel(options: [String: NSObject]?) async throws {
        let values = (protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration
        guard let port = values?["port"] as? Int, let secret = values?["secret"] as? String else { throw Failure(message: "no configuration") }
        // Once the tunnel is up, the system's resolver is the tunnel's own.
        let dns = Self.resolvers()
        try await setTunnelNetworkSettings(Self.settings((values?["routes"] as? Data).flatMap { try? JSONDecoder().decode(Routes.self, from: $0) } ?? Routes()))

        let home = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "core")
        try prepare(home)
        // The app sends the configuration right after it started the tunnel; the system's own switch uses the saved one.
        guard let tunnel = Self.descriptor() else { throw Failure(message: "no tunnel descriptor") }
        let host = CoreHost(home: home, port: port, secret: secret)
        do { try await host.start(fresh: options?["app"] != nil, dns: dns, tunnel: tunnel) } catch {
            Logger().error("start: \(error.localizedDescription, privacy: .public)")
            throw Failure(message: error.localizedDescription)
        }
        self.host = host
        watch()
    }

    override func stopTunnel(with reason: NEProviderStopReason) async {
        monitor.cancel()
        pressure?.cancel()
        await host?.stop()
        // The core runs once per process, so the next tunnel needs a new one.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { exit(0) }
    }

    override func sleep() async { await host?.sleep() }

    private static func settings(_ routes: Routes) -> NEPacketTunnelNetworkSettings {
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        // The same addresses as in CoreHost.
        settings.ipv4Settings = NEIPv4Settings(addresses: ["172.19.0.1"], subnetMasks: ["255.255.255.252"])
        func v4(_ range: Routes.Range) -> NEIPv4Route { NEIPv4Route(destinationAddress: range.address, subnetMask: range.mask) }
        func v6(_ range: Routes.Range) -> NEIPv6Route { NEIPv6Route(destinationAddress: range.address, networkPrefixLength: NSNumber(value: range.prefix)) }
        let around = (routes.bypass + (routes.hideIcon ? ["0.0.0.0/31", "::/127"] : [])).compactMap(Routes.Range.init)
        settings.ipv4Settings?.includedRoutes = routes.split ? ["0.0.0.0/1", "128.0.0.0/1"].compactMap(Routes.Range.init).map(v4) : [.default()]
        settings.ipv4Settings?.excludedRoutes = around.filter { !$0.isV6 }.map(v4)
        // IPv6 always goes into the tunnel, or it would go around the proxy.
        settings.ipv6Settings = NEIPv6Settings(addresses: ["fdfe:dcba:9876::1"], networkPrefixLengths: [126])
        settings.ipv6Settings?.includedRoutes = routes.split ? ["::/1", "8000::/1"].compactMap(Routes.Range.init).map(v6) : [.default()]
        settings.ipv6Settings?.excludedRoutes = around.filter(\.isV6).map(v6)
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
            // A list that the user updated stays until the app itself comes with another one.
            let values = try files.attributesOfItem(atPath: source.path)
            let stamp = "\(values[.size] ?? 0) \((values[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
            let note = home.appending(path: name + ".stamp")
            if (try? String(contentsOf: note, encoding: .utf8)) != stamp || !files.fileExists(atPath: target.path) {
                try? files.removeItem(at: target)
                try files.copyItem(at: source, to: target)
                try stamp.write(to: note, atomically: true, encoding: .utf8)
            }
        }
    }

    private func watch() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self, path.status == .satisfied else { return }
            // The tunnel is one of the interfaces; only the one below it matters.
            guard let below = path.availableInterfaces.first(where: { $0.type != .other }), let host else { return }
            let name = "\(below.name) \(path.gateways)", changed = network != nil && network != name
            network = name
            let kind = below.type == .wifi ? "wifi" : below.type == .cellular ? "cellular" : ""
            Task {
                await host.automation.networkIs(kind)
                if changed { await host.networkChanged(interface: below.name, dns: Self.resolvers()) }
            }
        }
        monitor.start(queue: queue)
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: .all, queue: queue)
        pressure.setEventHandler { [weak pressure] in
            guard let level = pressure?.data else { return }
            concord_memory_pressure(level.contains(.critical) ? 2 : level.contains(.warning) ? 1 : 0)
        }
        pressure.resume()
        self.pressure = pressure
    }

    /// The system does not hand out the tunnel's descriptor, so it is looked for among the open ones.
    private static func descriptor() -> Int32? {
        var name = [CChar](repeating: 0, count: Int(IFNAMSIZ))
        for number: Int32 in 0...1024 {
            var length = socklen_t(name.count)
            // SYSPROTO_CONTROL and UTUN_OPT_IFNAME
            if getsockopt(number, 2, 2, &name, &length) == 0, String(cString: name).hasPrefix("utun") {
                let copy = dup(number) // the core closes its own
                return copy < 0 ? nil : copy
            }
        }
        return nil
    }

    /// The DNS servers of the network below, for what a configuration sends to `system`.
    private static func resolvers() -> [String] {
        var state: __res_9_state = .init()
        guard res_9_ninit(&state) == 0 else { return [] }
        defer { res_9_ndestroy(&state) }
        var servers = [res_9_sockaddr_union](repeating: .init(), count: Int(MAXNS))
        let count = Int(res_9_getservers(&state, &servers, MAXNS))
        let found = servers.prefix(count).compactMap { server -> String? in
            var server = server, host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let size = socklen_t(server.sin.sin_len)
            let failed = withUnsafePointer(to: &server) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getnameinfo($0, size, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) } }
            let text = String(cString: host)
            guard failed == 0, text != CoreHost.addresses.dns else { return nil }
            guard text.contains(":") else { return text + ":53" }
            let scope = server.sin6.sin6_scope_id
            return "[\(text.prefix { $0 != "%" })\(scope == 0 ? "" : "%\(scope)")]:53"
        }
        return found.isEmpty ? ["223.5.5.5:53"] : found
    }

    private struct Failure: LocalizedError { var message: String; var errorDescription: String? { message } }
}
