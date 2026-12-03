import SwiftUI
import UIKit

struct RetryRow: View {
    let message: String
    let action: () async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(message, systemImage: "exclamationmark.circle")
            Button("Try Again") { Task { await action() } }.buttonStyle(.bordered)
        }
    }
}

/// A square, decorative thumbnail.
struct Thumbnail: View {
    let api: JesterAPI
    let path: String?
    var size: CGFloat = 56

    var body: some View {
        RemoteImage(api: api, path: path, contentMode: .fill)
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: 9))
            .accessibilityHidden(true)
    }
}

/// An image loaded through `JesterAPI.media` (thumb, display, original or
/// triage preview path). Size it with frame/aspectRatio at the call site.
struct RemoteImage: View {
    let api: JesterAPI
    let path: String?
    var contentMode: ContentMode = .fit
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Rectangle()
            .fill(.quaternary)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
                } else {
                    Image(systemName: failed ? "photo.badge.exclamationmark" : "photo")
                        .foregroundStyle(.secondary)
                }
            }
            .clipped()
            .task(id: path) {
                image = nil
                failed = false
                guard let path else { return }
                do {
                    let data = try await api.media(path)
                    try Task.checkCancellation()
                    image = UIImage(data: data)
                    failed = image == nil
                } catch {
                    if !Task.isCancelled { failed = true }
                }
            }
    }
}
