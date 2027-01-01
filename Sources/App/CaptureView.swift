import SwiftUI

/// Reads the HTTPS traffic of chosen sites.
struct CaptureView: View {
    @Environment(Session.self) private var session
    @Environment(Store.self) private var store
    @State private var capturing = false
    @State private var flows: [Flow] = []
    @State private var search = ""
    @State private var busy = false
    @State private var composing: Draft?

    private var reading: Bool { session.settings.mitm?.on == true }

    var body: some View {
        let shown = flows.filter { search.isEmpty || $0.url.localizedCaseInsensitiveContains(search) || $0.method.localizedCaseInsensitiveContains(search) || "\($0.status)".hasPrefix(search) }
        List {
            if !reading {
                Section {
                    NavigationLink(value: MorePage.decrypt) { MorePage.decrypt.label }
                } footer: { Text(L("先開啟 HTTPS 解密並安裝證書，才能看到內容。")) }
            }
            if !store.isOnline { Text(L("先到概覽連接 VPN。")).font(.subheadline).foregroundStyle(Theme.secondary) }
            else if capturing || !flows.isEmpty {
                ForEach(shown) { flow in NavigationLink { FlowView(flow: flow) { composing = $0 } } label: { FlowRow(flow: flow) } }
                if shown.isEmpty { Text(flows.isEmpty ? L("還沒有抓到請求。打開要看的網站或 App 試試。") : L("沒有符合的請求")).font(.subheadline).foregroundStyle(Theme.secondary) }
            } else { Text(L("抓到的內容可能有密碼，只留在這部手機的記憶體，斷開 VPN 後就會消失。")).font(.subheadline).foregroundStyle(Theme.secondary) }
        }
        .scrollContentBackground(.hidden).background(Theme.frame.ignoresSafeArea())
        .navigationTitle(L("抓包")).navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: L("搜尋網址、方法或狀態碼")).autocorrectionDisabled()
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { composing = Draft(method: "GET", url: "https://") } label: { Image(systemName: "paperplane") }.accessibilityLabel(L("發送請求"))
                if busy { ProgressView() }
                else { Button(capturing ? L("停止") : L("開始"), action: toggle).disabled(!store.isOnline || !reading) }
            }
        }
        .task(id: store.status) { await follow() }
        .sheet(item: $composing) { ComposeRequest(draft: $0) }
    }

    private func toggle() {
        busy = true
        Task {
            do { try await store.api.setCapturing(!capturing); capturing.toggle() } catch { store.problem = error.localizedDescription }
            busy = false
        }
    }
    private func follow() async {
        guard store.isOnline else { (capturing, flows) = (false, []); return }
        while !Task.isCancelled {
            if !busy, let on = try? await store.api.isCapturing() { capturing = on }
            if capturing || flows.isEmpty, let new = try? await store.api.flows(), new != flows { flows = new }
            try? await Task.sleep(for: .seconds(1.5))
        }
    }
}

extension Draft: Identifiable { var id: String { method + url } }

private func color(status: Int) -> Color {
    switch status { case 200..<300: Theme.success; case 300..<400: Theme.upload; case 400..<500: Theme.warning; case 500...: Theme.danger; default: Theme.secondary }
}

