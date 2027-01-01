import SwiftUI

enum AppTab: String { case home, proxies, profiles, connections, more }

struct MainView: View {
    @Environment(Session.self) private var session
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var session = session
        TabView(selection: $session.tab) {
            HomeView().tabItem { Label(L("概覽"), systemImage: "rectangle.3.group") }.tag(AppTab.home)
            ProxiesView().tabItem { Label(L("代理"), systemImage: "globe") }.tag(AppTab.proxies)
            ProfilesView().tabItem { Label(L("配置"), systemImage: "doc.text") }.tag(AppTab.profiles)
            ConnectionsView().tabItem { Label(L("連線"), systemImage: "point.3.connected.trianglepath.dotted") }.tag(AppTab.connections)
            MoreView().tabItem { Label(L("更多"), systemImage: "ellipsis") }.tag(AppTab.more)
        }
        .id(ObjectIdentifier(store))
        .alert(L("操作沒有成功"), isPresented: Binding { store.problem != nil } set: { if !$0 { store.problem = nil } }) {
            Button(L("好")) {}
        } message: { Text(store.problem ?? "") }
    }
}
