import SwiftUI

/// Reads the HTTPS traffic of chosen sites with verge-tap, which runs inside the extension.
struct CaptureView: View {
    @Environment(Session.self) private var session
    @Environment(Store.self) private var store
    @AppStorage("captureHosts") private var hosts = ""
    @AppStorage("captureAll") private var all = false
    @AppStorage("captureQUIC") private var blockQUIC = true
    @State private var status: CaptureStatus?
    @State private var flows: [Flow] = []
    @State private var pending: [Pending] = []
    @State private var search = ""
    @State private var busy = false
    @State private var showSetup = false
    @State private var composing: Draft?
    @State private var stopped: Pending?

    private var client: CaptureClient? { status.flatMap { status in status.api.flatMap { api in status.token.map { CaptureClient(api: api, token: $0) } } } }
    private var running: Bool { status?.running == true }
    private var list: [String] { hosts.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init) }

    var body: some View {
        let shown = flows.filter { search.isEmpty || $0.url.localizedCaseInsensitiveContains(search) || $0.method.localizedCaseInsensitiveContains(search) || "\($0.status)".hasPrefix(search) }
        List {
            if running {
                Section {
                    ForEach(pending) { item in
                        Button { stopped = item } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "pause.circle.fill").foregroundStyle(Theme.warning)
                                VStack(alignment: .leading) {
                                    Text(item.stage == "request" ? L("請求在斷點等待") : L("回應在斷點等待")).font(.subheadline.weight(.semibold))
                                    Text(item.url ?? "").font(.caption).foregroundStyle(Theme.secondary).lineLimit(1)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach(shown) { flow in
                        NavigationLink { if let client { FlowView(client: client, flow: flow) { composing = $0 } } } label: { FlowRow(flow: flow) }
                    }
                    if shown.isEmpty { Text(flows.isEmpty ? L("還沒有抓到請求。打開要看的網站或 App 試試。") : L("沒有符合的請求")).font(.subheadline).foregroundStyle(Theme.secondary) }
                }
            } else { setup }
        }
        .scrollContentBackground(.hidden).background(Theme.frame.ignoresSafeArea())
        .navigationTitle(L("抓包")).navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: L("搜尋網址、方法或狀態碼")).autocorrectionDisabled()
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if running {
                    Menu {
                        Button(L("安裝與信任證書"), systemImage: "checkmark.shield") { showSetup = true }
                        if let client {
                            NavigationLink { CaptureRulesView(client: client) } label: { Label(L("修改規則與斷點"), systemImage: "wand.and.stars") }
                            Button(L("發送請求"), systemImage: "paperplane") { composing = Draft(method: "GET", url: "https://") }
                            Button(L("清空記錄"), systemImage: "trash", role: .destructive) { Task { await act { try await client.clear(); flows = [] } } }
                        }
                    } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel(L("更多操作"))
                }
                if busy { ProgressView() }
                else if running { Button(L("停止"), action: stop) }
                else { Button(L("開始"), action: start).disabled(!store.isOnline || (!all && list.isEmpty)) }
            }
        }
        .task(id: store.status) { await follow() }
        .sheet(isPresented: $showSetup) { CertificateView(address: status?.certificate) }
        .sheet(item: $composing) { draft in if let client { ComposeRequest(client: client, draft: draft) } }
        .sheet(item: $stopped) { item in if let client { PendingView(client: client, item: item) } }
    }

    @ViewBuilder private var setup: some View {
        Section {
            Picker(L("範圍"), selection: $all) { Text(L("只抓這些網站")).tag(false); Text(L("全部 HTTPS")).tag(true) }
            TextEditor(text: $hosts).font(.footnote.monospaced()).frame(minHeight: 90)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL).accessibilityLabel(L("網站"))
        } header: { Text(all ? L("不抓的網站") : L("要抓的網站")) } footer: { Text(L("一行一個。example.com 只含它自己，*.example.com 包含子域名。")) }
        Section {
            Toggle(L("阻擋 QUIC"), isOn: $blockQUIC)
        } footer: { Text(L("QUIC 無法解密，阻擋後 App 會改用可以解密的連線。")) }
        Section {
            if !store.isOnline { Text(L("先到概覽連接 VPN。")) } else if store.config?.runMode != .rule { Text(L("抓包需要規則模式。")).foregroundStyle(Theme.warning) }
            Text(L("開始後要安裝並信任證書，只需一次。銀行等 App 會檢查證書，抓包時可能連不上。抓到的內容可能有密碼，只留在這部手機。"))
        }
        .font(.footnote).foregroundStyle(Theme.secondary)
    }

    private func act(_ action: () async throws -> Void) async { do { try await action() } catch is CancellationError {} catch { store.problem = error.localizedDescription } }

    private func start() {
        busy = true
        Task {
            await act {
                try await store.api.startCapture(CaptureOptions(all: all, hosts: list, blockQUIC: blockQUIC))
                status = try await store.api.capture()
                if !UserDefaults.standard.bool(forKey: "captureKnown") { showSetup = true; UserDefaults.standard.set(true, forKey: "captureKnown") }
            }
            busy = false
        }
    }
    private func stop() {
        busy = true
        Task { await act { try await store.api.stopCapture(); status = try await store.api.capture(); (flows, pending) = ([], []) }; busy = false }
    }

    private func follow() async {
        guard store.isOnline else { status = nil; return }
        while !Task.isCancelled {
            if !busy { status = try? await store.api.capture() }
            if let client, running {
                if let new = try? await client.flows(), new != flows { flows = new }
                if let new = try? await client.pending() { pending = new }
            }
            try? await Task.sleep(for: .seconds(1.5))
        }
    }
}

