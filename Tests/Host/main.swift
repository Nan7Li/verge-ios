// The extension's part of the core on a cloud Mac: host <home> <port> <secret> [fresh]
// VERGE_TUN=1 opens utun123 for it, which needs root.
import Foundation

func tunnel() -> Int32? {
    guard ProcessInfo.processInfo.environment["VERGE_TUN"] != nil else { return nil }
    let file = socket(PF_SYSTEM, SOCK_DGRAM, 2 /* SYSPROTO_CONTROL */)
    var info = ctl_info()
    withUnsafeMutableBytes(of: &info.ctl_name) { $0.copyBytes(from: Array("com.apple.net.utun_control".utf8)) }
    guard ioctl(file, 0xC064_4E03 /* CTLIOCGINFO */, &info) == 0 else { perror("ctl"); exit(1) }
    var address = sockaddr_ctl()
    address.sc_len = UInt8(MemoryLayout<sockaddr_ctl>.size); address.sc_family = UInt8(AF_SYSTEM); address.ss_sysaddr = 2; address.sc_id = info.ctl_id; address.sc_unit = 124
    let size = socklen_t(MemoryLayout<sockaddr_ctl>.size)
    guard withUnsafePointer(to: &address, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(file, $0, size) } }) == 0 else { perror("utun"); exit(1) }
    let setup = Process()
    setup.executableURL = URL(filePath: "/sbin/ifconfig")
    setup.arguments = ["utun123", CoreHost.addresses.v4, CoreHost.addresses.dns, "mtu", "\(CoreHost.addresses.mtu)", "up"]
    try! setup.run(); setup.waitUntilExit()
    return file
}

setvbuf(stdout, nil, _IONBF, 0)
let words = CommandLine.arguments
let host = CoreHost(home: URL(filePath: words[1]), port: Int(words[2])!, secret: words[3])
Task {
    do { try await host.start(fresh: words.count > 4, dns: [], tunnel: tunnel(), workers: UInt32(ProcessInfo.processInfo.environment["VERGE_WORKERS"] ?? "") ?? 0); print("ready") } catch { print("error: \(error.localizedDescription)"); exit(1) }
}
dispatchMain()
