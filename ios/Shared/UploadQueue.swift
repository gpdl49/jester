import CoreGraphics
import Foundation
import UIKit

/// Where one image is in the upload pipeline.
enum UploadItemStatus: Equatable, Sendable {
    /// Copying the original file and building previews.
    case loading
    /// Waiting to upload.
    case pending
    /// Decoding and, when cropped, re-encoding the full-resolution image.
    case preparing
    /// Creating the upload, sending the bytes to storage and completing it.
    case uploading
    /// Stored; Jester is importing it.
    case importing
    case imported(memeID: String?)
    /// Not an image Jester can read. Remove it to continue.
    case unsupported(String)
    /// Upload failed. Retry uploads it again.
    case failed(String)
}

/// One image staged for upload, with its original-bytes copy and previews.
struct UploadItem: Identifiable {
    let id: UUID
    var name: String?
    var file: URL?
    var original: UIImage?
    var cropped: UIImage?
    var crop: CGRect?
    var animated = false
    var keepOriginal = false
    var status = UploadItemStatus.loading
    var uploadID: String?

    init(id: UUID = UUID(), name: String? = nil) {
        self.id = id
        self.name = name
    }

    var preview: UIImage? { keepOriginal ? original : cropped ?? original }

    /// The crop that will be applied, if any.
    var effectiveCrop: CGRect? { keepOriginal ? nil : crop }

    /// Uploaded by the next run: waiting or failed.
    var isPending: Bool {
        switch status {
        case .pending, .failed: true
        default: false
        }
    }

    var isFailed: Bool {
        if case .failed = status { true } else { false }
    }

    var isUnsupported: Bool {
        if case .unsupported = status { true } else { false }
    }

    /// Stored in Jester (importing or imported).
    var isUploaded: Bool {
        switch status {
        case .importing, .imported: true
        default: false
        }
    }

    var memeID: String? {
        if case .imported(let id) = status { id } else { nil }
    }
}

/// The upload pipeline shared by the app's Upload page and the share
/// extension: copies originals, proposes crops, keeps an optional hard set in
/// order, and uploads one image at a time with per-item status. It never
/// retries an upload on its own.
@MainActor
@Observable
final class UploadQueue {
    /// Copies one image into the given directory and returns the copy.
    typealias Loader = @MainActor (URL) async throws -> URL
    typealias Analyzer = @Sendable (URL) throws -> SharedImageAnalysis
    typealias Encoder = @Sendable (URL, CGRect?) throws -> PreparedUpload
    /// Reads an upload's current state (`GET /api/uploads/{id}`).
    typealias ImportPoller = @Sendable (String) async throws -> Upload

    /// Panels in a hard set (contract: 2–20).
    static let hardSetLimit = 2...20

    let maxItems: Int
    let directory: URL
    var api: JesterAPI?
    private(set) var items: [UploadItem] = []
    /// Upload the images as one hard set in the order shown.
    /// Ignored once grouping can no longer change.
    var keepTogether: Bool {
        get { groupRequested }
        set { if canChangeGrouping { groupRequested = newValue } }
    }
    private var groupRequested = false
    /// Fixed once a hard set starts uploading so retries reuse the same slots.
    private(set) var hardSetID: UUID?
    private(set) var isUploading = false
    private(set) var isLoading = false
    /// The last run stopped because the Jester session ended.
    private(set) var sessionEnded = false

    private let analyze: Analyzer
    private let encode: Encoder
    private let pollImport: ImportPoller?
    private let pollInterval: Duration
    private let pollAttempts: Int
    private var task: Task<Void, Never>?

    init(
        maxItems: Int, directory: URL, api: JesterAPI? = nil,
        analyze: @escaping Analyzer = { try SharedImageAnalysis.analyze($0) },
        encode: @escaping Encoder = { try UploadEncoder.prepare(contentsOf: $0, crop: $1) },
        pollImport: ImportPoller? = nil, pollInterval: Duration = .milliseconds(1500), pollAttempts: Int = 60
    ) {
        self.maxItems = maxItems
        self.directory = directory
        self.api = api
        self.analyze = analyze
        self.encode = encode
        self.pollImport = pollImport
        self.pollInterval = pollInterval
        self.pollAttempts = pollAttempts
    }

    // MARK: State

