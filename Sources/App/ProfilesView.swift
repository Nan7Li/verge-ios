import SwiftUI
import UniformTypeIdentifiers

struct ProfilesView: View {
    @Environment(Session.self) private var session
    @Environment(Library.self) private var library
    @State private var adding = false
    @State private var removing: Profile?

    var body: some View {
        @Bindable var session = session
        NavigationStack {
            List {
                ForEach(library.profiles) { profile in
                    ProfileRow(profile: profile, selected: profile.id == library.selected?.id) { select(profile) }
                        .swipeActions {
                            Button(L("刪除"), role: .destructive) { removing = profile }.tint(Theme.danger)
                            if profile.url != nil { Button(L("更新")) { update(profile) }.tint(Theme.primary) }
                        }
                        .row()
                }
                if library.profiles.isEmpty {
                    ContentUnavailableView {
                        Label(L("還沒有配置"), systemImage: "doc.text")
                    } description: { Text(L("加入訂閱連結、節點連結或配置檔案，就可以連接。")) } actions: {
                        Button { adding = true } label: { Text(L("新增配置")).foregroundStyle(Theme.onPrimary) }.buttonStyle(.borderedProminent).tint(Theme.primary)
                    }
                    .row().listRowSeparator(.hidden)
                }
                NavigationLink { PoolView() } label: { Label(L("節點池"), systemImage: "square.stack.3d.up").badge(library.manualNodes.count) }.row()
                if !library.profiles.isEmpty {
                    NavigationLink { LayerView(title: L("全局覆寫"), profile: nil) } label: {
                        Label(L("全局覆寫"), systemImage: "slider.horizontal.3").badge(library.global.count)
                    }
                    .row()
                }
            }
            .listStyle(.plain).scrollContentBackground(.hidden)
            .refreshable { await updateAll() }
            .page(L("配置"))
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { Task { await updateAll() } } label: { Image(systemName: "arrow.clockwise") }
                        .disabled(library.profiles.allSatisfy { $0.url == nil } || !library.busy.isEmpty).accessibilityLabel(L("全部更新"))
                    Button { adding = true } label: { Image(systemName: "plus") }.accessibilityLabel(L("新增配置"))
                }
            }
            .sheet(isPresented: $adding) { AddProfile() }
            .sheet(item: $session.incoming) { AddProfile(name: $0.name, url: $0.url) }
            .confirmationDialog(L("刪除這個配置？"), isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, titleVisibility: .visible, presenting: removing) { profile in
                Button(L("刪除"), role: .destructive) { Task { await session.change { try library.remove(profile.id) } } }
            } message: { Text(L("「\($0.name)」的覆寫和腳本也會一起刪除。")) }
        }
    }

    private func select(_ profile: Profile) {
        guard profile.id != library.selected?.id else { return }
        Task { await session.change { try library.select(profile.id) } }
    }
    private func update(_ profile: Profile) { Task { await session.change { try await library.update(profile.id) } } }
    private func updateAll() async {
        for profile in library.profiles where profile.url != nil { await session.change { try await library.update(profile.id) } }
    }
}

private extension Layer {
    var count: Int { (overrideOn ? 1 : 0) + (scriptOn ? 1 : 0) }
}

private struct ProfileRow: View {
    @Environment(Library.self) private var library
    let profile: Profile
    let selected: Bool
    let select: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: select) {
                HStack(spacing: 12) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(selected ? Theme.primary : Theme.secondary)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text(profile.name).font(.body.weight(.semibold)).lineLimit(1)
                            if profile.recipe != nil { Tag(text: L("組合")) } else if profile.url == nil { Tag(text: L("本地")) }
                        }
                        Text(L("\(profile.nodes + profile.providers) 個節點來源 · \(profile.groups) 個代理組 · \(profile.rules) 條規則")).font(.caption).foregroundStyle(Theme.secondary)
                        if let usage = profile.usage, usage.total > 0 {
                            ProgressView(value: min(1, Double(usage.used) / Double(usage.total)))
                            HStack {
                                Text("\(bytes(usage.used).text) / \(bytes(usage.total).text)")
                                Spacer()
                                if let date = usage.expires { Text(L("\(date.formatted(date: .numeric, time: .omitted)) 到期")) }
                            }
                            .font(.caption2.monospacedDigit()).foregroundStyle(Theme.secondary)
                        }
                        Text(profile.updated, format: .relative(presentation: .named)).font(.caption2).foregroundStyle(Theme.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            if library.busy.contains(profile.id) { ProgressView() }
            NavigationLink { ProfileDetail(id: profile.id) } label: { EmptyView() }.frame(width: 24).accessibilityLabel(L("編輯"))
        }
    }
}

