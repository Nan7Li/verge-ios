import SwiftUI

struct ConnectionsView: View {
    enum Order: String, CaseIterable {
        case newest, speed, traffic
        var title: String { switch self { case .newest: L("連線時間"); case .speed: L("實時速率"); case .traffic: L("累計流量") } }
    }

    @Environment(Store.self) private var store
    @State private var showClosed = false
    @State private var search = ""
    @State private var outbound: Outbound?
    @State private var detail: Connection?
    @State private var confirmAll = false
    @AppStorage("connectionOrder") private var order = Order.newest

    private var list: [Connection] {
        let all = (showClosed ? store.closed : store.connections).filter { (outbound == nil || $0.outbound == outbound) && $0.matches(search) }
        if showClosed { return all }
        return switch order {
        case .newest: all.sorted { ($0.start ?? "", $0.id) > ($1.start ?? "", $1.id) }
        case .speed: all.sorted { ($0.downRate + $0.upRate, $0.id) > ($1.downRate + $1.upRate, $1.id) }
        case .traffic: all.sorted { ($0.download + $0.upload, $0.id) > ($1.download + $1.upload, $1.id) }
        }
    }

    var body: some View {
        let list = list
        NavigationStack {
            List {
                Group {
                    VStack(spacing: 12) {
                        OfflineNotice()
                        Segments(items: [(false, L("活躍 \(store.connections.count)")), (true, L("已關閉 \(store.closed.count)"))], selection: showClosed) { showClosed = $0 }
                        summary
                    }
                    ForEach(list) { connection in
                        Button { detail = connection } label: { ConnectionRow(connection: connection) }
                            .buttonStyle(.plain)
                            .swipeActions { if !showClosed { Button(L("斷開"), role: .destructive) { Task { await store.close(connection) } } } }
                            .contextMenu {
                                Button(L("複製目標"), systemImage: "doc.on.doc") { copy(connection.target) }
                                if !showClosed { Button(L("斷開"), systemImage: "xmark", role: .destructive) { Task { await store.close(connection) } } }
                            }
                    }
                    if list.isEmpty {
                        ContentUnavailableView(showClosed ? L("沒有已關閉的連線") : L("沒有活躍的連線"), systemImage: "point.3.connected.trianglepath.dotted").listRowSeparator(.hidden)
                    }
                }
                .row()
            }
            .listStyle(.plain).scrollContentBackground(.hidden)
            .page(L("連線"))
            .searchable(text: $search, prompt: L("搜尋域名、IP、規則"))
            .autocorrectionDisabled()
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { store.connectionsPaused.toggle() } label: { Image(systemName: store.connectionsPaused ? "play.fill" : "pause") }
                        .accessibilityLabel(store.connectionsPaused ? L("繼續") : L("暫停"))
                    Menu {
                        Picker(L("排序"), selection: $order) { ForEach(Order.allCases, id: \.self) { Text($0.title) } }
                        Picker(L("出口"), selection: $outbound) {
                            Text(L("全部")).tag(Outbound?.none)
                            ForEach(Outbound.allCases, id: \.self) { Text($0.title).tag(Outbound?.some($0)) }
                        }
                        if showClosed { Button(L("清空記錄"), systemImage: "trash") { store.clearClosed() } }
                        else { Button(L("全部斷開"), systemImage: "xmark", role: .destructive) { confirmAll = true }.disabled(store.connections.isEmpty) }
                    } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel(L("更多操作"))
                }
            }
            .confirmationDialog(L("斷開全部 \(store.connections.count) 條連線？"), isPresented: $confirmAll, titleVisibility: .visible) {
                Button(L("全部斷開"), role: .destructive) { Task { await store.closeAll() } }
            } message: { Text(L("正在進行的下載和通話會中斷。")) }
            .sheet(item: $detail) { ConnectionDetail(shown: $0) }
        }
    }

    private var summary: some View {
        let all = store.connections
        return VStack(spacing: 10) {
            HStack {
                figure(L("下載"), rate(all.reduce(0) { $0 + $1.downRate }).text, Theme.download)
                figure(L("上傳"), rate(all.reduce(0) { $0 + $1.upRate }).text, Theme.upload)
                figure(L("累計"), store.total.map { bytes($0.up + $0.down).text } ?? "—", Theme.foreground)
            }
            Spectrum(parts: Outbound.allCases.map { kind in (Theme.color(kind), all.count { $0.outbound == kind }) }).frame(height: 6)
            HStack(spacing: 14) {
                ForEach(Outbound.allCases, id: \.self) { kind in
                    HStack(spacing: 5) {
                        Circle().fill(Theme.color(kind)).frame(width: 6, height: 6)
                        Text("\(kind.title) \(all.count { $0.outbound == kind })").monospacedDigit()
                    }
                }
                Spacer()
            }
            .font(.caption).foregroundStyle(Theme.secondary)
        }
    }

    private func figure(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(Theme.secondary)
            Text(value).font(.subheadline.monospaced().weight(.semibold)).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ConnectionRow: View {
    let connection: Connection
    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5).fill(Theme.color(connection.outbound)).frame(width: 3)
            VStack(alignment: .leading, spacing: 4) {
                Text(connection.target).font(.subheadline.weight(.medium)).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 6) {
                    Tag(text: (connection.metadata.network ?? "").uppercased())
                    Text([connection.process, connection.route.joined(separator: " → ")].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(Theme.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 4) {
                Text("↓ " + rate(connection.downRate).text).foregroundStyle(connection.downRate > 0 ? Theme.download : Theme.secondary)
                Text("↑ " + rate(connection.upRate).text).foregroundStyle(connection.upRate > 0 ? Theme.upload : Theme.secondary)
            }
            .font(.caption2.monospaced()).fixedSize()
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

private struct ConnectionDetail: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var pinning = false
    let shown: Connection

    var body: some View {
        // Keeps counting while the sheet is open.
        let live = store.connections.first { $0.id == shown.id }
        let connection = live ?? shown
        NavigationStack {
            List {
                Section {
                    line(L("目標"), connection.target)
                    line(L("目標 IP"), connection.metadata.destinationIP)
                    line(L("來源"), connection.source)
                    line(L("協議"), [connection.metadata.network?.uppercased(), connection.metadata.type].compactMap { $0 }.joined(separator: " · "))
                }
                Section(L("路由")) {
                    line(L("規則"), connection.ruleText)
                    line(L("鏈路"), connection.route.joined(separator: " → "))
                }
                Section(L("流量")) {
                    line(L("下載"), "\(bytes(connection.download).text) · \(rate(connection.downRate).text)")
                    line(L("上傳"), "\(bytes(connection.upload).text) · \(rate(connection.upRate).text)")
                    if let start = connection.startDate { line(L("開始時間"), start.formatted(date: .omitted, time: .standard)) }
                }
                if connection.host != "—" { Button(L("固定分流"), systemImage: "pin") { pinning = true } }
                if live != nil {
                    Button(L("斷開連線"), role: .destructive) { Task { await store.close(connection); dismiss() } }
                }
            }
            .sheet(isPresented: $pinning) { PinView(route: PinnedRoute(connection)) }
            .navigationTitle(L("連線詳情")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("完成")) { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder private func line(_ title: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            LabeledContent(title) { Text(value).font(.subheadline.monospaced()).textSelection(.enabled).multilineTextAlignment(.trailing) }
        }
    }
}
