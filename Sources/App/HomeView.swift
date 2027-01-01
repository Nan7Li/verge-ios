import SwiftUI

struct HomeView: View {
    @Environment(Store.self) private var store
    @Environment(Session.self) private var session
    @Environment(Library.self) private var library
    @State private var showTiers = false
    @State private var copied = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    OfflineNotice().padding(.horizontal, 20).padding(.bottom, 12)
                    connectPanel
                    Hairline()
                    numbers
                    Hairline()
                    HStack(spacing: 0) {
                        TrafficChart(history: store.history).padding(16)
                        Hairline(vertical: true)
                        healthRail
                    }
                    .frame(height: 270)
                    Hairline()
                    proxyPanel
                    Hairline()
                    corePanel
                    Hairline()
                    currentProxies
                }
            }
            .refreshable { await store.refresh() }
            .page(L("概覽"))
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Image("Logo").resizable().scaledToFit().frame(width: 22, height: 22).foregroundStyle(Theme.primary).accessibilityHidden(true) }
                ToolbarItem(placement: .topBarTrailing) { StatusPill(status: store.status) }
            }
            .sensoryFeedback(.success, trigger: copied)
            .sensoryFeedback(.impact, trigger: session.isOn)
        }
    }

    // MARK: Numbers

    private var numbers: some View {
        let group = store.snapshot.visibleGroups(mode: store.config?.runMode).first
        let leaf = group.map { store.snapshot.route(from: $0.name).last ?? $0.name }
        let delay = group.map { store.delay(of: $0.name) } ?? .untested
        return Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                number(L("上傳速率"), "arrow.up", store.traffic.map { rate($0.up) }, Theme.upload,
                       L("累計 \(store.total.map { bytes($0.up).text } ?? "—") · 峰值 \(rate(store.peak.up).text)"))
                Hairline(vertical: true)
                number(L("下載速率"), "arrow.down", store.traffic.map { rate($0.down) }, Theme.download,
                       L("累計 \(store.total.map { bytes($0.down).text } ?? "—") · 峰值 \(rate(store.peak.down).text)"))
            }
            Hairline()
            GridRow {
                number(L("主節點延遲"), nil, store.isOnline ? delay.parts : nil, Theme.text(delay.tier), leaf ?? "—")
                Hairline(vertical: true)
                Button { session.open(.connections) } label: {
                    number(L("活躍連線"), nil, store.isOnline ? ByteText(number: "\(store.connections.count)", unit: "") : nil, Theme.foreground,
                           L("記憶體 \(store.memory.map { bytes($0).text } ?? "—")"))
                }
                .buttonStyle(.plain)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func number(_ title: String, _ icon: String?, _ value: ByteText?, _ color: Color, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                if let icon { Image(systemName: icon).foregroundStyle(color) }
                Text(title)
            }
            .font(.footnote).foregroundStyle(Theme.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value?.number ?? "—").font(.system(size: 28, weight: .semibold, design: .monospaced))
                Text(value?.unit ?? "").font(.system(size: 15, weight: .semibold, design: .monospaced))
            }
            .foregroundStyle(value == nil ? Theme.secondary : color)
            Text(note).font(.caption.monospacedDigit()).foregroundStyle(Theme.secondary)
        }
        .lineLimit(1).minimumScaleFactor(0.7)
        .padding(.horizontal, 20).padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    // MARK: Health rail

    private var healthRail: some View {
        let names = store.allTestable
        let tiers = store.tiers(names)
        return VStack(spacing: 12) {
            Button { store.progress == nil ? store.test(names) : store.stopTesting() } label: {
                Image(systemName: store.progress == nil ? "bolt" : "stop.fill")
                    .frame(width: 32, height: 32)
                    .background(Theme.card, in: .rect(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.border, lineWidth: 1))
                    .frame(width: 44, height: 44).contentShape(.rect)
            }
            .disabled(names.isEmpty || !store.isOnline)
            .accessibilityLabel(store.progress == nil ? L("測速全部") : L("停止"))
            Button { showTiers = true } label: {
                Spectrum(parts: Delay.Tier.allCases.map { (Theme.bar($0), tiers[$0] ?? 0) }, vertical: true)
                    .frame(width: 9).frame(width: 44).contentShape(.rect)
            }
            .accessibilityLabel(L("節點延遲"))
            .popover(isPresented: $showTiers, arrowEdge: .trailing) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L("節點延遲")).font(.subheadline.weight(.semibold))
                    ForEach(Delay.Tier.allCases, id: \.self) { tier in
                        HStack(spacing: 8) {
                            Circle().fill(Theme.bar(tier)).frame(width: 8, height: 8)
                            Text(tier.title)
                            Spacer(minLength: 24)
                            Text("\(tiers[tier] ?? 0)").monospacedDigit().foregroundStyle(Theme.secondary)
                        }
                        .font(.footnote)
                    }
                }
                .padding(16).presentationCompactAdaptation(.popover)
            }
        }
        .buttonStyle(.plain)
        .padding(.vertical, 12).frame(width: 52)
    }

    // MARK: Panels

    private func panel<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.footnote).foregroundStyle(Theme.secondary)
            content()
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Verge's main switch, as large as a thumb.
    private var connectPanel: some View {
        let busy = session.isWorking || session.vpn.isBusy
        let empty = library.selected == nil && !session.isDemo
        return HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(session.isDemo ? L("示範") : library.selected?.name ?? L("還沒有選擇配置")).font(.title3.weight(.semibold)).lineLimit(1)
                Group {
                    if busy { Text(L("請稍候…")) }
                    else if let start = session.vpn.startedAt { Text(timerInterval: start...Date.distantFuture, countsDown: false).monospacedDigit() }
                    else if empty { Text(L("先加入訂閱或節點")) }
                    else { Text(session.isOn ? L("已連接") : L("未連接")) }
                }
                .font(.footnote).foregroundStyle(Theme.secondary)
            }
            Spacer()
            Button { Task { await session.toggle() } } label: {
                Group { if busy { ProgressView().tint(Theme.onPrimary) } else { Image(systemName: empty ? "plus" : "power").font(.title2.weight(.semibold)) } }
                    .frame(width: 60, height: 60)
                    .foregroundStyle(session.isOn || busy ? Theme.onPrimary : Theme.primary)
                    .background(session.isOn || busy ? Theme.primary : Theme.selected, in: .circle)
                    .overlay(Circle().stroke(Theme.selectedBorder, lineWidth: 1))
            }
            .buttonStyle(.plain).disabled(session.isWorking)
            .accessibilityLabel(session.isOn ? L("斷開") : empty ? L("新增配置") : L("連接"))
        }
        .padding(.horizontal, 20).padding(.vertical, 16)
    }

    private var proxyPanel: some View {
        panel(L("代理服務")) {
            Toggle(isOn: Binding { session.vpn.onDemand } set: { on in Task { await session.setOnDemand(on) } }) { Text(L("自動連接")).font(.body.weight(.semibold)) }
                .disabled(!session.vpn.isOn)
            Text(L("開啟後由系統保持 VPN 連接，斷線會自動重連。")).font(.caption).foregroundStyle(Theme.secondary)
            Toggle(isOn: Binding { (store.isOnline ? store.config?.ipv6 : session.settings.ipv6) ?? false } set: { on in Task { await session.set(.ipv6(on)) } }) { Text("IPv6").font(.body.weight(.semibold)) }
            Toggle(isOn: Binding { (store.isOnline ? store.config?.allowLan : session.settings.allowLan) ?? false } set: { on in Task { await session.set(.allowLan(on, port: session.settings.port ?? CoreSettings.lanPort)) } }) { Text(L("允許區域網連接")).font(.body.weight(.semibold)) }
            if store.isOnline, let port = store.config?.listenPort {
                HStack {
                    Text(L("監聽端口")).font(.body.weight(.semibold))
                    Spacer()
                    Button { copy("\(port)"); copied += 1 } label: {
                        HStack(spacing: 8) { Text(String(port)).monospaced(); Image(systemName: "square.on.square").font(.footnote) }
                    }
                    .buttonStyle(.plain).accessibilityHint(L("點一下複製"))
                }
                Text(L("同一網絡的任何設備都能用這個端口上網，只在信任的網絡開啟。")).font(.caption).foregroundStyle(Theme.secondary)
            }
        }
        .tint(Theme.primary)
    }

    private var corePanel: some View {
        panel(L("內核")) {
            HStack {
                Text(session.isDemo ? L("示範") : library.selected?.name ?? L("還沒有選擇配置")).font(.body.weight(.semibold)).lineLimit(1)
                Spacer()
                Text("Concord \(store.version)").font(.footnote.monospaced()).foregroundStyle(Theme.secondary)
            }
            HStack(spacing: 16) {
                Button(L("代理組 \(store.snapshot.visibleGroups(mode: .rule).count)")) { session.tab = .proxies }
                Button(L("規則 \(store.rules.count)")) { session.open(.rules) }
                Button(L("規則集 \(store.providers.count)")) { session.open(.sets) }
            }
            .font(.footnote).buttonStyle(.plain).foregroundStyle(Theme.secondary)
            ModePicker()
        }
    }

    private var currentProxies: some View {
        panel(L("目前代理")) {
            let groups = store.snapshot.visibleGroups(mode: store.config?.runMode).prefix(3)
            if groups.isEmpty { Text(L("沒有可用的代理組")).font(.subheadline).foregroundStyle(Theme.secondary) }
            ForEach(groups) { group in
                Button { session.tab = .proxies } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Circle().fill(Theme.bar(store.delay(of: group.name).tier)).frame(width: 6, height: 6)
                            Text(group.name)
                            Spacer()
                            Text(L("\(group.all?.count ?? 0) 個節點"))
                        }
                        .font(.footnote).foregroundStyle(Theme.secondary)
                        HStack {
                            Text(store.snapshot.route(from: group.name).last ?? "—").font(.subheadline.weight(.semibold))
                            Spacer()
                            DelayPill(delay: store.delay(of: group.name))
                        }
                    }
                    .lineLimit(1).padding(12)
                    .background(Theme.card, in: .rect(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private extension Delay {
    var parts: ByteText {
        if case .measured(let ms) = self { return ByteText(number: "\(ms)", unit: "ms") }
        return ByteText(number: text, unit: "")
    }
}

struct ModePicker: View {
    @Environment(Store.self) private var store
    @Environment(Session.self) private var session
    var body: some View {
        Segments(items: RunMode.allCases.map { ($0, $0.title) }, selection: store.isOnline ? store.config?.runMode : session.settings.mode) { mode in
            Task { await session.set(.mode(mode)) }
        }
    }
}

struct TrafficChart: View {
    let history: [Traffic]

    var body: some View {
        let scale = ChartScale(peak: history.map { max($0.up, $0.down) }.max() ?? 0)
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Text(scale.unit).foregroundStyle(Theme.secondary)
                Spacer()
                legend(L("上傳"), Theme.upload, dashed: true)
                legend(L("下載"), Theme.download, dashed: false)
            }
            .font(.caption)
            HStack(spacing: 8) {
                VStack(alignment: .trailing) {
                    ForEach(Array(scale.labels.reversed().enumerated()), id: \.offset) { index, label in
                        if index > 0 { Spacer(minLength: 0) }
                        Text(label).frame(height: 0)
                    }
                }
                .font(.caption2.monospacedDigit()).foregroundStyle(Theme.secondary)
                Canvas { context, size in draw(&context, size, scale) }
            }
            .padding(.vertical, 4)
            HStack {
                Text(L("較早")).padding(.leading, 28)
                Spacer()
                Text(L("現在"))
            }
            .font(.caption2).foregroundStyle(Theme.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("實時流量"))
        .accessibilityValue(history.last.map { L("上傳 \(rate($0.up).text)，下載 \(rate($0.down).text)") } ?? "—")
    }

    private func legend(_ title: String, _ color: Color, dashed: Bool) -> some View {
        HStack(spacing: 5) {
            Path { $0.move(to: CGPoint(x: 0, y: 1)); $0.addLine(to: CGPoint(x: 18, y: 1)) }
                .stroke(color, style: StrokeStyle(lineWidth: 2, dash: dashed ? [4, 3] : [])).frame(width: 18, height: 2)
            Text(title).foregroundStyle(color)
        }
    }

    private func draw(_ context: inout GraphicsContext, _ size: CGSize, _ scale: ChartScale) {
        for index in 0...ChartScale.steps {
            let y = size.height * CGFloat(index) / CGFloat(ChartScale.steps)
            let line = Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) }
            context.stroke(line, with: .color(Theme.border), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }
        for (values, color, dash) in [(history.map(\.down), Theme.download, [CGFloat]()), (history.map(\.up), Theme.upload, [6, 4])] {
            guard values.count > 1 else { continue }
            let step = size.width / CGFloat(Store.samples - 1)
            let left = size.width - step * CGFloat(values.count - 1)
            let heights = values.map { Double(size.height) * (1 - scale.height($0)) }
            let points = heights.enumerated().map { CGPoint(x: left + step * CGFloat($0.offset), y: $0.element) }
            let slope = slopes(heights)
            var curve = Path()
            curve.move(to: points[0])
            for index in 1..<points.count {
                let (a, b) = (points[index - 1], points[index])
                curve.addCurve(to: b, control1: CGPoint(x: a.x + step / 3, y: a.y + slope[index - 1] / 3), control2: CGPoint(x: b.x - step / 3, y: b.y - slope[index] / 3))
            }
            var area = curve
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: left, y: size.height))
            area.closeSubpath()
            context.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.26), color.opacity(0.02)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            context.stroke(curve, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: dash))
            let end = points[points.count - 1]
            context.fill(Path(ellipseIn: CGRect(x: end.x - 5, y: end.y - 5, width: 10, height: 10)), with: .color(color.opacity(0.3)))
            context.fill(Path(ellipseIn: CGRect(x: end.x - 2.5, y: end.y - 2.5, width: 5, height: 5)), with: .color(color))
        }
    }
}
