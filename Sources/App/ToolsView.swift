import SwiftUI

/// Sends one site to a chosen exit, before all other rules.
struct PinView: View {
    @Environment(Session.self) private var session
    @Environment(Library.self) private var library
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State var route: PinnedRoute

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if route.kind != .address {
                        Picker(L("範圍"), selection: $route.kind) {
                            Text(L("只有這個域名")).tag(PinnedRoute.Kind.domain)
                            Text(L("包含子域名")).tag(PinnedRoute.Kind.suffix)
                        }
                    }
                    TextField(L("域名或 IP 段"), text: $route.value).font(.body.monospaced()).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Picker(L("出口"), selection: $route.target) {
                        ForEach(targets, id: \.self) { Text($0) }
                    }
                } footer: { Text(route.rule ?? L("內容不能用作規則")).font(.footnote.monospaced()) }
            }
            .navigationTitle(L("固定分流")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("取消")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(L("儲存"), action: save).disabled(route.rule == nil || library.selected == nil) }
            }
        }
        .presentationDetents([.medium])
    }

    private var targets: [String] {
        let names = store.snapshot.visibleGroups(mode: .rule).map(\.name) + ["DIRECT", "REJECT"]
        return names.contains(route.target) ? names : [route.target] + names
    }

    private func save() {
        guard let rule = route.rule, let id = library.selected?.id else { return }
        let subject = rule.split(separator: ",").prefix(2)
        dismiss()
        Task {
            await session.change {
                // A new choice for the same site replaces the old one.
                try library.change(id) { $0.pins = [rule] + $0.pins.filter { Array($0.split(separator: ",").prefix(2)) != Array(subject) } }
            }
        }
    }
}

struct ProbeView: View {
    @Environment(Store.self) private var store
    @State private var target = ""
    @State private var probe: RouteProbe?

    var body: some View {
        Form {
            Section {
                TextField(L("域名、網址或 IP"), text: $target).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().onSubmit(run)
                Button(L("探測"), action: run).disabled(target.trimmingCharacters(in: .whitespaces).isEmpty || store.rules.isEmpty)
            } footer: { if store.rules.isEmpty { Text(L("連接後才能讀到規則。")) } }
            if let probe {
                Section(L("結果")) {
                    if let rule = probe.rule, let index = probe.index {
                        LabeledContent(L("規則"), value: "#\(index + 1) \(rule.type) \(rule.payload)")
                        LabeledContent(L("出口"), value: store.snapshot.route(from: rule.proxy).joined(separator: " → "))
                    } else { Text(L("沒有規則符合")) }
                }
                if !probe.unknown.isEmpty {
                    Section {
                        ForEach(Array(probe.unknown.prefix(20).enumerated()), id: \.offset) { _, rule in LabeledContent("\(rule.type) \(rule.payload)", value: rule.proxy).font(.footnote) }
                    } header: { Text(L("可能更早符合")) } footer: { Text(L("這 \(probe.unknown.count) 條規則排在前面，但要由內核判斷，這裡不能確定。想看實際結果，打開網站後到「連線」查看。")) }
                }
            }
        }
        .scrollContentBackground(.hidden).background(Theme.frame.ignoresSafeArea())
        .navigationTitle(L("分流探測")).navigationBarTitleDisplayMode(.inline)
        .onChange(of: target) { probe = nil }
    }
    private func run() { probe = RouteProbe(rules: store.rules, target: target) }
}

struct DiagnosticsView: View {
    private enum Outcome { case good(String), bad(String) }
    @Environment(Session.self) private var session
    @Environment(Store.self) private var store
    @State private var results: [(name: String, outcome: Outcome)] = []
    @State private var running = false

    var body: some View {
        List {
            Section {
                ForEach(results, id: \.name) { item in
                    HStack(alignment: .top, spacing: 10) {
                        switch item.outcome {
                        case .good(let text): line(item.name, text, "checkmark.circle.fill", Theme.success)
                        case .bad(let text): line(item.name, text, "xmark.circle.fill", Theme.danger)
                        }
                    }
                }
                if running { ProgressView().frame(maxWidth: .infinity) }
            } footer: { Text(L("會查詢 www.apple.com 的 DNS、連接 gstatic.com 和 connect.rom.miui.com，並向 api.ipify.org 詢問目前的出口 IP。")) }
        }
        .scrollContentBackground(.hidden).background(Theme.frame.ignoresSafeArea())
        .navigationTitle(L("網絡診斷")).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(L("開始")) { Task { await run() } }.disabled(running) } }
    }

    private func line(_ name: String, _ text: String, _ icon: String, _ color: Color) -> some View {
        Label { VStack(alignment: .leading, spacing: 2) { Text(name); Text(text).font(.caption).foregroundStyle(Theme.secondary) } } icon: { Image(systemName: icon).foregroundStyle(color) }
    }

    private func run() async {
        running = true
        results = []
        defer { running = false }
        guard session.isOn else { return results = [(L("VPN"), .bad(L("沒有連接，請先到概覽頁連接。")))] }
        results.append((L("VPN"), .good(L("已連接"))))
        let api = store.api
        do { results.append((L("內核"), .good("Concord " + (try await api.version())))) } catch { return results.append((L("內核"), .bad(error.localizedDescription))) }
        do {
            let found = try await api.resolve("www.apple.com")
            results.append(("DNS", found.isEmpty ? .bad(L("沒有查到結果，DNS 伺服器可能連不上")) : .good(found.joined(separator: ", "))))
        } catch { results.append(("DNS", .bad(error.localizedDescription))) }
        let exit = store.snapshot.visibleGroups(mode: store.config?.runMode).first?.name
        for (title, name) in [(L("直連"), "DIRECT"), (L("代理"), exit)] {
            guard let name else { continue }
            let url = name == "DIRECT" ? "http://connect.rom.miui.com/generate_204" : store.testURL
            let delay = try? await api.delay(of: name, provider: nil, url: url, timeout: 8000)
            if case .measured(let ms)? = delay { results.append((title, .good("\(name) · \(ms) ms"))) } else { results.append((title, .bad(L("\(name) 連不上")))) }
        }
        if session.isDemo { return }
        var request = URLRequest(url: URL(string: "https://api.ipify.org")!)
        request.timeoutInterval = 10
        if let (data, _) = try? await URLSession(configuration: .ephemeral).data(for: request), data.count < 64 { results.append((L("出口 IP"), .good(String(decoding: data, as: UTF8.self)))) }
        else { results.append((L("出口 IP"), .bad(L("查不到")))) }
    }
}
