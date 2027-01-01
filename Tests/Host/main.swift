// The extension's part of the core on a cloud Mac: host <home> <port> <secret> [fresh]
import Foundation
let words = CommandLine.arguments
let host = CoreHost(home: URL(filePath: words[1]), port: Int(words[2])!, secret: words[3])
Task {
    do { try await host.start(fresh: words.count > 4, dns: [], tunnel: nil); print("ready") } catch { print("error: \(error.localizedDescription)"); exit(1) }
}
dispatchMain()