    var remainingCapacity: Int { max(0, maxItems - items.count) }
    var pendingCount: Int { items.filter(\.isPending).count }
    var uploadedCount: Int { items.filter(\.isUploaded).count }
    var failedCount: Int { items.filter(\.isFailed).count }
    var importedMemeIDs: [String] { items.compactMap(\.memeID) }

    /// Every item can join a hard set: loaded, readable and within 2–20.
    var canGroup: Bool {
        Self.hardSetLimit.contains(items.count)
            && items.allSatisfy { $0.file != nil && $0.preview != nil && !$0.isUnsupported && $0.status != .loading }
    }

    /// The next upload forms a hard set.
    var isGrouped: Bool { hardSetID != nil || (keepTogether && canGroup) }

    /// The list is fixed while uploading and once a hard set has started.
    var isLocked: Bool { isUploading || hardSetID != nil }

    var canChangeGrouping: Bool { !isLocked && !items.contains(where: \.isUploaded) }
    var canReorder: Bool { keepTogether && canGroup && canChangeGrouping }
    var canAdd: Bool { !isLocked && !isLoading && remainingCapacity > 0 && !items.contains(where: \.isUploaded) }
    var canUpload: Bool { api != nil && !isUploading && !isLoading && items.contains(where: \.isPending) }

    /// Nothing left to do: every item is uploaded or unsupported.
    var isFinished: Bool {
        !isUploading && items.contains(where: \.isUploaded) && items.allSatisfy { $0.isUploaded || $0.isUnsupported }
    }

    /// The hard set's cover (position zero) once it has imported.
    var hardSetCoverID: String? {
        guard hardSetID != nil else { return nil }
        return items.first?.memeID
    }

    func canEdit(_ item: UploadItem) -> Bool {
        !isLocked && (item.status == .pending || item.isFailed)
    }

    // MARK: Editing

    /// Appends one item per loader, up to `maxItems`, then loads each in turn.
    /// Returns how many sources did not fit.
    @discardableResult
    func add(_ loaders: [(name: String?, load: Loader)]) async -> Int {
        guard canAdd else { return loaders.count }
        let accepted = Array(loaders.prefix(remainingCapacity))
        let added = accepted.map { UploadItem(name: $0.name) }
        items += added
        isLoading = true
        defer { isLoading = items.contains { $0.status == .loading } }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (item, source) in zip(added, accepted) {
            await load(item.id, source.load)
        }
        return loaders.count - accepted.count
    }

    private func load(_ id: UUID, _ loader: Loader) async {
        do {
            let file = try await loader(directory)
            update(id) { $0.file = file }
            let analyze = analyze
            let analysis = try await Task.detached(priority: .userInitiated) { try analyze(file) }.value
            update(id) { item in
                item.original = UIImage(cgImage: analysis.preview)
                item.animated = analysis.animated
                if let crop = analysis.crop {
                    let rect = AutoCrop.pixelRect(crop, width: analysis.preview.width, height: analysis.preview.height)
                    if let cropped = analysis.preview.cropping(to: rect) {
                        item.crop = crop
                        item.cropped = UIImage(cgImage: cropped)
                    }
                }
                item.status = .pending
            }
        } catch {
            update(id) { $0.status = .unsupported(ImageUploadError.unreadable.localizedDescription) }
        }
    }

    func setKeepOriginal(_ id: UUID, _ keep: Bool) {
        guard let item = items.first(where: { $0.id == id }), canEdit(item) else { return }
        update(id) { $0.keepOriginal = keep }
    }

    func remove(_ id: UUID) {
        guard !isLocked, let index = items.firstIndex(where: { $0.id == id }),
              !items[index].isUploaded, items[index].status != .loading else { return }
        if let file = items[index].file { try? FileManager.default.removeItem(at: file) }
        items.remove(at: index)
    }

    func move(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        guard canReorder else { return }
        items.move(fromOffsets: offsets, toOffset: destination)
    }

    /// Moves one panel up (negative) or down (positive) in a hard set.
    func move(_ id: UUID, by offset: Int) {
        guard canReorder, let index = items.firstIndex(where: { $0.id == id }),
              items.indices.contains(index + offset) else { return }
        items.swapAt(index, index + offset)
    }

