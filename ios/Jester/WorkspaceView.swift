import SwiftUI

/// The signed-in shell. iPhone: four tabs plus More. iPad: a sidebar, and for
/// list pages a detail column. Slices open other screens with
/// `@Environment(\.openRoute)` and never touch this file.
struct WorkspaceView: View {
    let workspace: Workspace
    var onSignOut: () -> Void = {}
    @Environment(\.horizontalSizeClass) private var size

    enum Tab: Hashable { case page(WorkspacePage), more }

    @State private var tab = Tab.page(.dashboard)
    @State private var paths: [Tab: [Route]] = [:]
    @State private var page = WorkspacePage.dashboard
    @State private var selection: Route?
    @State private var regularPath: [Route] = []
    @State private var detailPath: [Route] = []

    var body: some View {
        Group {
            if size == .regular { regular } else { compact }
        }
        .task { await workspace.loadViewer() }
    }

    // MARK: iPhone

    private var compact: some View {
        TabView(selection: $tab) {
            ForEach(WorkspacePage.primary) { page in
                stack(.page(page)) { PageView(workspace: workspace, page: page).navigationTitle(page.title) }
                    .tabItem { Label(page.title, systemImage: page.icon) }
                    .tag(Tab.page(page))
            }
            stack(.more) { moreList }
                .tabItem { Label("More", systemImage: "ellipsis.circle") }
                .tag(Tab.more)
        }
    }

    private func stack(_ tab: Tab, @ViewBuilder root: () -> some View) -> some View {
        let path = Binding(get: { paths[tab] ?? [] }, set: { paths[tab] = $0 })
        return NavigationStack(path: path) {
            root().navigationDestination(for: Route.self) { RouteView(workspace: workspace, route: $0) }
        }
        .environment(\.openRoute, OpenRouteAction { route in
            if let page = route.page, WorkspacePage.primary.contains(page) {
                route.applyFilter(to: workspace)
                self.tab = .page(page)
            } else {
                paths[tab, default: []].append(route)
            }
        })
    }

    private var moreList: some View {
        List {
            Section {
                ForEach(WorkspacePage.secondary) { page in
                    NavigationLink(value: Route.page(page)) { Label(page.title, systemImage: page.icon) }
                }
            }
            Section {
                viewerLabel
                signOutButton
            }
        }
        .navigationTitle("More")
    }

    // MARK: iPad

    @ViewBuilder
    private var regular: some View {
        if page.hasDetailColumn {
            NavigationSplitView {
                sidebar
            } content: {
                NavigationStack(path: $regularPath) { pageRoot }
                    .environment(\.openRoute, selectInDetail)
                    .environment(\.selectedRoute, selection)
            } detail: {
                NavigationStack(path: $detailPath) {
                    Group {
                        if let selection {
                            RouteView(workspace: workspace, route: selection)
                        } else {
                            ContentUnavailableView("Nothing Selected", systemImage: "sidebar.right")
                        }
                    }
                    .navigationDestination(for: Route.self) { RouteView(workspace: workspace, route: $0) }
                }
                .environment(\.openRoute, pushInDetail)
            }
        } else {
            NavigationSplitView {
                sidebar
            } detail: {
                NavigationStack(path: $regularPath) { pageRoot }
                    .environment(\.openRoute, pushInPage)
            }
        }
    }

    private var pageRoot: some View {
        PageView(workspace: workspace, page: page)
            .navigationTitle(page.title)
            .navigationDestination(for: Route.self) { RouteView(workspace: workspace, route: $0) }
    }

    private var sidebar: some View {
        List(selection: Binding(get: { page }, set: { if let next = $0 { show(next) } })) {
            ForEach(WorkspacePage.allCases) { page in
                Label(page.title, systemImage: page.icon).tag(page)
            }
        }
        .navigationTitle("Jester")
        .toolbar {
            ToolbarItem(placement: .bottomBar) { signOutButton }
        }
    }

    private func show(_ next: WorkspacePage) {
        guard next != page else { return }
        page = next
        selection = nil
        regularPath = []
        detailPath = []
    }

    private var selectInDetail: OpenRouteAction {
        OpenRouteAction { route in
            if let page = route.page { route.applyFilter(to: workspace); show(page) } else {
                selection = route
                detailPath = []
            }
        }
    }

    private var pushInDetail: OpenRouteAction {
        OpenRouteAction { route in
            if let page = route.page { route.applyFilter(to: workspace); show(page) } else { detailPath.append(route) }
        }
    }

    private var pushInPage: OpenRouteAction {
        OpenRouteAction { route in
            if let page = route.page { route.applyFilter(to: workspace); show(page) } else { regularPath.append(route) }
        }
    }

    // MARK: Account

    @ViewBuilder
    private var viewerLabel: some View {
        if let viewer = workspace.viewer {
            LabeledContent("Signed in as", value: viewer.username ?? viewer.email ?? viewer.sub)
        }
    }

    private var signOutButton: some View {
        Button("Sign Out", systemImage: "rectangle.portrait.and.arrow.right", action: onSignOut)
    }
}
