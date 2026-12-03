import SwiftUI

/// Placeholder. The Upload slice replaces this view (ios/SLICES.md).
struct UploadView: View {
    let workspace: Workspace

    var body: some View {
        ContentUnavailableView(WorkspacePage.upload.title, systemImage: WorkspacePage.upload.icon,
                               description: Text("Coming soon."))
    }
}