struct AddProfile: View {
    enum Kind: Hashable { case url, text }
    @Environment(Session.self) private var session
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State var name = ""
    @State var url = ""
    @State private var kind = Kind.url
    @State private var text = ""
    @State private var picking = false
    @State private var error: String?
    @State private var work: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Segments(items: [(.url, L("訂閱連結")), (.text, L("貼上內容"))], selection: kind) { kind = $0; error = nil }
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                Section {
                    if kind == .url {
                        TextField("https://", text: $url, axis: .vertical).lineLimit(1...4)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    } else {
                        TextEditor(text: $text).font(.footnote.monospaced()).frame(minHeight: 160)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .accessibilityLabel(L("配置內容"))
                        Button(L("從檔案讀取"), systemImage: "folder") { picking = true }
                    }
                    TextField(L("名稱（可不填）"), text: $name)
                } footer: {
                    if let error { Text(error).foregroundStyle(Theme.danger) }
                    else if kind == .text { Text(L("可以貼 Clash／Mihomo 配置，或 ss、vmess、vless、trojan、hysteria2、socks5 節點連結，一行一個。")) }
                    else if url.lowercased().hasPrefix("http://") { Text(L("這個連結沒有加密，同一網絡的人可能看到訂閱內容。")).foregroundStyle(Theme.warning) }
                }
            }
            .navigationTitle(L("新增配置")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("取消")) { work?.cancel(); dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if work != nil { ProgressView() } else { Button(L("新增"), action: add).disabled((kind == .url ? url : text).isEmpty) }
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.yaml, .text, .data]) { result in
                guard case .success(let file) = result else { return }
                let open = file.startAccessingSecurityScopedResource()
                defer { if open { file.stopAccessingSecurityScopedResource() } }
                do {
                    text = try String(contentsOf: file, encoding: .utf8)
                    if name.isEmpty { name = file.deletingPathExtension().lastPathComponent }
                } catch { self.error = L("讀不到這個檔案，它可能不是文字檔") }
            }
        }
    }

    private func add() {
        error = nil
        let (name, url, text, kind) = (name, url, text, kind)
        work = Task {
            defer { work = nil }
            do {
                let skipped = kind == .url ? try await library.add(name: name, url: url) : try await library.add(name: name, text: text)
                dismiss()
                if skipped > 0 { session.store.problem = L("配置已加入，但有 \(skipped) 個節點連結看不懂，已略過。") }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

private struct ProfileDetail: View {
    @Environment(Session.self) private var session
    @Environment(Library.self) private var library
    let id: UUID
    @State private var name = ""
    @State private var url = ""
    @State private var composing = false

    var body: some View {
        if let profile = library.profiles.first(where: { $0.id == id }) {
            Form {
                Section(L("名稱")) { TextField(L("名稱"), text: $name).onSubmit(save) }
                if profile.url != nil {
                    Section {
                        TextField("https://", text: $url, axis: .vertical).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button(L("立即更新"), systemImage: "arrow.clockwise") { save(); Task { await session.change { try await library.update(id) } } }.disabled(library.busy.contains(id))
                    } header: { Text(L("訂閱連結")) } footer: {
                        if let hours = profile.interval { Text(L("每 \(hours) 小時更新一次，在打開 App 時進行。")) }
                    }
                }
                Section {
                    if profile.recipe != nil { Button(L("修改組合"), systemImage: "square.stack.3d.up") { composing = true } }
                    NavigationLink(L("覆寫與腳本")) { LayerView(title: L("覆寫與腳本"), profile: id) }.badge(profile.layer.count)
                    NavigationLink(L("原始內容")) { SourceView(id: id) }
                    NavigationLink(L("最終配置")) { ResultView(id: id) }
                }
                Section {
                    ForEach(profile.pins, id: \.self) { Text($0).font(.footnote.monospaced()) }
                        .onDelete { rows in Task { await session.change { try library.change(id) { $0.pins.remove(atOffsets: rows) } } } }
                    if profile.pins.isEmpty { Text(L("沒有固定的分流")).foregroundStyle(Theme.secondary) }
                } header: { Text(L("固定分流")) } footer: { Text(L("在連線詳情裡可以把一個網站固定到指定出口，優先於其他規則。左滑刪除。")) }
            }
            .scrollContentBackground(.hidden).background(Theme.frame.ignoresSafeArea())
            .navigationTitle(profile.name).navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $composing, onDismiss: { name = library.profiles.first { $0.id == id }?.name ?? name }) {
                if let recipe = profile.recipe { ComposeView(recipe: recipe, id: id, name: profile.name) }
            }
            .onAppear { name = profile.name; url = profile.url ?? "" }
            .onDisappear(perform: save)
        }
    }

    private func save() {
        guard let now = library.profiles.first(where: { $0.id == id }) else { return }
        let (name, url) = (name.trimmingCharacters(in: .whitespaces), url.trimmingCharacters(in: .whitespacesAndNewlines))
        guard (!name.isEmpty && name != now.name) || (now.url != nil && !url.isEmpty && url != now.url) else { return }
        try? library.change(id) { if !name.isEmpty { $0.name = name }; if $0.url != nil, !url.isEmpty { $0.url = url } }
    }
}

/// Overrides in Verge's format and a script, for one profile or for all.
private struct LayerView: View {
    @Environment(Session.self) private var session
    @Environment(Library.self) private var library
    let title: String
    let profile: UUID?
    @State private var layer = Layer()
    @State private var loaded = false
    @State private var result: (good: Bool, text: String)?
    @State private var checking = false

    private var saved: Layer { profile.flatMap { id in library.profiles.first { $0.id == id }?.layer } ?? library.global }

    var body: some View {
        Form {
            Section {
                Toggle(L("啟用覆寫"), isOn: $layer.overrideOn)
                editor($layer.override, L("覆寫內容"))
            } header: { Text(L("覆寫（YAML）")) } footer: { Text(L("直接寫要改的欄位，或用桌面版 Verge 的 version: 1 步驟格式。prepend-rules 加在最前面，append-rules 加在 MATCH 之前。")) }
            Section {
                Toggle(L("啟用腳本"), isOn: $layer.scriptOn)
                editor($layer.script, L("腳本內容"))
            } header: { Text(L("腳本（JavaScript）")) } footer: { Text(verbatim: "function main(config, profileName, context) { return config }") }
            Section {
                Button(L("檢查")) { Task { await check() } }.disabled(checking || library.selected == nil)
                if let result { Text(result.text).font(.footnote.monospaced()).foregroundStyle(result.good ? Theme.success : Theme.danger).textSelection(.enabled) }
            }
        }
        .scrollContentBackground(.hidden).background(Theme.frame.ignoresSafeArea())
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("儲存")) { Task { await save() } }.disabled(layer == saved || checking) } }
        .onAppear { if !loaded { layer = saved; loaded = true } }
        .onChange(of: layer) { result = nil }
    }

    private func editor(_ text: Binding<String>, _ label: String) -> some View {
        TextEditor(text: text).font(.footnote.monospaced()).frame(minHeight: 140)
            .textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityLabel(label)
    }

    private func check() async {
        guard let id = profile ?? library.selected?.id else { return }
        checking = true
        defer { checking = false }
        do {
            let done = try await library.compile(id, layer: profile == nil ? nil : layer, global: profile == nil ? layer : nil)
            result = (true, ([L("可以使用：\(done.nodes) 個節點，\(done.groups) 個代理組，\(done.rules) 條規則")] + done.warnings + done.log).joined(separator: "\n"))
        } catch { result = (false, error.localizedDescription) }
    }

    private func save() async {
        // A layer that does not work is not saved, so the next connection cannot fail because of it.
        if library.selected != nil || profile != nil { await check(); guard result?.good == true else { return } }
        let layer = layer
        await session.change { if let profile { try library.change(profile) { $0.layer = layer } } else { try library.setGlobal(layer) } }
    }
}

