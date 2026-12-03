import SwiftUI

/// Placeholder. The Activity slice replaces this view (ios/SLICES.md).
struct ActivityView: View {
    let workspace: Workspace

    var body: some View {
        ContentUnavailableView(WorkspacePage.activity.title, systemImage: WorkspacePage.activity.icon,
                               description: Text("Coming soon."))
    }
}
