import SwiftUI

/// Placeholder. The MemeDetail slice replaces this view (ios/SLICES.md).
struct MemeDetailView: View {
    let workspace: Workspace
    let id: String

    var body: some View {
        ContentUnavailableView("Meme", systemImage: "photo", description: Text("Coming soon."))
    }
}
