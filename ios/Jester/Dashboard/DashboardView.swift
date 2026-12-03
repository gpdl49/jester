import SwiftUI

/// Placeholder. The Dashboard slice replaces this view (ios/SLICES.md).
struct DashboardView: View {
    let workspace: Workspace

    var body: some View {
        ContentUnavailableView(WorkspacePage.dashboard.title, systemImage: WorkspacePage.dashboard.icon,
                               description: Text("Coming soon."))
    }
}