private struct FlowRow: View {
    let flow: Flow
    var body: some View {
        HStack(spacing: 10) {
            Text(flow.status == 0 ? "…" : "\(flow.status)").font(.caption.monospacedDigit().weight(.semibold)).foregroundStyle(color(status: flow.status)).frame(width: 32)
            VStack(alignment: .leading, spacing: 4) {
                Text(flow.host).font(.subheadline.weight(.medium)).lineLimit(1)
                Text(flow.path).font(.caption.monospaced()).foregroundStyle(Theme.secondary).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 6) {
                    Tag(text: flow.method, color: Theme.primary)
                    if flow.rewritten == true { Tag(text: L("已修改"), color: Theme.warning) }
                    Text("\(bytes(flow.resSize).text) · \(flow.duration) ms").font(.caption2.monospacedDigit()).foregroundStyle(Theme.secondary)
                }
                if let error = flow.error { Text(error).font(.caption2).foregroundStyle(Theme.danger).lineLimit(2) }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct FlowView: View {
    @Environment(Store.self) private var store
    let flow: Flow
    let edit: (Draft) -> Void
    @State private var showResponse = true
    @State private var detail: FlowDetail?
    @State private var bodies: [Bool: FlowBody] = [:]
    @State private var error: String?

    var body: some View {
        let headers = (showResponse ? detail?.responseHeaders : detail?.requestHeaders) ?? [:]
        List {
            Section {
                Text(flow.url).font(.footnote.monospaced()).textSelection(.enabled)
                LabeledContent(L("狀態"), value: "\(flow.status) · \(detail?.proto ?? "") · \(flow.duration) ms")
                if let chains = detail?.route?.chains, !chains.isEmpty { LabeledContent(L("經過"), value: chains.reversed().joined(separator: " → ")) }
                if let text = detail?.error ?? detail?.reason, !text.isEmpty { Text(text).font(.footnote).foregroundStyle(Theme.danger) }
                ForEach(Array((detail?.actions ?? []).enumerated()), id: \.offset) { _, action in LabeledContent(action.module ?? L("修改"), value: [action.kind, action.detail ?? ""].joined(separator: " ")).font(.footnote) }
            }
            Segments(items: [(false, L("請求")), (true, L("回應"))], selection: showResponse) { showResponse = $0 }.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            Section(L("標頭")) {
                ForEach(headers.keys.sorted(), id: \.self) { name in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).font(.caption.weight(.semibold)).foregroundStyle(Theme.secondary)
                        Text(headers[name]!.joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
            }
            if let page = bodies[showResponse], !page.data.isEmpty {
                Section {
                    if let text = page.text {
                        Text(pretty(text)).font(.caption.monospaced()).textSelection(.enabled)
                        Button(L("複製"), systemImage: "doc.on.doc") { copy(text) }
                    } else { Text(L("這是二進位內容，不能顯示。")).foregroundStyle(Theme.secondary) }
                } header: { Text(L("內容")) } footer: { if page.truncated == true { Text(L("內容太長，只顯示開頭。")) } }
            }
            if let error { Text(error).font(.footnote).foregroundStyle(Theme.danger) }
        }
        .scrollContentBackground(.hidden).background(Theme.frame.ignoresSafeArea())
        .navigationTitle(flow.host).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Menu {
                Button(L("複製網址"), systemImage: "link") { copy(flow.url) }
                Button(L("複製為 cURL"), systemImage: "terminal") { copy(draft.curl) }
                Button(L("編輯後重新發送"), systemImage: "paperplane") { edit(draft) }
            } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel(L("更多操作"))
        }
        .task {
            do { detail = try await store.api.detail(flow.id) } catch { self.error = error.localizedDescription }
            for response in [false, true] { bodies[response] = try? await store.api.body(flow.id, response: response) }
        }
    }

    private var draft: Draft {
        Draft(method: flow.method, url: flow.url, headers: detail?.requestHeaders?.filter { !["host", "content-length", "connection"].contains($0.key.lowercased()) },
              body: bodies[false].flatMap { $0.truncated == true ? nil : $0.text })
    }
    private func pretty(_ text: String) -> String {
        guard let first = text.first(where: { !$0.isWhitespace }), "{[".contains(first), let value = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .withoutEscapingSlashes]) else { return text }
        return String(decoding: data, as: UTF8.self)
    }
}

/// One header per line, as in the protocol.
private func lines(_ headers: [String: [String]]?) -> String {
    (headers ?? [:]).sorted { $0.key < $1.key }.flatMap { name, values in values.map { "\(name): \($0)" } }.joined(separator: "\n")
}
private func headers(_ text: String) -> [String: [String]] {
    var result: [String: [String]] = [:]
    for line in text.split(separator: "\n") {
        let pair = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        if pair.count == 2, !pair[0].isEmpty { result[pair[0], default: []].append(pair[1]) }
    }
    return result
}

private struct ComposeRequest: View {
    private static let methods = ["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"]
    @Environment(\.dismiss) private var dismiss
    @State private var method: String
    @State private var url: String
    @State private var head: String
    @State private var content: String
    @State private var result: String?
    @State private var failed = false
    @State private var busy = false

