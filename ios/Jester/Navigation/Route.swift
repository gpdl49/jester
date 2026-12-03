import SwiftUI

/// Every screen a slice can open from another one. Slices never construct
/// another slice's view directly; they call `@Environment(\.openRoute)`.
enum Route: Hashable, Sendable {
    case post(String)
    case meme(String)
    case page(WorkspacePage)
    /// The Library filtered to one status (web: `/memes?status=`).
    case library(MemeStatus)
    /// Activity with a preset filter or the Immich deletions tab (web: `/activity?action=`).
    case activity(ActivityRequest)

    /// The page a page-like route shows; nil for posts and memes.
    var page: WorkspacePage? {
        switch self {
        case .page(let page): page
        case .library: .library
        case .activity: .activity
        case .post, .meme: nil
        }
    }

    /// Records a filtered route's filter on the workspace for its page to apply.
    @MainActor func applyFilter(to workspace: Workspace) {
        switch self {
        case .library(let status): workspace.libraryRequest = status
        case .activity(let request): workspace.activityRequest = request
        case .post, .meme, .page: break
        }
    }
}

enum ActivityRequest: Hashable, Sendable {
    case filter(ActivityFilter)
    case deletions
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
        case .page, .library, .activity:
            let page = route.page ?? .dashboard
            PageView(workspace: workspace, page: page).navigationTitle(page.title)
                .onAppear { route.applyFilter(to: workspace) }
        }
    }
}

extension EnvironmentValues {
    /// The route shown in the iPad detail column, for selection highlighting.
    @Entry var selectedRoute: Route? = nil
}
