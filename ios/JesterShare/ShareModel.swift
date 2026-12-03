import Foundation
import UIKit

/// The share extension's session handling around the shared `UploadQueue`.
/// It restores the session that the app saved and never starts sign-in.
@MainActor
@Observable
final class ShareModel {
    enum Phase: Equatable {
        case loading, notConfigured, signedOut, denied, ready, uploading, done
        case failed(String)
    }

    static let maxItems = 10

    private(set) var phase = Phase.loading
    let queue: UploadQueue
    private let providers: [NSItemProvider]
    private let transport = URLSessionTransport(resourceTimeout: 300)
    private var uploadTask: Task<Void, Never>?
    private let onFinish: @MainActor () -> Void
    private let onCancel: @MainActor () -> Void

    init(providers: [NSItemProvider], onFinish: @escaping @MainActor () -> Void,
         onCancel: @escaping @MainActor () -> Void) {
        self.providers = Array(providers.prefix(Self.maxItems))
        queue = UploadQueue(maxItems: Self.maxItems,
                            directory: FileManager.default.temporaryDirectory.appendingPathComponent("JesterShare", isDirectory: true))
        self.onFinish = onFinish
        self.onCancel = onCancel
    }

    var canUpload: Bool { phase == .ready && queue.canUpload }

    func start() async {
        // Files from an earlier, interrupted share are no longer needed.
        queue.reset()
        await restoreSession()
        guard phase == .ready else { return }
        await queue.add(providers.map { provider in
            // Loaders run on the main actor, where the provider is used.
            let shared = ProviderBox(provider: provider)
            return (name: provider.suggestedName,
                    load: { directory in try await SharedImageLoader.load(shared.provider, into: directory) })
        })
        if phase == .ready, !queue.items.contains(where: \.isPending) {
            phase = .failed("None of the shared items are images Jester can upload.")
        }
    }

    func retry() async {
        phase = .loading
        await start()
    }

    private func restoreSession() async {
        let configuration = NativeAuthConfiguration()
        guard let oauth = configuration.oidcClient(transport: transport) else {
            phase = .notConfigured
            return
        }
        let store = KeychainCredentialStore(configuration: configuration)
        do {
            guard let tokens = try NativeTokenSession.restore(oauth: oauth, store: store) else {
                phase = .signedOut
                return
            }
            let api = JesterAPI(session: tokens.session(configuration: configuration), transport: transport) { [weak self] in
                // Leave stored credentials to the app; it owns sign-out.
                await self?.expire()
            }
            _ = try await api.me()
            queue.api = api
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

    func upload() {
        guard canUpload else { return }
        phase = .uploading
        uploadTask = Task {
            await queue.run()
            if queue.sessionEnded || phase == .signedOut {
                phase = .signedOut
            } else if Task.isCancelled || queue.items.contains(where: \.isPending) {
                phase = .ready
            } else {
                phase = .done
                cleanUp()
            }
        }
    }

    func finish() {
        cleanUp()
        onFinish()
    }

    func cancel() {
        uploadTask?.cancel()
        queue.reset()
        onCancel()
    }

    private func cleanUp() {
        try? FileManager.default.removeItem(at: queue.directory)
    }
}

/// Item providers are not Sendable; the queue only calls loaders on the main
/// actor, where the extension also received them.
private struct ProviderBox: @unchecked Sendable {
    let provider: NSItemProvider
}