    init(draft: Draft) {
        _method = State(initialValue: draft.method); _url = State(initialValue: draft.url)
        _head = State(initialValue: lines(draft.headers)); _content = State(initialValue: draft.body ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(L("方法"), selection: $method) { ForEach(Self.methods + (Self.methods.contains(method) ? [] : [method]), id: \.self) { Text($0) } }
                    TextField("https://", text: $url, axis: .vertical).keyboardType(.URL)
                } footer: { if let result { Text(result).foregroundStyle(failed ? Theme.danger : Theme.success) } }
                Section(L("標頭")) { TextEditor(text: $head).frame(minHeight: 90).accessibilityLabel(L("標頭")) }
                Section(L("內容")) { TextEditor(text: $content).frame(minHeight: 120).accessibilityLabel(L("內容")) }
            }
            .font(.footnote.monospaced()).textInputAutocapitalization(.never).autocorrectionDisabled()
            .navigationTitle(L("發送請求")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("關閉")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { if busy { ProgressView() } else { Button(L("發送"), action: send) } }
            }
        }
    }
    private func send() {
        (busy, result) = (true, nil)
        Task {
            defer { busy = false }
            do {
                let status = try await Draft(method: method, url: url, headers: headers(head), body: content.isEmpty ? nil : content).send()
                (failed, result) = (false, L("伺服器回應 \(status)。抓包開啟時，可以在列表看到內容。"))
            } catch { (failed, result) = (true, error.localizedDescription) }
        }
    }
}

// MARK: Decryption

struct DecryptView: View {
    @Environment(Session.self) private var session
    @Environment(Store.self) private var store
    @Environment(\.openURL) private var openURL
    @State private var draft = Mitm()
    @State private var hosts = ""
    @State private var busy = false

    var body: some View {
        Form {
            Section {
                Toggle(L("HTTPS 解密"), isOn: $draft.on)
            } footer: { Text(L("抓包、模組和腳本都靠它讀取內容。銀行等 App 會檢查證書，解密時可能連不上，請只解密需要的網站。")) }
            Section {
                step(1, L("先連接 VPN，再按下面的按鈕，在 Safari 允許下載描述檔。"))
                step(2, L("打開「設定」→「一般」→「VPN 與裝置管理」，安裝剛下載的證書。"))
                step(3, L("到「設定」→「一般」→「關於本機」→「憑證信任設定」，打開它的開關。"))
                Button(L("下載證書"), systemImage: "arrow.down.circle") {
                    Task { do { openURL(try await store.api.certificate()) } catch { store.problem = error.localizedDescription } }
                }.disabled(!store.isOnline || session.isDemo)
            } header: { Text(L("證書")) } footer: { Text(L("證書是這部手機自己產生的，私鑰不會離開手機。不再使用時，建議到「VPN 與裝置管理」移除它。")) }
            Section {
                Picker(L("範圍"), selection: $draft.all) { Text(L("只解密這些網站")).tag(false); Text(L("全部 HTTPS")).tag(true) }
                TextEditor(text: $hosts).font(.footnote.monospaced()).frame(minHeight: 90)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL).accessibilityLabel(L("主機名"))
            } header: { Text(draft.all ? L("不解密的主機名") : L("要解密的主機名")) } footer: { Text(L("一行一個。example.com 只含它自己，*.example.com 包含子域名。模組需要的主機名會自動加入。")) }
            Section {
                Toggle(L("阻擋 QUIC"), isOn: $draft.blockQUIC)
            } footer: { Text(L("QUIC 無法解密，阻擋後 App 會改用可以解密的連線。")) }
        }
        .scrollContentBackground(.hidden).background(Theme.frame.ignoresSafeArea())
        .navigationTitle(L("HTTPS 解密")).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { if busy { ProgressView() } else { Button(L("儲存")) { Task { await save() } }.disabled(next == (session.settings.mitm ?? .init())) } } }
        .onAppear { draft = session.settings.mitm ?? .init(); hosts = draft.hosts.joined(separator: "\n") }
    }
    private func step(_ number: Int, _ text: String) -> some View { Label { Text(text) } icon: { Image(systemName: "\(number).circle.fill").foregroundStyle(Theme.primary) } }
    private var next: Mitm {
        var next = draft
        next.hosts = hosts.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init)
        next.modules = session.settings.mitm?.modules ?? []
        return next
    }
    private func save() async { busy = true; var settings = session.settings; settings.mitm = next; _ = await session.setSettings(settings); busy = false }
}

