import SwiftUI

/// Placeholder. The Triage slice replaces this view (ios/SLICES.md).
struct TriageView: View {
    let workspace: Workspace

    var body: some View {
        ContentUnavailableView(WorkspacePage.triage.title, systemImage: WorkspacePage.triage.icon,
                               description: Text("Coming soon."))
    }
}
