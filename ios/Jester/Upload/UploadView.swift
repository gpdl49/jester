import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The Upload page: pick images from Photos or Files, review the proposed
/// crops, optionally keep them together as one hard set, and upload them one
/// at a time. Imported images open in the meme detail.
struct UploadView: View {
    let workspace: Workspace
    @State private var queue: UploadQueue

    init(workspace: Workspace) {
        self.workspace = workspace
        _queue = State(initialValue: UploadStore.queue(for: workspace))
    }

    /// Previews and tests supply their own queue.
    init(workspace: Workspace, queue: UploadQueue) {
        self.workspace = workspace
        _queue = State(initialValue: queue)
    }

    var body: some View {
        UploadQueueView(queue: queue)
    }
}

struct UploadQueueView: View {
    let queue: UploadQueue
    @Environment(\.openRoute) private var openRoute
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var picked: [PhotosPickerItem] = []
    @State private var notice: String?
    @State private var editMode = EditMode.inactive

    var body: some View {
        Group {
            if queue.items.isEmpty {
                empty
            } else {
                list
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if queue.canReorder {
                    EditButton()
                }
                addMenu
            }
        }
        .environment(\.editMode, $editMode)
        .photosPicker(isPresented: $showPhotos, selection: $picked, maxSelectionCount: max(1, queue.remainingCapacity),
                      selectionBehavior: .ordered, matching: .images, preferredItemEncoding: .current)
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): add(urls.map(UploadSources.file))
            case .failure(let error): notice = error.localizedDescription
            }
        }
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []
            add(items.map(UploadSources.photo))
        }
        .onChange(of: queue.canReorder) { _, canReorder in
            if !canReorder { editMode = .inactive }
        }
    }

    // MARK: Empty

    private var empty: some View {
        ContentUnavailableView {
            Label("Upload Images", systemImage: "square.and.arrow.up")
        } description: {
            Text("Choose up to \(queue.maxItems) images. JPEG, PNG, WebP and GIF upload unchanged; other formats and crops become JPEG. Each image can be up to 25 MB.")
        } actions: {
            Button("Choose Photos", systemImage: "photo.on.rectangle") { showPhotos = true }
                .buttonStyle(.borderedProminent)
            Button("Choose Files", systemImage: "folder") { showFiles = true }
                .buttonStyle(.bordered)
        }
    }

    private var addMenu: some View {
        Menu {
            Button("Photos", systemImage: "photo.on.rectangle") { showPhotos = true }
            Button("Files", systemImage: "folder") { showFiles = true }
        } label: {
            Label("Add Images", systemImage: "plus")
        }
        .disabled(!queue.canAdd)
    }

    // MARK: List

    private var list: some View {
        List {
            banners
            if queue.canGroup || queue.hardSetID != nil {
                groupSection
            }
            Section {
                ForEach(Array(queue.items.enumerated()), id: \.element.id) { index, item in
                    row(item, index: index)
                }
                .onMove { queue.move(fromOffsets: $0, toOffset: $1) }
            } header: {
                Text(summary)
            } footer: {
                if queue.isLoading {
                    Text("Preparing previews…")
                } else if queue.remainingCapacity == 0, queue.canAdd == false, !queue.isLocked {
                    Text("Upload up to \(queue.maxItems) images at a time.")
                }
            }
            if queue.isFinished {
                resultsSection
            }
        }
        .safeAreaInset(edge: .bottom) { bottomBar }
    }

    @ViewBuilder
    private var banners: some View {
        if queue.sessionEnded {
            Section {
                Label(JesterError.signedOut.localizedDescription, systemImage: "person.crop.circle.badge.exclamationmark")
                    .foregroundStyle(.red)
            }
        } else if queue.failedCount > 0, !queue.isUploading {
            Section {
                Label(queue.failedCount == 1 ? "1 image failed to upload. Check the message and retry it."
                      : "\(queue.failedCount) images failed to upload. Check the messages and retry them.",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            }
        }
        if let notice {
            Section {
                HStack {
                    Label(notice, systemImage: "info.circle")
                    Spacer()
                    Button("Dismiss", systemImage: "xmark") { self.notice = nil }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                }
            }
        }
    }

    private var groupSection: some View {
        Section {
            Toggle("Keep these images together", isOn: Binding(
                get: { queue.keepTogether || queue.hardSetID != nil }, set: { queue.keepTogether = $0 }))
                .disabled(!queue.canChangeGrouping)
        } footer: {
            if queue.isGrouped {
                Text(queue.canReorder
                     ? "Jester saves these panels in the order shown and lists them as one library entry. Drag or use Edit to reorder."
                     : "Jester saves these panels in the order shown and lists them as one library entry after every panel imports.")
            } else {
                Text("Use this for panels that belong to one screenshot.")
            }
        }
    }

    private func row(_ item: UploadItem, index: Int) -> some View {
        UploadItemRow(item: item, queue: queue, position: queue.isGrouped ? index : nil,
                      previewWidth: sizeClass == .regular ? 140 : 96) {
            rowActions(item)
        }
        .moveDisabled(!queue.canReorder)
        .deleteDisabled(true)
        .swipeActions {
            if canRemove(item) {
                Button("Remove", systemImage: "trash", role: .destructive) { queue.remove(item.id) }
            }
        }
        .accessibilityActions {
            if queue.canReorder, index > 0 {
                Button("Move Up") { queue.move(item.id, by: -1) }
            }
            if queue.canReorder, index < queue.items.count - 1 {
                Button("Move Down") { queue.move(item.id, by: 1) }
            }
        }
    }

    @ViewBuilder
    private func rowActions(_ item: UploadItem) -> some View {
        HStack(spacing: 12) {
            if item.isFailed {
                Button("Retry", systemImage: "arrow.clockwise") { queue.retry(item.id) }
                    .disabled(!queue.canUpload)
            }
            if let memeID = item.memeID, !queue.isGrouped {
                Button("Open", systemImage: "arrow.up.forward.square") { openRoute(.meme(memeID)) }
            }
            if item.isUnsupported, canRemove(item) {
                Button("Remove", systemImage: "trash", role: .destructive) { queue.remove(item.id) }
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func canRemove(_ item: UploadItem) -> Bool {
        !queue.isLocked && !item.isUploaded && item.status != .loading
    }

    private var summary: String {
        let count = queue.items.count
        let images = count == 1 ? "1 image" : "\(count) images"
        guard queue.uploadedCount > 0 else { return images }
        return "\(images) · \(queue.uploadedCount) uploaded"
    }

    // MARK: Results

    private var resultsSection: some View {
        Section("Results") {
            let imported = queue.importedMemeIDs.count
            let importing = queue.items.filter { $0.status == .importing }.count
            if queue.hardSetID != nil {
                if let cover = queue.hardSetCoverID, importing == 0 {
                    Button("Open Set", systemImage: "rectangle.stack") { openRoute(.meme(cover)) }
                } else {
                    Text("The set appears in the library when every panel has imported.")
                }
            } else {
                Text(importing == 0
                     ? (imported == 1 ? "1 image imported." : "\(imported) images imported.")
                     : "\(imported) imported, \(importing) still importing. They appear in the library when ready.")
            }
            Button("View Library", systemImage: "photo.on.rectangle") { openRoute(.page(.library)) }
        }
    }

    // MARK: Bottom bar

    @ViewBuilder
    private var bottomBar: some View {
        VStack(spacing: 8) {
            if queue.isUploading {
                HStack(spacing: 12) {
                    ProgressView()
                    Text(progressText).font(.subheadline)
                    Spacer()
                    Button("Cancel", role: .cancel) { queue.cancel() }
                        .buttonStyle(.bordered)
                }
            } else if queue.isFinished {
                Button {
                    queue.clearUploaded()
                } label: {
                    Text("Upload More").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            } else {
                HStack(spacing: 12) {
                    if !queue.isLocked, !queue.items.contains(where: \.isUploaded) {
                        Button("Clear", role: .destructive) { queue.reset() }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                            .disabled(queue.isLoading)
                    } else if queue.uploadedCount > 0, queue.hardSetID == nil {
                        Button("Clear Uploaded") { queue.clearUploaded() }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                    }
                    Button {
                        queue.upload()
                    } label: {
                        Text(uploadTitle).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!queue.canUpload)
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private var uploadTitle: String {
        let pending = queue.pendingCount
        if queue.failedCount > 0, queue.failedCount == pending { return pending == 1 ? "Retry Upload" : "Retry \(pending) Uploads" }
        if queue.isGrouped { return "Upload Set of \(queue.items.count)" }
        return pending == 1 ? "Upload 1 Image" : "Upload \(pending) Images"
    }

    private var progressText: String {
        let total = queue.items.filter { !$0.isUnsupported }.count
        if queue.items.allSatisfy({ $0.isUploaded || $0.isUnsupported || $0.isFailed }) {
            return "Waiting for Jester to import…"
        }
        return "Uploading \(min(queue.uploadedCount + 1, total)) of \(total)…"
    }

    // MARK: Adding

    private func add(_ sources: [(name: String?, load: UploadQueue.Loader)]) {
        guard !sources.isEmpty else { return }
        Task {
            let skipped = await queue.add(sources)
            if skipped > 0 {
                notice = skipped == 1 ? "1 image was not added. Upload up to \(queue.maxItems) at a time."
                    : "\(skipped) images were not added. Upload up to \(queue.maxItems) at a time."
            }
        }
    }
}

#if DEBUG
@MainActor
enum UploadPreview {
    static func queue(grouped: Bool = false, finished: Bool = false) -> UploadQueue {
        let queue = UploadStore.makeQueue(api: Fixture.workspace().api)
        let colors: [UIColor] = [.systemOrange, .systemTeal, .systemPurple]
        queue.seed(colors.enumerated().map { index, color in
            var item = UploadItem(name: "Screenshot \(index + 1).png")
            item.file = URL(fileURLWithPath: "/dev/null")
            item.original = UIGraphicsImageRenderer(size: CGSize(width: 90, height: 160)).image { context in
                color.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 90, height: 160))
                UIColor.white.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 90, height: 18))
            }
            if index == 0 {
                item.crop = CGRect(x: 0, y: 0.12, width: 1, height: 0.88)
                item.cropped = item.original
            }
            item.status = finished ? .imported(memeID: Fixture.memeID) : index == 2 ? .failed("Uploaded file does not match declared size or was not uploaded") : .pending
            return item
        })
        queue.keepTogether = grouped
        return queue
    }
}

#Preview("Empty") {
    NavigationStack {
        UploadView(workspace: Fixture.workspace(), queue: UploadStore.makeQueue(api: Fixture.workspace().api))
            .navigationTitle("Upload")
    }
}

#Preview("Review") {
    NavigationStack {
        UploadView(workspace: Fixture.workspace(), queue: UploadPreview.queue())
            .navigationTitle("Upload")
    }
}

#Preview("Hard set, dark") {
    NavigationStack {
        UploadView(workspace: Fixture.workspace(), queue: UploadPreview.queue(grouped: true))
            .navigationTitle("Upload")
    }
    .preferredColorScheme(.dark)
}

#Preview("Imported") {
    NavigationStack {
        UploadView(workspace: Fixture.workspace(), queue: UploadPreview.queue(finished: true))
            .navigationTitle("Upload")
    }
}
#endif
