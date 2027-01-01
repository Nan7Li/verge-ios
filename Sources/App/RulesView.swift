import SwiftUI

struct RulesView: View {
    @Environment(Store.self) private var store
    @State private var showSets = false
    @State private var search = ""
    @State private var outbound: Outbound?

    var body: some View {
        let rules = Array(store.rules.enumerated()).filter { _, rule in
            (outbound == nil || Outbound(target: rule.proxy) == outbound)
                && (search.isEmpty || [rule.type, rule.payload, rule.proxy].contains { $0.localizedCaseInsensitiveContains(search) })
        }
        let sets = store.providers.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
        Group {
            List {
                Group {
                    VStack(spacing: 12) {
                        OfflineNotice()
                        Segments(items: [(false, L("生效規則 \(store.rules.count)")), (true, L("規則集 \(store.providers.count)"))], selection: showSets) { showSets = $0 }
                        if !showSets { spectrum }
                    }
                    if showSets {
                        ForEach(sets) { set($0) }
                    } else {
                        ForEach(rules, id: \.offset) { index, rule in row(index, rule) }
                    }
                    if showSets ? sets.isEmpty : rules.isEmpty {
                        ContentUnavailableView(showSets ? L("沒有規則集") : L("沒有規則"), systemImage: "book").listRowSeparator(.hidden)
                    }
                }
                .row()
            }
            .listStyle(.plain).scrollContentBackground(.hidden)
            .refreshable { await store.refresh() }
            .page(L("規則"), large: false)
            .searchable(text: $search, prompt: L("搜尋規則或規則集"))
            .autocorrectionDisabled()
            .toolbar {
                if showSets {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(L("全部更新")) { Task { for item in sets where item.canUpdate { await store.update(item) } } }
                            .disabled(!store.updating.isEmpty || !store.isOnline)
                    }
                }
            }
        }
    }

    private var spectrum: some View {
        let counts = Dictionary(grouping: store.rules) { Outbound(target: $0.proxy) }.mapValues(\.count)
        return VStack(spacing: 10) {
            Spectrum(parts: Outbound.allCases.map { (Theme.color($0), counts[$0] ?? 0) }).frame(height: 8)
            HStack(spacing: 8) {
                ForEach(Outbound.allCases, id: \.self) { kind in
                    let on = outbound == kind
                    Button { outbound = on ? nil : kind } label: {
                        HStack(spacing: 5) {
                            Circle().fill(Theme.color(kind)).frame(width: 6, height: 6)
                            Text("\(kind.title) \(counts[kind] ?? 0)").monospacedDigit()
                        }
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(on ? Theme.selected : .clear, in: .capsule)
                        .overlay(Capsule().stroke(on ? Theme.selectedBorder : Theme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                }
                Spacer()
            }
        }
    }

    private func row(_ index: Int, _ rule: Rule) -> some View {
        HStack(spacing: 10) {
            Text(String(format: "#%03d", index + 1)).font(.caption2.monospaced()).foregroundStyle(Theme.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text(rule.payload.isEmpty ? L("其他所有連線") : rule.payload).font(.subheadline.monospaced()).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 6) {
                    Tag(text: rule.type)
                    if let hits = rule.extra?.hitCount, hits > 0 { Text(L("命中 \(hits)")).font(.caption2.monospacedDigit()).foregroundStyle(Theme.secondary) }
                }
            }
            Spacer(minLength: 0)
            Tag(text: rule.proxy, color: Theme.color(Outbound(target: rule.proxy)))
        }
        .opacity(rule.extra?.disabled == true ? 0.45 : 1)
        .contextMenu { Button(L("複製規則"), systemImage: "doc.on.doc") { copy([rule.type, rule.payload, rule.proxy].filter { !$0.isEmpty }.joined(separator: ",")) } }
    }

    private func set(_ item: RuleProvider) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name).font(.subheadline.weight(.medium)).lineLimit(1)
                Text([item.behavior, item.vehicleType, item.ruleCount.map { L("\($0) 條") }].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(Theme.secondary)
            }
            Spacer()
            if let date = item.updatedAt.flatMap(parseDate) { Text(date, format: .relative(presentation: .named)).font(.caption).foregroundStyle(Theme.secondary) }
            if store.updating.contains(item.name) { ProgressView().frame(width: 32) }
            else if item.canUpdate {
                Button { Task { await store.update(item) } } label: { Image(systemName: "arrow.clockwise").frame(width: 32, height: 32) }
                    .buttonStyle(.borderless).disabled(!store.isOnline).accessibilityLabel(L("更新 \(item.name)"))
            }
        }
    }
}

private extension RuleProvider {
    /// Inline sets are part of the configuration, there is nothing to download.
    var canUpdate: Bool { vehicleType != "Inline" }
}