extension Draft: Identifiable { var id: String { (method ?? "") + (url ?? "") } }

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
                    if flow.isWebSocket { Tag(text: "WS") }
                    if flow.isSSE { Tag(text: "SSE") }
                    if flow.hits?.isEmpty == false { Tag(text: L("已修改"), color: Theme.warning) }
                    Text("\(bytes(flow.resSize).text) · \(flow.duration) ms").font(.caption2.monospacedDigit()).foregroundStyle(Theme.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct FlowView: View {
    @Environment(Store.self) private var store
    let client: CaptureClient
    let flow: Flow
    let edit: (Draft) -> Void
    @State private var showResponse = true
    @State private var detail: FlowDetail?
    @State private var bodies: [String: BodyPage] = [:]
    @State private var frames: [Frame] = []
    @State private var error: String?

    var body: some View {
        let headers = (showResponse ? detail?.responseHeaders : detail?.requestHeaders) ?? [:]
        let page = bodies[showResponse ? "response" : "request"]
        List {
            Section {
                Text(flow.url).font(.footnote.monospaced()).textSelection(.enabled)
                LabeledContent(L("狀態"), value: "\(flow.status) · \(flow.protocol) · \(flow.duration) ms")
                if let text = detail?.error, !text.isEmpty { Text(text).font(.footnote).foregroundStyle(Theme.danger) }
                ForEach(Array((flow.hits ?? []).enumerated()), id: \.offset) { _, hit in LabeledContent(hit.group, value: hit.action).font(.footnote) }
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
            if let page, !page.data.isEmpty {
                Section {
                    if page.encoding == "base64" { Text(L("這是二進位內容，不能顯示。")).foregroundStyle(Theme.secondary) }
                    else {
                        Text(pretty(page.data)).font(.caption.monospaced()).textSelection(.enabled)
                        Button(L("複製"), systemImage: "doc.on.doc") { copy(page.data) }
                    }
                } header: { Text(L("內容")) } footer: { if page.more || page.truncated { Text(L("內容太長，只顯示開頭。")) } }
            }
            if let events = detail?.events, !events.isEmpty, showResponse {
                Section("SSE") { ForEach(Array(events.prefix(200).enumerated()), id: \.offset) { _, event in Text(event.data).font(.caption.monospaced()).lineLimit(6).textSelection(.enabled) } }
            }
            if !frames.isEmpty {
                Section("WebSocket") {
                    ForEach(frames) { frame in
                        HStack(alignment: .top) {
                            Tag(text: frame.direction); Text(frame.preview).font(.caption.monospaced()).lineLimit(6).textSelection(.enabled); Spacer(minLength: 0)
                        }
                    }
                }
            }
            if let error { Text(error).font(.footnote).foregroundStyle(Theme.danger) }
        }
        .scrollContentBackground(.hidden).background(Theme.frame.ignoresSafeArea())
        .navigationTitle(flow.host).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Menu {
                Button(L("複製網址"), systemImage: "link") { copy(flow.url) }
                Button(L("複製為 cURL"), systemImage: "terminal") { Task { do { copy(try await client.curl(flow.id)) } catch { store.problem = error.localizedDescription } } }
                Button(L("編輯後重新發送"), systemImage: "paperplane") {
                    let body = bodies["request"]
                    edit(Draft(method: flow.method, url: flow.url, headers: detail?.requestHeaders?.filter { !["Host", "Content-Length", "Connection"].contains($0.key) },
                               body: body?.encoding == "utf-8" && body?.more == false ? body?.data : nil))
                }
            } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel(L("更多操作"))
        }
        .task {
            do {
                detail = try await client.detail(flow.id)
                if flow.isWebSocket { frames = try await client.frames(flow.id) }
            } catch { self.error = error.localizedDescription }
            for side in ["request", "response"] { bodies[side] = try? await client.body(flow.id, side) }
        }
    }

    private func pretty(_ text: String) -> String {
        guard let first = text.first(where: { !$0.isWhitespace }), "{[".contains(first), let value = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .withoutEscapingSlashes]) else { return text }
        return String(decoding: data, as: UTF8.self)
    }
}

