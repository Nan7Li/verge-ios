import SwiftUI

/// Shows who the two ways out look like, and opens well-known sites through one of them.
struct TestView: View {
    private struct Exit { var v4: String?; var v6: String?; var place: String?; var owner: String?; var edge: String? }
    private static let sites = [
        ("Cloudflare", "https://www.cloudflare.com/cdn-cgi/trace"), ("GitHub", "https://github.com"), ("Google", "https://www.google.com/generate_204"),
        ("YouTube", "https://www.youtube.com/generate_204"), ("Apple", "https://captive.apple.com/hotspot-detect.html"), ("ChatGPT", "https://chatgpt.com/favicon.ico"),
        ("Claude", "https://claude.ai/favicon.ico"), ("Meta", "https://www.meta.com"), ("Telegram", "https://web.telegram.org"),
        ("Netflix", "https://www.netflix.com/favicon.ico"), ("Bilibili", "https://www.bilibili.com/favicon.ico"),
    ]
    @Environment(Store.self) private var store
    @AppStorage("sites") private var custom = ""
    @State private var exit = "DIRECT"
    @State private var exits: [String: Exit] = [:]
    @State private var results: [String: Delay] = [:]
    @State private var waiting: Set<String> = []
    @State private var looking = false
    @State private var run = 0
    @State private var new = ""

    private var mine: [String] { custom.split(separator: "\n").map(String.init) }
    private var all: [(String, String)] { Self.sites + mine.map { (URL(string: $0)?.host() ?? $0, $0) } }

    var body: some View {
        List {
            Section {
                Picker(L("經過"), selection: $exit) {
                    ForEach(store.snapshot.visibleGroups(mode: .rule)) { Text($0.name).tag($0.name) }
                    Text("DIRECT").tag("DIRECT")
                }
            }
            card(L("直連"), "DIRECT")
            if exit != "DIRECT" { card(L("代理"), exit) }
            Section {
                ForEach(all, id: \.1) { name, url in
                    HStack { Text(name).lineLimit(1); Spacer(); DelayPill(delay: results[url] ?? .untested, testing: waiting.contains(url)) }
                        .swipeActions { if mine.contains(url) { Button(L("刪除"), role: .destructive) { custom = mine.filter { $0 != url }.joined(separator: "\n") } } }
                }
                HStack {
                    TextField(L("加入網站，例如 example.com"), text: $new).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().onSubmit(add)
                    Button(L("新增"), action: add).disabled(new.isEmpty)
                }
            } header: { Text(L("網站")) } footer: { Text(L("能連上不代表服務在該地區可用。出口資料來自 ipify.org、ipinfo.io 和 Cloudflare。")) }
        }
        .scrollContentBackground(.hidden).background(Theme.frame.ignoresSafeArea())
        .navigationTitle(L("網絡測試")).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(L("開始")) { run += 1 }.disabled(!waiting.isEmpty || looking || !store.isOnline) } }
        .onAppear { if exit == "DIRECT", let first = store.snapshot.visibleGroups(mode: .rule).first { exit = first.name } }
        .onChange(of: exit) { results = [:]; exits = exits.filter { $0.key == "DIRECT" } }
        .task(id: run) { if run > 0 { async let a: Void = test(); async let b: Void = look(); _ = await (a, b) } }
    }

    private func card(_ title: String, _ node: String) -> some View {
        Section(title) {
            let info = exits[node]
            LabeledContent("IPv4") { if looking, info == nil { ProgressView() } else { Text(info?.v4 ?? "—").monospaced().textSelection(.enabled) } }
            LabeledContent("IPv6") { Text(info?.v6 ?? "—").monospaced().lineLimit(1).minimumScaleFactor(0.6).textSelection(.enabled) }
            if let place = info?.place { LabeledContent(L("位置"), value: place) }
            if let owner = info?.owner { LabeledContent(L("網絡營運商"), value: owner) }
            if let edge = info?.edge { LabeledContent(L("Cloudflare 節點"), value: edge) }
        }
    }

    private func add() {
        var url = new.trimmingCharacters(in: .whitespaces)
        if !url.contains("://") { url = "https://" + url }
        guard let host = URL(string: url)?.host(), !host.isEmpty else { return }
        if !all.contains(where: { $0.1 == url }) { custom = (mine + [url]).joined(separator: "\n") }
        new = ""
    }

    private func look() async {
        looking = true
        defer { looking = false }
        exits = [:]
        let api = store.api
        await withTaskGroup(of: (String, Exit).self) { group in
            for node in Set(["DIRECT", exit]) {
                group.addTask {
                    async let v4 = try? api.fetch("https://api.ipify.org", via: node)
                    async let v6 = try? api.fetch("https://api6.ipify.org", via: node)
                    async let info = try? api.fetch("https://ipinfo.io/json", via: node)
                    async let trace = try? api.fetch("https://www.cloudflare.com/cdn-cgi/trace", via: node)
                    struct Info: Decodable { var ip: String?; var city: String?; var country: String?; var org: String? }
                    let found = await info.flatMap { try? JSONDecoder().decode(Info.self, from: Data($0.body.utf8)) }
                    let edge = await trace?.body.split(separator: "\n").first { $0.hasPrefix("colo=") }.map { String($0.dropFirst(5)) }
                    func address(_ reply: Fetched?) -> String? { reply.flatMap { $0.status == 200 && $0.body.count < 46 ? $0.body : nil } }
                    let place = [found?.country.flatMap { Locale.current.localizedString(forRegionCode: $0) }, found?.city].compactMap { $0 }.joined(separator: " · ")
                    return (node, Exit(v4: address(await v4), v6: address(await v6), place: place.isEmpty ? nil : place, owner: found?.org, edge: edge))
                }
            }
            for await (node, info) in group { exits[node] = info }
        }
    }

    private func test() async {
        results = [:]
        waiting = Set(all.map(\.1))
        defer { waiting = [] }
        let (api, exit) = (store.api, exit)
        await withTaskGroup(of: (String, Delay?).self) { group in
            for (_, url) in all { group.addTask { (url, try? await api.delay(of: exit, provider: nil, url: url, timeout: 8000)) } }
            for await (url, delay) in group {
                // The result belongs to another exit if the choice changed meanwhile.
                if exit == self.exit { results[url] = delay }
                waiting.remove(url)
            }
        }
    }
}
