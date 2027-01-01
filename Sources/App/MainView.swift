import SwiftUI

enum AppTab: String { case home, proxies, connections, rules, more }

struct MainView: View {
    @Environment(Store.self) private var store
    @State private var tab = AppTab(rawValue: UserDefaults.standard.string(forKey: "tab") ?? "") ?? .home

    var body: some View {
        TabView(selection: $tab) {
            HomeView(tab: $tab).tabItem { Label(L("概覽"), systemImage: "rectangle.3.group") }.tag(AppTab.home)
            ProxiesView().tabItem { Label(L("代理"), systemImage: "globe") }.tag(AppTab.proxies)
            ConnectionsView().tabItem { Label(L("連線"), systemImage: "point.3.connected.trianglepath.dotted") }.tag(AppTab.connections)
            RulesView().tabItem { Label(L("規則"), systemImage: "book") }.tag(AppTab.rules)
            MoreView().tabItem { Label(L("更多"), systemImage: "ellipsis") }.tag(AppTab.more)
        }
        .alert(L("操作沒有成功"), isPresented: Binding { store.problem != nil } set: { if !$0 { store.problem = nil } }) {
            Button(L("好")) {}
        } message: { Text(store.problem ?? "") }
    }
}

struct WelcomeView: View {
    @Environment(Session.self) private var session
    @State private var adding = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer()
            Image("Logo").resizable().scaledToFit().frame(width: 60, height: 60).foregroundStyle(Theme.primary)
                .padding(18)
                .background(LinearGradient(colors: [Theme.primary.opacity(0.2), Theme.upload.opacity(0.1)], startPoint: .topLeading, endPoint: .bottomTrailing), in: .rect(cornerRadius: 22))
                .accessibilityHidden(true)
            Text("Verge").font(.largeTitle.bold()).padding(.top, 24)
            Text(L("用 iPhone 控制電腦或路由器上的 Mihomo：看流量、換節點、測延遲。")).foregroundStyle(Theme.secondary).padding(.top, 6)
            Spacer()
            Button { adding = true } label: { Text(L("連接控制器")).font(.headline).foregroundStyle(Theme.onPrimary).frame(maxWidth: .infinity, minHeight: 50) }
                .background(Theme.primary, in: .rect(cornerRadius: 12))
            Button { session.startDemo() } label: { Text(L("先看看示範")).frame(maxWidth: .infinity, minHeight: 50) }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Theme.foreground)
        .background(Theme.background.ignoresSafeArea())
        .sheet(isPresented: $adding) { ServerForm(server: Server()) }
    }
}

struct ServerForm: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State var server: Server
    @State private var error: String?
    @State private var work: Task<Void, Never>?
    @State private var accepted = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("192.168.1.2:9097", text: $server.address)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityLabel(L("地址"))
                    SecureField(L("訪問密鑰（沒有就留空）"), text: $server.secret)
                    TextField(L("名稱（可不填）"), text: $server.name)
                } footer: {
                    if let error { Text(error).foregroundStyle(Theme.danger) }
                }
                if server.isExposed {
                    Section {
                        Toggle(L("我知道風險，仍要連接"), isOn: $accepted)
                    } footer: { Text(L("這是公網地址，而且沒有加密，密鑰可能在路上被看到。建議改用 HTTPS 或 Tailscale。")) }
                }
                Section(L("在電腦上的 Verge")) {
                    Text(L("1. 打開「設定 → 網絡 → 外部控制器」並啟用。"))
                    Text(L("2. 監聽地址改成 0.0.0.0:9097，並設定訪問密鑰。"))
                    Text(L("3. 在上面填電腦的區域網地址，例如 192.168.1.2:9097。"))
                }
                .font(.subheadline)
            }
            .navigationTitle(L("控制器")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("取消")) { work?.cancel(); dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if work != nil { ProgressView() } else {
                        Button(L("連接"), action: connect).disabled(server.address.isEmpty || (server.isExposed && !accepted))
                    }
                }
            }
            .onChange(of: server.address) { accepted = false }
        }
    }

    private func connect() {
        error = nil
        work = Task {
            defer { work = nil }
            do { try await session.add(server); dismiss() } catch is CancellationError {} catch { self.error = error.localizedDescription }
        }
    }
}