// MARK: Modules

struct ModulesView: View {
    @Environment(Session.self) private var session
    @Environment(Store.self) private var store
    @State private var adding = false
    @State private var busy = false
    @State private var states: [ModuleState] = []

    private var modules: [Mitm.Module] { session.settings.mitm?.modules ?? [] }

    var body: some View {
        List {
            if session.settings.mitm?.on != true {
                Section { NavigationLink(value: MorePage.decrypt) { MorePage.decrypt.label } } footer: { Text(L("模組要開啟 HTTPS 解密才會生效。")) }
            }
            Section {
                ForEach(modules) { module in
                    NavigationLink { ModuleView(module: module) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(module.name).lineLimit(1)
                                Text(module.url.flatMap { URL(string: $0)?.host() } ?? L("本地模組")).font(.caption).foregroundStyle(Theme.secondary)
                                if let broken = states.first(where: { $0.name == module.name })?.resources.filter({ $0.error != nil }).count, broken > 0 {
                                    Text(L("\(broken) 個腳本下載失敗")).font(.caption).foregroundStyle(Theme.danger)
                                }
                            }
                            Spacer()
                            Toggle(module.name, isOn: Binding { module.on } set: { on in Task { await change { $0[$0.firstIndex { $0.id == module.id }!].on = on } } }).labelsHidden().disabled(busy)
                        }
                    }
                    .swipeActions { Button(L("刪除"), role: .destructive) { Task { await change { $0.removeAll { $0.id == module.id } } } } }
                }
                if modules.isEmpty { Text(L("還沒有模組")).foregroundStyle(Theme.secondary) }
            } footer: { Text(L("支援 Surge 模組、Loon 插件、Quantumult X 重寫和 Stash 覆寫。模組可以讀取和修改解密的內容，只加入你信任的來源。")) }
        }
        .scrollContentBackground(.hidden).background(Theme.frame.ignoresSafeArea())
        .navigationTitle(L("模組")).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if busy { ProgressView() }
                else if modules.contains(where: { $0.url != nil }) { Button { Task { await update() } } label: { Image(systemName: "arrow.clockwise") }.accessibilityLabel(L("更新全部")) }
                Button { adding = true } label: { Image(systemName: "plus") }.accessibilityLabel(L("新增模組"))
            }
        }
        .sheet(isPresented: $adding) { AddModule { module in await change { $0.append(module) } } }
        .task(id: session.settings.mitm) { if store.isOnline { states = (try? await store.api.moduleStates()) ?? [] } }
    }

    @discardableResult
    private func change(_ action: (inout [Mitm.Module]) -> Void) async -> Bool {
        busy = true
        defer { busy = false }
        var settings = session.settings, mitm = settings.mitm ?? .init()
        action(&mitm.modules)
        settings.mitm = mitm
        return await session.setSettings(settings)
    }
    private func update() async {
        busy = true
        var new: [UUID: String] = [:], failed: [String] = []
        for module in modules { if let url = module.url { do { new[module.id] = try await Mitm.Module.download(url) } catch { failed.append(module.name) } } }
        await change { list in for index in list.indices { if let text = new[list[index].id] { (list[index].text, list[index].updated) = (text, .now) } } }
        if !failed.isEmpty { store.problem = L("這些模組更新失敗：\(failed.joined(separator: ", "))") }
    }
}

