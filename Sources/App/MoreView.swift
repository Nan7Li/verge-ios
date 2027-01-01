import SwiftUI

enum MorePage: String, Hashable, CaseIterable {
    case connections, rules, logs, dns, capture, decrypt, modules, test, probe, diagnostics, sets, automation, network, routes, tailscale, lists, backup

    var title: String {
        switch self {
        case .connections: L("連線"); case .rules: L("規則"); case .logs: L("日誌"); case .dns: L("DNS 記錄")
        case .capture: L("抓包"); case .decrypt: L("HTTPS 解密"); case .modules: L("模組")
        case .test: L("網絡測試"); case .probe: L("分流探測"); case .diagnostics: L("網絡診斷")
        case .sets: L("規則集"); case .automation: L("自動切換"); case .network: L("網絡設定"); case .routes: L("VPN 路由"); case .tailscale: "Tailscale"
        case .lists: L("地理資料庫"); case .backup: L("備份與還原")
        }
    }
    private var icon: String {
        switch self {
        case .connections: "point.3.connected.trianglepath.dotted"; case .rules: "book"; case .logs: "terminal"; case .dns: "text.magnifyingglass"
        case .capture: "dot.radiowaves.left.and.right"; case .decrypt: "lock.open"; case .modules: "puzzlepiece.extension"
        case .test: "bolt"; case .probe: "arrow.triangle.branch"; case .diagnostics: "stethoscope"
        case .sets: "books.vertical"; case .automation: "arrow.triangle.2.circlepath"; case .network: "network"; case .routes: "arrow.triangle.branch"; case .tailscale: "circle.grid.3x3"
        case .lists: "map"; case .backup: "externaldrive"
        }
    }
    var label: some View { Label(title, systemImage: icon) }

    @MainActor @ViewBuilder var view: some View {
        switch self {
        case .connections: ConnectionsView(); case .rules: RulesView(); case .logs: LogsView(); case .dns: DNSLogView()
        case .capture: CaptureView(); case .decrypt: DecryptView(); case .modules: ModulesView()
        case .test: TestView(); case .probe: ProbeView(); case .diagnostics: DiagnosticsView()
        case .sets: RuleSetsView(); case .automation: AutomationView(); case .network: NetworkView(); case .routes: RoutesView(); case .tailscale: TailscaleView()
        case .lists: ListsView(); case .backup: BackupView()
        }
    }
}

struct MoreView: View {
    @Environment(Session.self) private var session
    @Environment(Store.self) private var store
    @AppStorage("look") private var look = Look.system
    @AppStorage("accent") private var accent = ""
    @AppStorage("testURL") private var testURL = ""
    @State private var custom: Color?

