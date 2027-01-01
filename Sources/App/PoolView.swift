import SwiftUI

/// Verge's node pool: nodes added by hand and the static ones of every profile.
struct PoolView: View {
    @Environment(Session.self) private var session
    @Environment(Library.self) private var library
    @State private var sources: [(profile: Profile, nodes: [PoolNode])] = []
    @State private var search = ""
    @State private var chosen: [PoolNode] = []
    @State private var adding = false
    @State private var composing = false

    var body: some View {
        List {
            Section {
                ForEach(shown(library.manualNodes), id: \.name) { node in
                    row(node).swipeActions { Button(L("刪除"), role: .destructive) { remove(node) } }
                }
                if library.manualNodes.isEmpty { Text(L("點右上角的加號，貼上節點連結")).font(.subheadline).foregroundStyle(Theme.secondary) }
            } header: { Text(L("手動節點")) }
            ForEach(sources, id: \.profile.id) { source in
                let nodes = shown(source.nodes)
                if !nodes.isEmpty { Section(source.profile.name) { ForEach(Array(nodes.enumerated()), id: \.offset) { _, node in row(node) } } }
            }
        }
        .scrollContentBackground(.hidden).background(Theme.frame.ignoresSafeArea())
        .navigationTitle(L("節點池")).navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: L("搜尋節點或協議")).autocorrectionDisabled()
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button { adding = true } label: { Image(systemName: "plus") }.accessibilityLabel(L("新增節點")) } }
        .safeAreaInset(edge: .bottom) {
            if !chosen.isEmpty {
                Button { composing = true } label: { Text(L("用 \(chosen.count) 個節點組合配置")).font(.headline).foregroundStyle(Theme.onPrimary).frame(maxWidth: .infinity, minHeight: 50) }
                    .background(Theme.primary, in: .rect(cornerRadius: 12)).padding(16).background(.bar)
            }
        }
        .task(id: library.profiles.map(\.updated)) { sources = await library.profileNodes() }
        .sheet(isPresented: $adding) { AddNodes() }
        .sheet(isPresented: $composing) {
            ComposeView(recipe: Recipe(items: chosen.map { .init(node: $0, name: $0.name) })) { chosen = [] }
        }
    }

    private func shown(_ nodes: [PoolNode]) -> [PoolNode] {
        search.isEmpty ? nodes : nodes.filter { node in [node.name, node.type, node.address].contains { $0.localizedCaseInsensitiveContains(search) } }
    }

    private func row(_ node: PoolNode) -> some View {
        let on = chosen.contains(node)
        return Button { if on { chosen.removeAll { $0 == node } } else { chosen.append(node) } } label: {
            HStack(spacing: 12) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? Theme.primary : Theme.secondary)
                NodeLabel(node: node)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }

    private func remove(_ node: PoolNode) {
        chosen.removeAll { $0 == node }
        Task { await session.change { try library.removeNode(node.name) } }
    }
}

private struct NodeLabel: View {
    let node: PoolNode
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(node.name).font(.subheadline.weight(.medium)).lineLimit(1)
            HStack(spacing: 6) {
                Tag(text: node.type)
                Text(node.address).font(.caption.monospaced()).foregroundStyle(Theme.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
    }
}

private struct AddNodes: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text).font(.footnote.monospaced()).frame(minHeight: 140)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityLabel(L("節點內容"))
                } footer: {
                    if let error { Text(error).foregroundStyle(Theme.danger) } else { Text(L("可以貼節點連結，一行一個，或 Mihomo 的節點 YAML。同名的節點會被取代。")) }
                }
            }
            .navigationTitle(L("新增節點")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("取消")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("新增")) {
                        busy = true
                        Task {
                            defer { busy = false }
                            do { try await library.addNodes(text); dismiss() } catch { self.error = error.localizedDescription }
                        }
                    }
                    .disabled(text.isEmpty || busy)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Names, relays and rules of a composed profile.
struct ComposeView: View {
    @Environment(Session.self) private var session
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State var recipe: Recipe
    var id: UUID?
    @State var name = ""
    var done: () -> Void = {}
    @State private var error: String?
    @State private var busy = false

    init(recipe: Recipe, id: UUID? = nil, name: String = "", done: @escaping () -> Void = {}) {
        _recipe = State(initialValue: recipe)
        _name = State(initialValue: name)
        (self.id, self.done) = (id, done)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(L("配置名稱"), text: $name)
                    Picker(L("規則"), selection: $recipe.rules) {
                        Text(L("中國大陸直連，其他走代理")).tag(Recipe.Rules.china)
                        Text(L("全部走代理")).tag(Recipe.Rules.all)
                    }
                } footer: { if let error { Text(error).foregroundStyle(Theme.danger) } }
                Section {
                    ForEach($recipe.items) { $item in
                        VStack(alignment: .leading, spacing: 8) {
                            TextField(item.node.name, text: $item.name).font(.subheadline.weight(.medium))
                            Text("\(item.node.type) · \(item.node.address)").font(.caption.monospaced()).foregroundStyle(Theme.secondary).lineLimit(1)
                            Picker(L("先經過"), selection: $item.dialer) {
                                Text(L("不經過其他節點")).tag(UUID?.none)
                                ForEach(recipe.items.filter { $0.id != item.id }) { Text($0.name.isEmpty ? $0.node.name : $0.name).tag(UUID?.some($0.id)) }
                            }
                            .font(.subheadline)
                        }
                    }
                    .onDelete { rows in
                        let gone = Set(rows.map { recipe.items[$0].id })
                        recipe.items.remove(atOffsets: rows)
                        for index in recipe.items.indices where recipe.items[index].dialer.map(gone.contains) == true { recipe.items[index].dialer = nil }
                    }
                } header: { Text(L("節點")) } footer: { Text(L("「先經過」會把兩個節點串起來：流量先到前面的節點，再從這個節點出去。")) }
            }
            .navigationTitle(L("組合配置")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("取消")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(L("儲存"), action: save).disabled(recipe.items.isEmpty || busy) }
            }
        }
    }

    private func save() {
        busy = true
        Task {
            defer { busy = false }
            do { try await library.compose(recipe, name: name, id: id) } catch { self.error = error.localizedDescription; return }
            done()
            dismiss()
            if library.needsApply { await session.apply() }
        }
    }
}
