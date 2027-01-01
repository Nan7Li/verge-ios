import SwiftUI

struct MoreView: View {
    @Environment(Session.self) private var session
    @Environment(Store.self) private var store
    @AppStorage("look") private var look = Look.system
    @AppStorage("testURL") private var testURL = ""
    @State private var editing: Server?
    @State private var removing: Server?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink { LogsView() } label: { Label(L("日誌"), systemImage: "terminal") }
                    NavigationLink { TestView() } label: { Label(L("網站測試"), systemImage: "bolt") }
                }
                Section(L("控制器")) {
                    ForEach(session.servers) { server in
                        Button { session.open(server) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(server.title).foregroundStyle(Theme.foreground)
                                    Text(server.url.map(\.absoluteString) ?? server.address).font(.caption.monospaced()).foregroundStyle(Theme.secondary)
                                }
                                Spacer()
                                if server.id == session.current?.id { Image(systemName: "checkmark").foregroundStyle(Theme.primary) }
                            }
                        }
                        .swipeActions {
                            Button(L("刪除"), role: .destructive) { removing = server }
                            Button(L("編輯")) { editing = server }.tint(Theme.primary)
                        }
                    }
                    Button(L("新增控制器"), systemImage: "plus") { editing = Server() }
                    if session.isDemo { Button(L("離開示範"), systemImage: "rectangle.portrait.and.arrow.right") { session.servers.first.map(session.open) ?? session.leave() } }
                }
                Section {
                    Picker(L("外觀"), selection: $look) { ForEach(Look.allCases, id: \.self) { Text($0.title) } }
                    LabeledContent(L("測速網址")) {
                        TextField(Session.defaultTestURL, text: $testURL).multilineTextAlignment(.trailing)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .onSubmit {
                                if !testURL.isEmpty, !testURL.hasPrefix("http://"), !testURL.hasPrefix("https://") { testURL = "https://" + testURL }
                                store.testURL = testURL.isEmpty ? Session.defaultTestURL : testURL
                            }
                    }
                } header: { Text(L("設定")) }
                Section {
                    LabeledContent(L("版本"), value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")
                    Link(L("原版 Verge 桌面版"), destination: URL(string: "https://github.com/zzzgydi/verge")!)
                    Link("GPL-3.0", destination: URL(string: "https://www.gnu.org/licenses/gpl-3.0.html")!)
                } header: { Text(L("關於")) } footer: { Text(L("這是非官方的 iOS 版本，介面設計和圖示來自 zzzgydi/verge。")) }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.frame.ignoresSafeArea())
            .navigationTitle(L("更多"))
            .sheet(item: $editing) { ServerForm(server: $0) }
            .confirmationDialog(L("刪除這個控制器？"), isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, titleVisibility: .visible, presenting: removing) { server in
                Button(L("刪除"), role: .destructive) { session.remove(server) }
            } message: { Text($0.title) }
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

/// Opens well-known sites through one exit. The core makes the requests, not the phone.
struct TestView: View {
    private static let sites = [
        ("Google", "https://www.google.com/generate_204"), ("YouTube", "https://www.youtube.com/generate_204"), ("GitHub", "https://github.com"),
        ("Claude", "https://claude.ai/favicon.ico"), ("ChatGPT", "https://chatgpt.com/favicon.ico"), ("Telegram", "https://web.telegram.org"),
        ("Netflix", "https://www.netflix.com/favicon.ico"), ("Apple", "https://www.apple.com/library/test/success.html"), ("Bilibili", "https://www.bilibili.com/favicon.ico"),
    ]
    @Environment(Store.self) private var store
    @State private var exit = "DIRECT"
    @State private var results: [String: Delay] = [:]
    @State private var waiting: Set<String> = []
    @State private var run = 0

    var body: some View {
        List {
            Section {
                Picker(L("經過"), selection: $exit) {
                    ForEach(store.snapshot.visibleGroups(mode: .rule)) { Text($0.name).tag($0.name) }
                    Text("DIRECT").tag("DIRECT")
                }
            } footer: { Text(L("由控制器那台設備發出請求，測的是它的網絡，不是 iPhone 的。能連上不代表服務在該地區可用。")) }
            Section {
                ForEach(Self.sites, id: \.0) { name, _ in
                    HStack {
                        Text(name)
                        Spacer()
                        DelayPill(delay: results[name] ?? .untested, testing: waiting.contains(name))
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.frame.ignoresSafeArea())
        .navigationTitle(L("網站測試")).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(L("開始")) { run += 1 }.disabled(!waiting.isEmpty || !store.isOnline) } }
        .onAppear { if exit == "DIRECT", let first = store.snapshot.visibleGroups(mode: .rule).first { exit = first.name } }
        .onChange(of: exit) { results = [:] }
        .task(id: run) { if run > 0 { await test() } }
    }

    private func test() async {
        results = [:]
        waiting = Set(Self.sites.map(\.0))
        defer { waiting = [] }
        let (api, exit) = (store.api, exit)
        await withTaskGroup(of: (String, Delay?).self) { group in
            for (name, url) in Self.sites {
                group.addTask { (name, try? await api.delay(of: exit, provider: nil, url: url, timeout: 8000)) }
            }
            for await (name, delay) in group {
                // The result belongs to another exit if the choice changed meanwhile.
                if exit == self.exit { results[name] = delay }
                waiting.remove(name)
            }
        }
    }
}
