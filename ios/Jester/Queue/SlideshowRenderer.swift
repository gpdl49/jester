import Foundation
import Observation

/// Renders, polls and downloads a slideshow Reel's MP4. Requesting a render
/// is never retried automatically; polling only reads.
@MainActor
@Observable
final class SlideshowRenderer {
    enum Phase: Equatable {
        case unknown, checking, notRendered, rendering, ready
    }

    let api: JesterAPI
    let postID: String
    private(set) var phase = Phase.unknown
    private(set) var downloading = false
    private(set) var videoURL: URL?
    var message: String?

    private let storage: any HTTPTransport
    private let interval: Duration
    private let timeout: Duration
    private let sleep: @Sendable (Duration) async throws -> Void
    private let directory: URL

    init(api: JesterAPI, postID: String, storage: (any HTTPTransport)? = nil,
         interval: Duration = .seconds(3), timeout: Duration = .seconds(420),
         directory: URL = FileManager.default.temporaryDirectory,
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.api = api
        self.postID = postID
        self.storage = storage ?? api.transport
        self.interval = interval
        self.timeout = timeout
        self.directory = directory
        self.sleep = sleep
    }

    var isReady: Bool { phase == .ready }
    var isBusy: Bool { phase == .checking || phase == .rendering || downloading }

    /// Reads whether a rendered video exists.
    func check() async {
        guard phase == .unknown || phase == .notRendered || phase == .ready else { return }
        phase = .checking
        do {
            phase = try await api.slideshowReady(postID) ? .ready : .notRendered
        } catch {
            phase = .unknown
            if !Task.isCancelled { message = error.localizedDescription }
        }
    }

    /// Queues a render, then polls every `interval` until the video is ready
    /// or `timeout` passes.
    func render() async {
        guard !isBusy, phase != .ready else { return }
        message = nil
        phase = .rendering
        do {
            try await api.requestSlideshow(postID)
        } catch {
            phase = .notRendered
            if !Task.isCancelled { message = error.localizedDescription }
            return
        }
        let polls = max(1, Int(timeout / interval))
        do {
            for poll in 0..<polls {
                if try await api.slideshowReady(postID) {
                    phase = .ready
                    return
                }
                if poll < polls - 1 { try await sleep(interval) }
            }
            phase = .notRendered
            message = "The video is taking longer than expected. Check again or render it again."
        } catch {
            phase = .notRendered
            if !Task.isCancelled { message = error.localizedDescription }
        }
    }

    /// Downloads the MP4 to a temporary file for the share sheet.
    func download() async {
        guard phase == .ready, !downloading else { return }
        downloading = true
        message = nil
        defer { downloading = false }
        do {
            let data = try await api.slideshowVideo(postID, storage: storage)
            try Task.checkCancellation()
            let file = directory.appending(path: "jester-slideshow-\(postID).mp4")
            try data.write(to: file, options: .atomic)
            videoURL = file
        } catch {
            if !Task.isCancelled { message = error.localizedDescription }
        }
    }
}