    var body: some View {
        @Bindable var session = session
        NavigationStack(path: $session.morePath) {
            List {
                Section {
                    NavigationLink(value: MorePage.connections) { MorePage.connections.label.badge(store.connections.count) }
                    links([.rules, .logs, .dns])
                }
                Section(L("抓包與改寫")) { links([.decrypt, .modules, .capture]) }
                Section(L("工具")) { links([.test, .probe, .diagnostics]) }
                Section(L("設定")) { links([.sets, .automation, .network, .routes, .tailscale, .lists, .backup]) }
                Section {
                    Picker(L("外觀"), selection: $look) { ForEach(Look.allCases, id: \.self) { Text($0.title) } }
                    accents
                    LabeledContent(L("測速網址")) {
                        TextField(Session.defaultTestURL, text: $testURL).multilineTextAlignment(.trailing)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .onSubmit {
                                if !testURL.isEmpty, !testURL.hasPrefix("http://"), !testURL.hasPrefix("https://") { testURL = "https://" + testURL }
                                session.setTestURL()
                            }
                    }
                    Toggle(L("示範模式"), isOn: Binding { session.isDemo } set: { session.setDemo($0) })
                } header: { Text("App") }
                Section {
                    LabeledContent(L("版本"), value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")
                    Link(L("原版 Verge 桌面版"), destination: URL(string: "https://github.com/zzzgydi/verge")!)
                    Link("GPL-3.0", destination: URL(string: "https://www.gnu.org/licenses/gpl-3.0.html")!)
                } header: { Text(L("關於")) } footer: { Text(L("這是非官方的 iOS 版本，介面設計和圖示來自 zzzgydi/verge，核心是 Concord。")) }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.frame.ignoresSafeArea())
            .navigationTitle(L("更多"))
            .navigationDestination(for: MorePage.self) { $0.view }
        }
    }

    private func links(_ pages: [MorePage]) -> some View { ForEach(pages, id: \.self) { page in NavigationLink(value: page) { page.label } } }

    private var accents: some View {
        HStack(spacing: 10) {
            Text(L("強調色"))
            Spacer(minLength: 0)
            ForEach(Accent.presets, id: \.name) { preset in
                let on = accent == preset.value
                Button { accent = preset.value } label: {
                    Circle().fill(preset.color).frame(width: 22, height: 22)
                        .overlay { if on { Image(systemName: "checkmark").font(.caption2.bold()).foregroundStyle(Theme.onPrimary) } }
                        .frame(width: 26, height: 40).contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityLabel(preset.name).accessibilityAddTraits(on ? .isSelected : [])
            }
            ColorPicker(L("自訂顏色"), selection: Binding { custom ?? Theme.primary } set: { custom = $0 }, supportsOpacity: false).labelsHidden()
                // A new accent draws everything again and closes the picker, so it waits for the finger.
                .task(id: custom) {
                    guard let custom, (try? await Task.sleep(for: .seconds(1))) != nil else { return }
                    accent = Accent.text(custom)
                }
        }
    }
}

struct LogsView: View {
    @Environment(Store.self) private var store
    @State private var level: LogLine.Level?
    @State private var search = ""

    var body: some View {
        let lines = store.logs.reversed().filter { (level == nil || $0.level == level) && (search.isEmpty || $0.text.localizedCaseInsensitiveContains(search)) }
        List {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    pill(nil, L("全部"), store.logs.count, Theme.primary)
                    ForEach(LogLine.Level.allCases, id: \.self) { item in
                        pill(item, item.rawValue.uppercased(), store.logs.count { $0.level == item }, item.color)
                    }
                }
                .padding(.vertical, 1)
            }
            .row()
            ForEach(lines) { line in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Tag(text: line.level.rawValue.uppercased(), color: line.level.color)
                        Text(line.time, format: .dateTime.hour().minute().second()).font(.caption2.monospacedDigit()).foregroundStyle(Theme.secondary)
                    }
                    Text(line.text).font(.caption.monospaced()).textSelection(.enabled)
                }
                .overlay(alignment: .leading) {
                    if line.level == .error || line.level == .warning { line.level.color.frame(width: 2.5).offset(x: -12) }
                }
                .contextMenu { Button(L("複製"), systemImage: "doc.on.doc") { copy(line.text) } }
                .row()
            }
            if lines.isEmpty { ContentUnavailableView(L("沒有符合條件的日誌"), systemImage: "terminal").row().listRowSeparator(.hidden) }
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
        .page(L("日誌"), large: false)
        .searchable(text: $search, prompt: L("包含關鍵詞"))
        .autocorrectionDisabled()
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { store.logsPaused.toggle() } label: { Image(systemName: store.logsPaused ? "play.fill" : "pause") }
                    .accessibilityLabel(store.logsPaused ? L("繼續") : L("暫停"))
                Menu {
                    Picker(L("接收級別"), selection: Binding { store.logLevel } set: { store.setLogLevel($0) }) {
                        ForEach(LogLine.Level.allCases, id: \.self) { Text($0.rawValue.uppercased()).tag($0.rawValue) }
                    }
                    ShareLink(L("分享日誌"), item: lines.reversed().map { "\($0.time.formatted(.iso8601)) \($0.level.rawValue) \($0.text)" }.joined(separator: "\n"))
                    Button(L("清空日誌"), systemImage: "trash", role: .destructive) { store.clearLogs() }
                } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel(L("更多操作"))
            }
        }
    }

    private func pill(_ value: LogLine.Level?, _ title: String, _ count: Int, _ color: Color) -> some View {
        let on = level == value
        return Button { level = value } label: {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text("\(title) \(count)").monospacedDigit()
            }
            .font(.caption.weight(.medium)).padding(.horizontal, 10).padding(.vertical, 7)
            .background(on ? Theme.selected : .clear, in: .capsule)
            .overlay(Capsule().stroke(on ? Theme.selectedBorder : Theme.border, lineWidth: 1))
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}

private extension LogLine.Level {
    var color: Color {
        switch self {
        case .error: Theme.danger
        case .warning: Theme.warning
        case .info: Theme.upload
        case .debug: Theme.secondary
        }
    }
}