private struct CertificateView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let address: String?
    var body: some View {
        NavigationStack {
            List {
                Section {
                    step(1, L("按下面的按鈕，在 Safari 允許下載描述檔。"))
                    step(2, L("打開「設定」→「一般」→「VPN 與裝置管理」，安裝 Verge Tap 證書。"))
                    step(3, L("到「設定」→「一般」→「關於本機」→「憑證信任設定」，打開它的開關。"))
                }
                Section {
                    Button(L("下載證書"), systemImage: "arrow.down.circle") { if let url = address.flatMap(URL.init) { openURL(url) } }.disabled(address == nil)
                } footer: { Text(L("證書是這部手機自己產生的，私鑰不會離開手機。不再抓包時，建議到「VPN 與裝置管理」移除它。")) }
            }
            .navigationTitle(L("安裝與信任證書")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("完成")) { dismiss() } } }
        }
    }
    private func step(_ number: Int, _ text: String) -> some View { Label { Text(text) } icon: { Image(systemName: "\(number).circle.fill").foregroundStyle(Theme.primary) } }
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
    @Environment(\.dismiss) private var dismiss
    let client: CaptureClient
    @State private var method: String
    @State private var url: String
    @State private var head: String
    @State private var content: String
    @State private var error: String?
    @State private var busy = false

    init(client: CaptureClient, draft: Draft) {
        self.client = client
        _method = State(initialValue: draft.method ?? "GET"); _url = State(initialValue: draft.url ?? "")
        _head = State(initialValue: lines(draft.headers)); _content = State(initialValue: draft.body ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(L("方法"), selection: $method) { ForEach(["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"] + (["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS"].contains(method) ? [] : [method]), id: \.self) { Text($0) } }
                    TextField("https://", text: $url, axis: .vertical).keyboardType(.URL)
                } footer: { if let error { Text(error).foregroundStyle(Theme.danger) } }
                Section(L("標頭")) { TextEditor(text: $head).frame(minHeight: 90).accessibilityLabel(L("標頭")) }
                Section(L("內容")) { TextEditor(text: $content).frame(minHeight: 120).accessibilityLabel(L("內容")) }
            }
            .font(.footnote.monospaced()).textInputAutocapitalization(.never).autocorrectionDisabled()
            .navigationTitle(L("發送請求")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("取消")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { if busy { ProgressView() } else { Button(L("發送"), action: send) } }
            }
        }
    }
    private func send() {
        (busy, error) = (true, nil)
        Task {
            defer { busy = false }
            do { _ = try await client.send(Draft(method: method, url: url, headers: headers(head), body: content.isEmpty ? nil : content)); dismiss() } catch { self.error = error.localizedDescription }
        }
    }
}

