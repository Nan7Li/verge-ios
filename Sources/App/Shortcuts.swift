import AppIntents

// The system reads these titles at build time, so they are plain texts and not L(...).

struct ConnectIntent: AppIntent {
    static let title: LocalizedStringResource = "連接 VPN"
    @MainActor func perform() async throws -> some IntentResult { try await Session.shared.turn(on: true); return .result() }
}

struct DisconnectIntent: AppIntent {
    static let title: LocalizedStringResource = "斷開 VPN"
    @MainActor func perform() async throws -> some IntentResult { try await Session.shared.turn(on: false); return .result() }
}
