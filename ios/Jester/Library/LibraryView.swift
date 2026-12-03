import SwiftUI

/// Placeholder. The Library slice replaces this view (ios/SLICES.md).
struct LibraryView: View {
    let workspace: Workspace

    var body: some View {
        ContentUnavailableView(WorkspacePage.library.title, systemImage: WorkspacePage.library.icon,
                               description: Text("Coming soon."))
    }
}
