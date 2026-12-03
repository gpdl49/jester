import SwiftUI

/// Every screen a slice can open from another one. Slices never construct
/// another slice's view directly; they call `@Environment(\.openRoute)`.
enum Route: Hashable, Sendable {
    case post(String)
    case meme(String)
    case page(WorkspacePage)
}

struct OpenRouteAction: Sendable {
    let action: @MainActor @Sendable (Route) -> Void
    @MainActor func callAsFunction(_ route: Route) { action(route) }
}

extension EnvironmentValues {
    @Entry var openRoute = OpenRouteAction { _ in }
}

/// The view for a pushed or selected route.
struct RouteView: View {
    let workspace: Workspace
    let route: Route

    var body: some View {
        switch route {
        case .post(let id): PostEditor(workspace: workspace, id: id).id(id)
        case .meme(let id): MemeDetailView(workspace: workspace, id: id).id(id)
        case .page(let page): PageView(workspace: workspace, page: page).navigationTitle(page.title)
        }
    }
}

extension EnvironmentValues {
    /// The route shown in the iPad detail column, for selection highlighting.
    @Entry var selectedRoute: Route? = nil
}
