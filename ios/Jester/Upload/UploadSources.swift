import CoreTransferable
import Foundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Builds the Upload page's queue; `Workspace.uploadQueue` owns it.
@MainActor
enum UploadStore {
    /// The same as the hard-set maximum, so one selection can form a set.
    static let maxItems = 20

    static func queue(for workspace: Workspace) -> UploadQueue { workspace.uploadQueue }

    static func makeQueue(api: JesterAPI, pollInterval: Duration = .milliseconds(1500)) -> UploadQueue {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("JesterUpload", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        return UploadQueue(maxItems: maxItems, directory: directory, api: api,
                           pollImport: { try await api.uploadStatus($0) }, pollInterval: pollInterval)
    }
}

/// A photo-library image received as a file, keeping its original bytes.
struct PickedImageFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("JesterPicked", isDirectory: true)
            // The received file is deleted when this closure returns.
            return Self(url: try SharedImageLoader.copy(received.file, into: directory))
        }
    }
}

/// Loaders that copy picked images into the queue's directory.
enum UploadSources {
    static func photo(_ item: PhotosPickerItem) -> (name: String?, load: UploadQueue.Loader) {
        (name: nil, load: { directory in
            guard let picked = try await item.loadTransferable(type: PickedImageFile.self) else {
                throw ImageUploadError.unreadable
            }
            defer { try? FileManager.default.removeItem(at: picked.url) }
            return try SharedImageLoader.copy(picked.url, into: directory)
        })
    }

    static func file(_ url: URL) -> (name: String?, load: UploadQueue.Loader) {
        (name: url.lastPathComponent, load: { directory in
            try await Task.detached(priority: .userInitiated) {
                try SharedImageLoader.copy(url, into: directory)
            }.value
        })
    }
}
