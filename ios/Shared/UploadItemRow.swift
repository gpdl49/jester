import SwiftUI
import UIKit

/// One image in an `UploadQueue`: its preview (cropped unless kept
/// original), the crop switch, its panel position in a hard set and its status.
/// Used by the app's Upload page and the share extension.
struct UploadItemRow<Accessory: View>: View {
    let item: UploadItem
    let queue: UploadQueue
    /// Zero-based panel position, shown when the images form a hard set.
    var position: Int?
    var previewWidth: CGFloat = 96
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            preview
            VStack(alignment: .leading, spacing: 8) {
                if let position {
                    Text("Panel \(position + 1) of \(queue.items.count)")
                        .font(.subheadline.weight(.semibold))
                }
                if let name = item.name, !name.isEmpty {
                    Text(name).font(.subheadline).lineLimit(1).truncationMode(.middle)
                }
                Text(cropDescription)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if item.crop != nil {
                    Toggle("Keep original", isOn: Binding(
                        get: { item.keepOriginal },
                        set: { queue.setKeepOriginal(item.id, $0) }))
                        .disabled(!queue.canEdit(item))
                }
                UploadStatusLabel(status: item.status)
                accessory()
            }
        }
        .padding(.vertical, 4)
    }

    private var preview: some View {
        Group {
            if let preview = item.preview {
                Image(uiImage: preview)
                    .resizable()
                    .scaledToFit()
                    .accessibilityLabel(previewLabel)
            } else {
                Rectangle().fill(.quaternary)
                    .overlay {
                        if item.status == .loading { ProgressView() } else {
                            Image(systemName: "photo").foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityHidden(true)
            }
        }
        .frame(width: previewWidth, height: previewWidth * 4 / 3)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var previewLabel: String {
        let base = position.map { "Panel \($0 + 1) preview" } ?? "Image preview"
        return item.crop != nil && !item.keepOriginal ? "\(base), auto-cropped" : base
    }

    private var cropDescription: String {
        if item.status == .loading { return "Loading…" }
        if item.isUnsupported { return "Can't upload" }
        if item.animated { return "Animation, uploaded as is" }
        if item.crop == nil { return "No crop suggested" }
        return item.keepOriginal ? "Original framing" : "Auto-cropped"
    }
}

extension UploadItemRow where Accessory == EmptyView {
    init(item: UploadItem, queue: UploadQueue, position: Int? = nil, previewWidth: CGFloat = 96) {
        self.init(item: item, queue: queue, position: position, previewWidth: previewWidth) { EmptyView() }
    }
}

struct UploadStatusLabel: View {
    let status: UploadItemStatus

    var body: some View {
        switch status {
        case .loading, .pending:
            EmptyView()
        case .preparing:
            Label { Text("Preparing…") } icon: { ProgressView() }.font(.footnote)
        case .uploading:
            Label { Text("Uploading…") } icon: { ProgressView() }.font(.footnote)
        case .importing:
            Label("Uploaded, importing…", systemImage: "arrow.down.circle")
                .font(.footnote).foregroundStyle(.secondary)
        case .imported:
            Label("Imported", systemImage: "checkmark.circle.fill").font(.footnote).foregroundStyle(.green)
        case .unsupported(let text), .failed(let text):
            Label(text, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.red)
        }
    }
}
