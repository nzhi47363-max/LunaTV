import SwiftUI

@main
struct LunaTVApp: App {
    @StateObject private var store = AppStore()

    init() {
        // 启动内置本地去广告 HLS 代理
        AdBlockProxy.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            TabView {
                DiscoverView()
                    .tabItem {
                        Label("发现", systemImage: "sparkles.tv")
                    }
                SearchView()
                    .tabItem {
                        Label("搜索", systemImage: "magnifyingglass")
                    }
                LibraryView()
                    .tabItem {
                        Label("片库", systemImage: "heart.text.square")
                    }
                SettingsView()
                    .tabItem {
                        Label("设置", systemImage: "gearshape")
                    }
            }
            .tint(.green)
            .environmentObject(store)
            #if os(macOS)
            .frame(minWidth: 920, minHeight: 620)
            #endif
        }
    }
}
