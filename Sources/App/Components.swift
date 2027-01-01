import SwiftUI

struct Hairline: View {
    var vertical = false
    var body: some View { Theme.border.frame(width: vertical ? 1 : nil, height: vertical ? nil : 1) }
}

struct DelayPill: View {
    let delay: Delay
    var testing = false
    var body: some View {
        Group {
            if testing { ProgressView().controlSize(.mini) } else { Text(delay.text) }
        }
        .font(.caption.monospacedDigit().weight(.semibold))
        .foregroundStyle(Theme.text(delay.tier))
        .padding(.horizontal, 7).padding(.vertical, 3)
        .frame(minWidth: 36)
        .background(Theme.text(delay.tier).opacity(0.1), in: .rect(cornerRadius: 6))
    }
}

extension Delay {
    var text: String {
        switch self {
        case .untested: "—"
        case .failed: L("失敗")
        case .measured(let ms): "\(ms) ms"
        }
    }
}

extension Delay.Tier {
    var title: String {
        switch self {
        case .low: L("低於 200 ms")
        case .slow: "200–799 ms"
        case .high: L("800 ms 以上")
        case .failed: L("測速失敗")
        case .untested: L("未測速")
        }
    }
}

extension RunMode {
    var title: String { switch self { case .rule: L("規則"); case .global: L("全局"); case .direct: L("直連") } }
}

extension Outbound {
    var title: String { switch self { case .proxy: L("代理"); case .direct: L("直連"); case .reject: L("攔截") } }
}

struct Tag: View {
    let text: String
    var color = Theme.secondary
    var body: some View {
        Text(text).font(.caption2.weight(.medium)).foregroundStyle(color).lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.1), in: .rect(cornerRadius: 5))
    }
}

/// Verge's segmented control: a recessed track with one raised button.
struct Segments<Value: Hashable>: View {
    let items: [(Value, String)]
    let selection: Value?
    let choose: (Value) -> Void
    @Namespace private var space
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.0) { value, title in
                let on = value == selection
                Button { if !on { choose(value) } } label: {
                    Text(title).font(.subheadline.weight(on ? .semibold : .medium)).lineLimit(1).minimumScaleFactor(0.8)
                        .foregroundStyle(on ? Theme.primary : Theme.secondary)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: 7).fill(Theme.card)
                                    .stroke(Theme.selectedBorder, lineWidth: 1)
                                    .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                                    .matchedGeometryEffect(id: "on", in: space)
                            }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Theme.muted, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border, lineWidth: 1))
        .animation(still ? nil : .snappy(duration: 0.22), value: selection)
        .sensoryFeedback(.selection, trigger: selection)
    }
}

/// One bar split by share, with a small gap between the parts.
struct Spectrum: View {
    let parts: [(color: Color, count: Int)]
    var vertical = false
    var body: some View {
        GeometryReader { box in
            let shown = parts.filter { $0.count > 0 }
            let total = CGFloat(shown.reduce(0) { $0 + $1.count })
            let length = (vertical ? box.size.height : box.size.width) - CGFloat(max(0, shown.count - 1)) * 2
            let stack = vertical ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 2))
            stack {
                ForEach(shown.indices, id: \.self) { index in
                    let size = max(0, length * CGFloat(shown[index].count) / total)
                    shown[index].color.frame(width: vertical ? nil : size, height: vertical ? size : nil)
                }
            }
        }
        .background(Theme.muted)
        .clipShape(.capsule)
    }
}

/// What a page shows while the core cannot be reached.
struct OfflineNotice: View {
    @Environment(Store.self) private var store
    var body: some View {
        if case .offline(let reason) = store.status {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "bolt.horizontal.circle").foregroundStyle(Theme.danger)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("離線，正在重新連線")).font(.subheadline.weight(.semibold))
                    Text(reason).font(.caption).foregroundStyle(Theme.secondary)
                }
                Spacer()
                Button(L("重試")) { store.retry() }.font(.subheadline.weight(.medium))
            }
            .padding(12)
            .background(Theme.danger.opacity(0.08), in: .rect(cornerRadius: 10))
        }
    }
}

struct StatusPill: View {
    let status: Store.Status
    var body: some View {
        let (text, color): (String, Color) = switch status {
        case .stopped: (L("未連接"), Theme.secondary)
        case .running: (L("運行中"), Theme.success)
        case .connecting: (L("連線中"), Theme.warning)
        case .offline: (L("離線"), Theme.danger)
        }
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text)
        }
        .font(.caption.weight(.medium)).foregroundStyle(color).fixedSize()
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(color.opacity(0.1), in: .capsule)
        .overlay(Capsule().stroke(color.opacity(0.35), lineWidth: 1))
    }
}

extension View {
    /// The flat page surface every screen uses.
    func page(_ title: String, large: Bool = true) -> some View {
        background(Theme.background.ignoresSafeArea())
            .foregroundStyle(Theme.foreground)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(large ? .large : .inline)
    }
    func row() -> some View {
        listRowBackground(Theme.background).listRowSeparatorTint(Theme.border)
            .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20))
    }
}

func copy(_ text: String) { UIPasteboard.general.string = text }
