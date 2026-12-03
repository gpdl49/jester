import Foundation
import UIKit

/// Restore-only browser: the extension never starts interactive sign-in.
@MainActor
private struct UnavailableAuthBrowser: NativeAuthBrowser {
    func open(_ url: URL, callbackScheme: String) async throws -> URL { throw NativeAuthError.unavailable }
}

@MainActor
@Observable
final class ShareModel {
    enum Phase: Equatable {
        case loading, notConfigured, signedOut, denied, ready, uploading, done
        case failed(String)
    }

    enum Status: Equatable {
        case loading, ready, preparing, uploading, uploaded
        case unsupported(String)
        case failed(String)
    }

    struct Item: Identifiable {
        let id = UUID()
        var file: URL?
        var original: UIImage?
        var cropped: UIImage?
        var crop: CGRect?
        var animated = false
        var keepOriginal = false
        var status = Status.loading

        var preview: UIImage? { keepOriginal ? original : cropped ?? original }
        var isPending: Bool {
            switch status {
            case .ready, .failed: true
            default: false
            }
        }
    }

    static let maxItems = 10

    private(set) var phase = Phase.loading
    var items: [Item]
    private let providers: [NSItemProvider]
    private let directory: URL
    private let transport = URLSessionTransport(resourceTimeout: 300)
    var keepTogether = false
    private(set) var hardSetID: UUID?
    var canGroup: Bool { items.count > 1 && items.allSatisfy { $0.file != nil && $0.preview != nil } }
    private var api: JesterAPI?
    private var uploadTask: Task<Void, Never>?
    private let onFinish: @MainActor () -> Void
    private let onCancel: @MainActor () -> Void

    init(providers: [NSItemProvider], onFinish: @escaping @MainActor () -> Void,
         onCancel: @escaping @MainActor () -> Void) {
        self.providers = Array(providers.prefix(Self.maxItems))
        items = self.providers.map { _ in Item() }
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("JesterShare", isDirectory: true)
        self.onFinish = onFinish
        self.onCancel = onCancel
    }

    var canUpload: Bool { phase == .ready && items.contains(where: \.isPending) }
    var uploadedCount: Int { items.filter { $0.status == .uploaded }.count }

    func start() async {
        // Files from an earlier, interrupted share are no longer needed.
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        await restoreSession()
        guard phase == .ready else { return }
        for index in items.indices { await loadItem(index) }
        if phase == .ready, !items.contains(where: \.isPending) {
            phase = .failed("None of the shared items are images Jester can upload.")
        }
    }

    func retry() async {
        phase = .loading
        items = providers.map { _ in Item() }
        await start()
    }

    private func restoreSession() async {
        let configuration = NativeAuthConfiguration()
        guard configuration.publicClientID != nil else {
            phase = .notConfigured
            return
        }
        let signIn = OAuthNativeSignIn(configuration: configuration, transport: transport,
                                       store: KeychainCredentialStore(configuration: configuration),
                                       browser: UnavailableAuthBrowser())
        do {
            guard let session = try await signIn.restore() else {
                phase = .signedOut
                return
            }
            let api = JesterAPI(session: session, transport: transport) { [weak self] in
                // Leave stored credentials to the app; it owns sign-out.
                await self?.expire()
            }
            _ = try await api.me()
            self.api = api
            if phase == .loading { phase = .ready }
        } catch JesterError.signedOut {
            phase = .signedOut
        } catch JesterError.rejected(403, _, _) {
            phase = .denied
        } catch let error as NativeAuthError {
            phase = .failed(error.localizedDescription)
        } catch {
            phase = .failed("Jester could not be reached. Check your connection and try again.")
        }
    }

    private func expire() {
        phase = .signedOut
    }

    private func loadItem(_ index: Int) async {
        let provider = providers[index]
        let directory = directory
        do {
            let file = try await SharedImageLoader.load(provider, into: directory)
            items[index].file = file
            let analysis = try await Task.detached(priority: .userInitiated) {
                try SharedImageAnalysis.analyze(file)
            }.value
            items[index].original = UIImage(cgImage: analysis.preview)
            items[index].animated = analysis.animated
            if let crop = analysis.crop {
                let rect = AutoCrop.pixelRect(crop, width: analysis.preview.width, height: analysis.preview.height)
                if let cropped = analysis.preview.cropping(to: rect) {
                    items[index].crop = crop
                    items[index].cropped = UIImage(cgImage: cropped)
                }
            }
            items[index].status = .ready
        } catch {
            items[index].status = .unsupported(ImageUploadError.unreadable.localizedDescription)
        }
    }

    func upload() {
        guard canUpload, let api else { return }
        if keepTogether && canGroup && hardSetID == nil { hardSetID = UUID() }
        phase = .uploading
        uploadTask = Task { await uploadPending(api) }
    }

    private func uploadPending(_ api: JesterAPI) async {
        // One image at a time keeps the full-resolution decode within the
        // extension's memory limit.
        for index in items.indices where items[index].isPending {
            guard let file = items[index].file else { continue }
            let crop = items[index].keepOriginal ? nil : items[index].crop
            items[index].status = .preparing
            do {
                let prepared = try await Task.detached(priority: .userInitiated) {
                    try UploadEncoder.prepare(contentsOf: file, crop: crop)
                }.value
                try Task.checkCancellation()
                items[index].status = .uploading
                let slot = hardSetID.map { HardSetSlot(id: $0, count: items.count, position: index) }
                _ = try await api.upload(data: prepared.data, contentType: prepared.contentType, hardSet: slot)
                items[index].status = .uploaded
            } catch is CancellationError {
                items[index].status = .ready
                return
            } catch JesterError.signedOut {
                items[index].status = .failed(JesterError.signedOut.localizedDescription)
                phase = .signedOut
                return
            } catch let error as URLError where error.code == .cancelled {
                items[index].status = .ready
                return
            } catch {
                items[index].status = .failed(error.localizedDescription)
            }
        }
        phase = items.contains(where: \.isPending) ? .ready : .done
        if phase == .done { cleanUp() }
    }

    func finish() {
        cleanUp()
        onFinish()
    }

    func cancel() {
        uploadTask?.cancel()
        cleanUp()
        onCancel()
    }

    private func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}