extension Mitm.Module {
    static func download(_ text: String) async throws -> String {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil else { throw EngineError(message: L("網址格式不對")) }
        let (data, response) = try await URLSession(configuration: .ephemeral).data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 2 << 20, let text = String(data: data, encoding: .utf8) else { throw EngineError(message: L("下載失敗，請稍後再試")) }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("<!doctype") else { throw EngineError(message: L("這個網址是網頁，不是模組")) }
        return text
    }
    /// The name in the text, as Surge and Loon write it.
    static func name(in text: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("#!name") {
            if let value = line.split(separator: "=", maxSplits: 1).dropFirst().first { return value.trimmingCharacters(in: .whitespaces) }
        }
        return nil
    }
}

private struct AddModule: View {
    @Environment(\.dismiss) private var dismiss
    let add: (Mitm.Module) async -> Bool
    @State private var url = ""
    @State private var text = ""
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section(L("從網址")) { TextField("https://", text: $url, axis: .vertical).keyboardType(.URL) }
                Section {
                    TextEditor(text: $text).font(.footnote.monospaced()).frame(minHeight: 180).accessibilityLabel(L("模組內容"))
                } header: { Text(L("或貼上內容")) } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        if let error { Text(error).foregroundStyle(Theme.danger) }
                        Text(verbatim: "[URL Rewrite]\n^https://ads\\.example\\.com/ _ reject\n[MITM]\nhostname = ads.example.com").font(.caption.monospaced())
                    }
                }
            }
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .navigationTitle(L("新增模組")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("取消")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { if busy { ProgressView() } else { Button(L("新增")) { Task { await save() } }.disabled(url.isEmpty && text.isEmpty) } }
            }
        }
    }
    private func save() async {
        (busy, error) = (true, nil)
        defer { busy = false }
        do {
            let content = url.isEmpty ? text : try await Mitm.Module.download(url)
            let name = Mitm.Module.name(in: content) ?? (url.isEmpty ? nil : URL(string: url)?.deletingPathExtension().lastPathComponent.removingPercentEncoding) ?? L("本地模組")
            if await add(Mitm.Module(name: name, url: url.isEmpty ? nil : url.trimmingCharacters(in: .whitespacesAndNewlines), text: content)) { dismiss() }
        } catch { self.error = error.localizedDescription }
    }
}

private struct ModuleView: View {
    @Environment(Session.self) private var session
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var module: Mitm.Module
    @State private var info: ModuleInfo?
    @State private var problem: String?
    @State private var busy = false

    private var saved: Mitm.Module? { session.settings.mitm?.modules.first { $0.id == module.id } }

    var body: some View {
        Form {
            Section {
                TextField(L("名稱"), text: $module.name)
                if let text = info?.meta.desc { Text(text).font(.footnote).foregroundStyle(Theme.secondary) }
                if let author = info?.meta.author { LabeledContent(L("作者"), value: author) }
                if let url = module.url { Text(url).font(.caption.monospaced()).foregroundStyle(Theme.secondary).textSelection(.enabled) }
                LabeledContent(L("更新時間"), value: module.updated.formatted(date: .numeric, time: .shortened))
            } footer: { if !store.isOnline { Text(L("連接 VPN 後可以檢查模組和修改參數。")) } else if let problem { Text(problem).foregroundStyle(Theme.danger) } }
            if let list = info?.arguments, !list.isEmpty {
                Section(L("參數")) {
                    ForEach(list) { item in
                        let value = Binding { module.arguments[item.name] ?? item.default } set: { module.arguments[item.name] = $0 == item.default ? nil : $0 }
                        VStack(alignment: .leading) {
                            switch item.kind.type {
                            case "switch": Toggle(item.label ?? item.name, isOn: Binding { value.wrappedValue == "true" } set: { value.wrappedValue = $0 ? "true" : "false" })
                            case "select": Picker(item.label ?? item.name, selection: value) { ForEach(item.kind.options ?? [], id: \.self) { Text($0).tag($0) } }
                            default: LabeledContent(item.label ?? item.name) { TextField(item.default, text: value).multilineTextAlignment(.trailing) }
                            }
                            if let text = item.desc { Text(text).font(.caption).foregroundStyle(Theme.secondary) }
                        }
                    }
                }
            }
            if let info {
                let problems = info.issues.values.flatMap { $0 }.map(\.message)
                if !problems.isEmpty { Section(L("不能使用的部分")) { ForEach(Array(problems.enumerated()), id: \.offset) { Text($1).font(.footnote).foregroundStyle(Theme.warning) } } }
                if !info.ignored.isEmpty { Section(L("略過的行")) { ForEach(Array(info.ignored.prefix(50).enumerated()), id: \.offset) { Text("\($1.line): \($1.text)").font(.caption.monospaced()).lineLimit(2) } } }
            }
            Section(L("內容")) { TextEditor(text: $module.text).font(.caption.monospaced()).frame(minHeight: 220).textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityLabel(L("模組內容")) }
        }
        .scrollContentBackground(.hidden).background(Theme.frame.ignoresSafeArea())
        .navigationTitle(module.name).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { if busy { ProgressView() } else { Button(L("儲存")) { Task { await save() } }.disabled(saved == nil || saved == module || module.name.isEmpty) } } }
        .task(id: module.text) {
            guard store.isOnline else { return }
            try? await Task.sleep(for: .milliseconds(400))
            if Task.isCancelled { return }
            do { info = try await store.api.read(module: module); problem = nil } catch { problem = error.localizedDescription }
        }
    }
    private func save() async {
        busy = true
        defer { busy = false }
        var settings = session.settings
        guard let index = settings.mitm?.modules.firstIndex(where: { $0.id == module.id }) else { return }
        settings.mitm?.modules[index] = module
        if await session.setSettings(settings) { dismiss() }
    }
}

