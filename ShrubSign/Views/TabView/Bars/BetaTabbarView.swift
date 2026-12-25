import SwiftUI
import NimbleViews

// Beta layout. The native TabView gets Liquid Glass on iOS 26+.
struct BetaTabbarView: View {
    var body: some View {
        if #available(iOS 26, *) {
            _tabs.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            _tabs
        }
    }

    private var _tabs: some View {
        TabView {
            LibraryView()
                .tabItem { Label("Library", systemImage: "square.grid.2x2.fill") }
            SourcesView()
                .tabItem { Label("Sources", systemImage: "globe") }
            BetaToolsView()
                .tabItem { Label("Tools", systemImage: "wrench.and.screwdriver.fill") }
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape.fill") }
        }
    }
}

// Extra features live here so the main tabs stay simple.
private struct BetaToolsView: View {
    @State private var _selected: TabEnum?

    private let _tools: [TabEnum] = [.home, .catalog, .downloader, .files, .appstore, .certificates]

    var body: some View {
        NBNavigationView("Tools") {
            List(_tools, id: \.self) { tool in
                Button {
                    _selected = tool
                } label: {
                    Label(tool.title, systemImage: tool.icon)
                }
            }
        }
        .sheet(item: $_selected) { tool in
            TabEnum.view(for: tool)
        }
    }
}

extension TabEnum: Identifiable {
    var id: String { rawValue }
}
