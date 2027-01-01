import SwiftUI

struct ProxiesView: View {
    enum Order: String, CaseIterable {
        case original, delay, name
        var title: String { switch self { case .original: L("原始順序"); case .delay: L("延遲"); case .name: L("名稱") } }
    }

    @Environment(Store.self) private var store
    @Environment(Session.self) private var session
    @State private var chosen: String?
    @State private var search = ""
    @State private var changed = 0
    @AppStorage("nodeOrder") private var order = Order.original
    @AppStorage("hideFailed") private var hideFailed = false

    var body: some View {
        let groups = store.snapshot.visibleGroups(mode: store.config?.runMode)
        let group = groups.first { $0.name == chosen } ?? groups.first
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 0, pinnedViews: .sectionHeaders) {
                    VStack(spacing: 12) { OfflineNotice(); ModePicker() }.padding(.horizontal, 20).padding(.vertical, 12)
                    if let group {
                        Section { nodes(group) } header: { rail(groups, group) }
                    } else if store.config?.runMode == .direct {
                        ContentUnavailableView {
                            Label(L("直連模式"), systemImage: "arrow.right")
                        } description: { Text(L("所有連線都不經過代理節點。")) } actions: {
                            Button(L("切換至規則模式")) { Task { await session.set(.mode(.rule)) } }
                        }
                    } else {
                        ContentUnavailableView(store.isOnline ? L("沒有代理組") : L("連接後才能看到節點"), systemImage: "globe")
                    }
                }
            }
            .refreshable { await store.refresh() }
            .page(L("代理"))
            .searchable(text: $search, prompt: L("搜尋節點或協議"))
            .autocorrectionDisabled()
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        Picker(L("排序"), selection: $order) { ForEach(Order.allCases, id: \.self) { Text($0.title) } }
                        Toggle(L("隱藏不可用"), isOn: $hideFailed)
                    } label: { Image(systemName: "line.3.horizontal.decrease") }
                        .accessibilityLabel(L("排序和篩選"))
                    Button { store.progress == nil ? store.test(store.allTestable) : store.stopTesting() } label: {
                        if let progress = store.progress { Text("\(progress.done)/\(progress.total)").monospacedDigit() } else { Image(systemName: "bolt") }
                    }
                    .disabled(!store.isOnline).accessibilityLabel(store.progress == nil ? L("測速全部") : L("停止"))
                }
            }
            .sensoryFeedback(.success, trigger: changed)
        }
    }

    private func rail(_ groups: [Proxy], _ group: Proxy) -> some View {
        VStack(spacing: 0) {
            ScrollViewReader { reader in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(groups) { item in
                            let on = item.name == group.name
                            Button { chosen = item.name } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name).font(.subheadline.weight(.semibold)).foregroundStyle(on ? Theme.primary : Theme.foreground)
                                    Text(item.now ?? item.kindTitle).font(.caption2).foregroundStyle(Theme.secondary)
                                }
                                .lineLimit(1).frame(minWidth: 70, maxWidth: 150, alignment: .leading)
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background(on ? Theme.selected : Theme.background, in: .rect(cornerRadius: 10))
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(on ? Theme.selectedBorder : Theme.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain).id(item.name).accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, 20).padding(.vertical, 10)
                }
                .onChange(of: chosen) { _, name in withAnimation { reader.scrollTo(name, anchor: .center) } }
            }
            Hairline()
        }
        .background(Theme.background)
    }

    private func nodes(_ group: Proxy) -> some View {
        let testable = store.snapshot.testable(in: group)
        let tiers = store.tiers(testable)
        let fastest = store.fastest(in: group)
        let names = visible(group)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(group.name).font(.headline).lineLimit(1)
                Tag(text: group.kindTitle)
                Spacer()
                if let fastest, group.type == "Selector" {
                    Button { pick(fastest, in: group) } label: { Label(L("選最快"), systemImage: "hare") }
                        .disabled(group.now == fastest)
                }
                Button { store.test(testable) } label: { Label(L("測速本組"), systemImage: "bolt") }
                    .labelStyle(.iconOnly).disabled(testable.isEmpty || store.progress != nil || !store.isOnline)
            }
            .font(.subheadline)
            Spectrum(parts: Delay.Tier.allCases.map { (Theme.bar($0), tiers[$0] ?? 0) }).frame(height: 6)
                .accessibilityLabel(L("本組延遲分佈"))
            if names.isEmpty { Text(L("沒有符合的節點")).font(.subheadline).foregroundStyle(Theme.secondary).padding(.vertical, 24).frame(maxWidth: .infinity) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
                ForEach(names, id: \.self) { node($0, group) }
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
    }

    private func visible(_ group: Proxy) -> [String] {
        var seen: Set<String> = []
        let names = (group.all ?? []).filter { name in
            guard seen.insert(name).inserted else { return false }
            if hideFailed, name != group.now, store.delay(of: name) == .failed { return false }
            return search.isEmpty || name.localizedCaseInsensitiveContains(search) || (store.snapshot.nodes[name]?.type.localizedCaseInsensitiveContains(search) ?? false)
        }
        return switch order {
        case .original: names
        case .name: names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        case .delay: names.enumerated().sorted { (store.delay(of: $0.element).order, $0.offset) < (store.delay(of: $1.element).order, $1.offset) }.map(\.element)
        }
    }

    private func pick(_ name: String, in group: Proxy) {
        Task { if await store.select(name, in: group.name) { changed += 1 } }
    }

    private func node(_ name: String, _ group: Proxy) -> some View {
        let info = store.snapshot.nodes[name]
        let on = group.now == name
        let canTest = info.map { !$0.isGroup && (!$0.isBuiltIn || $0.type == "Direct") } ?? false
        return Button { if !on, group.isSelectable { pick(name, in: group) } } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 4) {
                    Text(name).font(.subheadline.weight(.medium)).lineLimit(1)
                    Spacer(minLength: 0)
                    if on { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.primary).font(.footnote) }
                }
                HStack(spacing: 4) {
                    Text([info?.kindTitle ?? L("未知"), info?.udp == true ? "UDP" : nil].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption2).foregroundStyle(Theme.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                    DelayPill(delay: store.delay(of: name), testing: store.testing.contains(name))
                }
            }
            .padding(10).frame(maxWidth: .infinity, minHeight: 64)
            .background(on ? Theme.selected : Theme.card, in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(on ? Theme.selectedBorder : Theme.border, lineWidth: 1))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .contextMenu {
            if canTest { Button(L("測速"), systemImage: "bolt") { store.test([name]) }.disabled(store.progress != nil) }
            Button(L("複製名稱"), systemImage: "doc.on.doc") { copy(name) }
            if info?.isGroup == true { Text(store.snapshot.route(from: name).joined(separator: " → ")) }
        }
    }
}

extension Proxy {
    var kindTitle: String {
        switch type {
        case "Selector": L("手動")
        case "URLTest": L("自動")
        case "Fallback": L("故障轉移")
        case "LoadBalance": L("均衡")
        case "Relay": L("鏈式")
        default: type
        }
    }
}