// MARK: DNS

struct DNSLogView: View {
    @Environment(Store.self) private var store
    @State private var entries: [DNSEntry] = []
    @State private var search = ""
    @State private var paused = false

    var body: some View {
        let shown = entries.filter { search.isEmpty || $0.domain.localizedCaseInsensitiveContains(search) || $0.answers.contains { $0.contains(search) } }
        List {
            if !store.isOnline { Text(L("先到概覽連接 VPN。")).foregroundStyle(Theme.secondary) }
            else if shown.isEmpty { Text(entries.isEmpty ? L("等待 DNS 查詢…") : L("沒有符合的記錄")).foregroundStyle(Theme.secondary) }
            ForEach(shown) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(entry.domain).font(.subheadline.weight(.medium)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(entry.cached == true ? L("快取") : "\(entry.delay) ms").font(.caption.monospacedDigit()).foregroundStyle(Theme.secondary)
                    }
                    HStack(spacing: 6) {
                        Tag(text: entry.type, color: Theme.primary)
                        if let code = entry.rcode, code != "NOERROR", !code.isEmpty { Tag(text: code, color: Theme.warning) }
                        Text(entry.error ?? entry.answers.joined(separator: ", ")).font(.caption.monospaced()).foregroundStyle(entry.error == nil ? Theme.secondary : Theme.danger).lineLimit(3)
                    }
                    if let upstream = entry.upstream, !upstream.isEmpty { Text(upstream).font(.caption2.monospaced()).foregroundStyle(Theme.secondary).lineLimit(1) }
                }
                .contextMenu {
                    Button(L("複製域名"), systemImage: "doc.on.doc") { copy(entry.domain) }
                    if !entry.answers.isEmpty { Button(L("複製結果"), systemImage: "doc.on.doc") { copy(entry.answers.joined(separator: "\n")) } }
                }
            }
        }
        .scrollContentBackground(.hidden).background(Theme.frame.ignoresSafeArea())
        .navigationTitle(L("DNS 記錄")).navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: L("搜尋域名或結果")).autocorrectionDisabled()
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { paused.toggle() } label: { Image(systemName: paused ? "play.fill" : "pause.fill") }.accessibilityLabel(paused ? L("繼續") : L("暫停"))
                Button { entries = [] } label: { Image(systemName: "trash") }.accessibilityLabel(L("清空"))
            }
        }
        .task(id: store.status) {
            while store.isOnline, !Task.isCancelled {
                do { for try await entry in store.api.queries() where !paused { entries.insert(entry, at: 0); if entries.count > 500 { entries.removeLast() } } } catch {}
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}