private struct SourceView: View {
    @Environment(Session.self) private var session
    @Environment(Library.self) private var library
    let id: UUID
    @State private var text = ""
    @State private var saved = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let error { Text(error).font(.footnote).foregroundStyle(Theme.danger).padding(12) }
            TextEditor(text: $text).font(.caption.monospaced()).textInputAutocapitalization(.never).autocorrectionDisabled()
                .scrollContentBackground(.hidden).accessibilityLabel(L("原始內容"))
        }
        .page(L("原始內容"), large: false)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(L("儲存")) {
                    Task {
                        do { try await library.edit(id, source: text); saved = text; error = nil } catch { self.error = error.localizedDescription; return }
                        if library.needsApply { await session.apply() }
                    }
                }
                .disabled(text == saved)
            }
        }
        .onAppear { if saved.isEmpty { saved = (try? library.source(id)) ?? ""; text = saved } }
    }
}

private struct ResultView: View {
    @Environment(Session.self) private var session
    @Environment(Library.self) private var library
    let id: UUID
    @State private var text = ""
    @State private var error: String?

    var body: some View {
        ScrollView {
            Text(error ?? text).font(.caption.monospaced()).foregroundStyle(error == nil ? Theme.foreground : Theme.danger)
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }
        .overlay { if text.isEmpty, error == nil { ProgressView() } }
        .page(L("最終配置"), large: false)
        .toolbar { ShareLink(item: text).disabled(text.isEmpty) }
        .task { do { text = try await library.compile(id, keep: session.settings.keep).yaml } catch { self.error = error.localizedDescription } }
    }
}