    /// Removes uploaded items, or everything once a hard set has finished.
    func clearUploaded() {
        guard !isUploading else { return }
        if hardSetID != nil {
            guard isFinished else { return }
            reset()
            return
        }
        for item in items where item.isUploaded {
            if let file = item.file { try? FileManager.default.removeItem(at: file) }
        }
        items.removeAll(where: \.isUploaded)
    }

    /// Cancels any upload and forgets every item and copied file.
    func reset() {
        task?.cancel()
        task = nil
        isUploading = false
        items = []
        hardSetID = nil
        groupRequested = false
        sessionEnded = false
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: Uploading

    /// Starts uploading the pending items (or only `ids`) in the background.
    func upload(only ids: Set<UUID>? = nil) {
        guard canUpload else { return }
        task = Task { await run(only: ids) }
    }

    func retry(_ id: UUID) {
        guard items.first(where: { $0.id == id })?.isFailed == true else { return }
        upload(only: [id])
    }

    /// Stops after the current request. The interrupted item returns to pending.
    func cancel() {
        task?.cancel()
    }

    /// Waits for the background run started by `upload`.
    func waitForUpload() async {
        await task?.value
    }

    /// Uploads pending items one at a time, which keeps the full-resolution
    /// decode within the share extension's memory limit, then waits for
    /// imports when a poller is configured.
    func run(only ids: Set<UUID>? = nil) async {
        guard canUpload, let api else { return }
        if hardSetID == nil, keepTogether, canGroup { hardSetID = UUID() }
        isUploading = true
        sessionEnded = false
        defer { isUploading = false }

        let selected = items.filter { $0.isPending && (ids?.contains($0.id) ?? true) }.map(\.id)
        for id in selected {
            guard !Task.isCancelled else { return }
            guard let index = items.firstIndex(where: { $0.id == id }), let file = items[index].file else { continue }
            let crop = items[index].effectiveCrop
            let slot = hardSetID.map { HardSetSlot(id: $0, count: items.count, position: index) }
            items[index].status = .preparing
            do {
                let encode = encode
                let prepared = try await Task.detached(priority: .userInitiated) { try encode(file, crop) }.value
                try Task.checkCancellation()
                update(id) { $0.status = .uploading }
                let upload = try await api.upload(data: prepared.data, contentType: prepared.contentType, hardSet: slot)
                apply(upload, to: id)
            } catch {
                if Self.isCancellation(error) {
                    update(id) { $0.status = .pending }
                    return
                }
                update(id) { $0.status = .failed(Self.message(for: error)) }
                if error as? JesterError == .signedOut {
                    sessionEnded = true
                    return
                }
            }
        }
        if let pollImport { await waitForImports(pollImport) }
    }

    private func waitForImports(_ poll: ImportPoller) async {
        for _ in 0..<pollAttempts {
            let importing = items.filter { $0.status == .importing }.compactMap { item in item.uploadID.map { (item.id, $0) } }
            guard !importing.isEmpty else { return }
            do { try await Task.sleep(for: pollInterval) } catch { return }
            for (id, uploadID) in importing {
                do {
                    let upload = try await poll(uploadID)
                    if upload.status == "imported" || upload.status == "failed" { apply(upload, to: id) }
                } catch JesterError.signedOut {
                    sessionEnded = true
                    return
                } catch {
                    if Task.isCancelled { return }
                    // A status read can fail transiently; keep waiting.
                }
            }
        }
    }

    private func apply(_ upload: Upload, to id: UUID) {
        update(id) { item in
            item.uploadID = upload.id
            switch upload.status {
            case "imported": item.status = .imported(memeID: upload.memeId)
            case "failed": item.status = .failed(upload.error ?? "Jester could not import this image.")
            default: item.status = .importing
            }
        }
    }

    private func update(_ id: UUID, _ change: (inout UploadItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
    }

    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let error = error as? URLError, error.code == .cancelled { return true }
        return false
    }

    /// The text shown for a failed item. Server rejections (409, 422) carry
    /// Jester's own message.
    static func message(for error: Error) -> String {
        switch error {
        case let error as JesterError: error.localizedDescription
        case let error as ImageUploadError: error.localizedDescription
        case is URLError: "Jester could not be reached. Check your connection and try again."
        default: JesterError.uploadFailed.localizedDescription
        }
    }

    #if DEBUG
    /// Seeds items for previews and tests.
    func seed(_ items: [UploadItem]) {
        self.items = items
    }
    #endif
}