private struct PendingView: View {
    @Environment(\.dismiss) private var dismiss
    let client: CaptureClient
    let item: Pending
    @State private var url = ""
    @State private var status = ""
    @State private var head = ""
    @State private var content = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if item.stage == "request" { TextField("https://", text: $url, axis: .vertical) } else { TextField(L("狀態碼"), text: $status).keyboardType(.numberPad) }
                } footer: { if let error { Text(error).foregroundStyle(Theme.danger) } }
                Section(L("標頭")) { TextEditor(text: $head).frame(minHeight: 110).accessibilityLabel(L("標頭")) }
                Section(L("內容")) {
                    if item.bodyEditable { TextEditor(text: $content).frame(minHeight: 140).accessibilityLabel(L("內容")) } else { Text(L("這個內容不能修改，會照原樣傳送。")) }
                }
                Button(L("中止這個請求"), role: .destructive) { finish { try await client.abort(item.id) } }
            }
            .font(.footnote.monospaced()).textInputAutocapitalization(.never).autocorrectionDisabled()
            .navigationTitle(L("斷點")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("取消")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(L("放行")) { finish { try await client.resume(item.id, with: draft) } } }
            }
            .onAppear { (url, status, head, content) = (item.url ?? "", item.status.map(String.init) ?? "", lines(item.headers), item.body ?? "") }
        }
    }
    private var draft: Draft {
        let request = item.stage == "request"
        return Draft(method: request ? item.method : nil, url: request ? url : nil, headers: headers(head), body: item.bodyEditable ? content : nil, status: request ? nil : Int(status))
    }
    private func finish(_ action: @escaping () async throws -> Void) { Task { do { try await action(); dismiss() } catch { self.error = error.localizedDescription } } }
}

private struct CaptureRulesView: View {
    let client: CaptureClient
    @State private var rules = CaptureRules()
    @State private var saved: CaptureRules?
    @State private var error: String?
    @State private var value = ""

    var body: some View {
        Form {
            if let error { Text(error).font(.footnote).foregroundStyle(Theme.danger) }
            ForEach($rules.groups) { $group in
                Section {
                    Toggle(isOn: $group.enabled) { TextField(L("名稱"), text: $group.name) }
                    TextEditor(text: $group.source).font(.footnote.monospaced()).frame(minHeight: 100).accessibilityLabel(L("規則內容"))
                    Button(L("刪除"), role: .destructive) { rules.groups.removeAll { $0.id == group.id } }
                }
            }
            Section {
                Button(L("新增規則組"), systemImage: "plus") { rules.groups.append(.init(name: L("規則"))) }
            } footer: {
                Text(verbatim: "example.com/api resBody://(hello)\nexample.com resHeaders://{myHeaders}\nexample.com statusCode://503\nexample.com resDelay://2000\na.example.com https://b.example.com").font(.caption.monospaced())
            }
            Section {
                ForEach(rules.values.keys.sorted(), id: \.self) { key in
                    VStack(alignment: .leading) {
                        HStack { Text("{\(key)}").font(.footnote.weight(.semibold)); Spacer(); Button(L("刪除"), role: .destructive) { rules.values[key] = nil }.font(.footnote).buttonStyle(.borderless) }
                        TextEditor(text: Binding { rules.values[key] ?? "" } set: { rules.values[key] = $0 }).font(.footnote.monospaced()).frame(minHeight: 60).accessibilityLabel(key)
                    }
                }
                HStack {
                    TextField(L("新的變數名稱"), text: $value)
                    Button(L("新增")) { rules.values[value] = ""; value = "" }.disabled(value.isEmpty || rules.values[value] != nil)
                }
            } header: { Text(L("變數")) } footer: { Text(L("規則裡用 {名稱} 引用。")) }
            Section {
                ForEach($rules.breakpoints) { $item in
                    VStack {
                        Toggle(isOn: $item.enabled) { TextField("example.com/api", text: $item.pattern).font(.footnote.monospaced()) }
                        Picker(L("階段"), selection: $item.stage) { Text(L("請求")).tag("request"); Text(L("回應")).tag("response") }
                    }
                }
                .onDelete { rules.breakpoints.remove(atOffsets: $0) }
                Button(L("新增斷點"), systemImage: "plus") { rules.breakpoints.append(.init()) }
            } header: { Text(L("斷點")) } footer: { Text(L("符合的請求會停下來，等你在抓包頁修改或放行。左滑刪除。")) }
        }
        .textInputAutocapitalization(.never).autocorrectionDisabled()
        .scrollContentBackground(.hidden).background(Theme.frame.ignoresSafeArea())
        .navigationTitle(L("修改規則與斷點")).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("儲存")) { Task { await save() } }.disabled(saved == nil || saved == rules) } }
        .task { if saved == nil { do { rules = try await client.rules(); saved = rules } catch { self.error = error.localizedDescription } } }
    }
    private func save() async { do { try await client.set(rules); (saved, error) = (rules, nil) } catch { self.error = error.localizedDescription } }
}
