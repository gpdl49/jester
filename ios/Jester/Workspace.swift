import SwiftUI

@MainActor
@Observable
final class Workspace {
    let api: JesterAPI
    let timeZone: TimeZone
    /// The signed-in user from `GET /api/me`; admin-only actions check `isAdmin`.
    var viewer: Viewer?
    var isAdmin: Bool { viewer?.isAdmin == true }
    /// One-shot filters from a filtered route (`.library`, `.activity`). The
    /// page applies and clears them when it shows.
    var libraryRequest: MemeStatus?
    var activityRequest: ActivityRequest?
    var drafts: [Post] = []
    var queued: [Post] = []
    /// Posts the publisher is working on, and posts that ran out of attempts.
    var publishing: [Post] = []
    var failed: [Post] = []
    /// Recent history: the first page of each status, newest first.
    var published: [Post] = []
    var cancelled: [Post] = []
    var historyError: String?
    var loadingHistory = false
    var loadedHistory = false
    /// Instagram accounts (connecting and removing stay on the web).
    var accounts: [InstagramAccount] = []
    var accountsError: String?
    var loadedAccounts = false
    /// Fetches signed slideshow videos and carries uploads. The app transport
    /// has a 30 s resource timeout, too short for a large MP4 or a 25 MiB
    /// upload; injected transports are reused.
    let videoTransport: any HTTPTransport
    /// The Upload page's queue. It lives as long as the workspace so that
    /// switching pages does not drop an upload in progress.
    @ObservationIgnored private var _uploadQueue: UploadQueue?
    var uploadQueue: UploadQueue {
        if let _uploadQueue { return _uploadQueue }
        let longAPI = JesterAPI(session: api.session, transport: videoTransport, onExpiration: api.onExpiration)
        let queue = UploadStore.makeQueue(api: longAPI)
        _uploadQueue = queue
        return queue
    }
    var queueError: String?
    var loadingQueue = false
    var movingQueue = false
    var loadedQueue = false
    var slots: [Slot] = []
    var calendarError: String?
    var loadingCalendar = false
    var loadedCalendar = false
    // Independent request generations prevent a pull-to-refresh started before
    // a write from replacing the snapshot returned by the subsequent refresh.
    private var queueGeneration = 0
    private var calendarGeneration = 0
    private var historyGeneration = 0
    private var accountsGeneration = 0

    init(api: JesterAPI, viewer: Viewer? = nil, videoTransport: (any HTTPTransport)? = nil) {
        self.api = api
        self.viewer = viewer
        self.timeZone = api.session.schedulingTimeZone ?? .current
        self.videoTransport = videoTransport
            ?? (api.transport is URLSessionTransport ? URLSessionTransport(resourceTimeout: 600) : api.transport)
    }

    var unscheduled: [Post] { queued.filter(\.isUnscheduled) }
    var scheduled: [Post] {
        queued.filter { $0.scheduledAt != nil }.sorted {
            ($0.scheduledAt ?? .distantFuture) < ($1.scheduledAt ?? .distantFuture)
        }
    }
    var scheduledOutsideSlots: [Post] {
        let assignments = Set(slots.compactMap(\.postId))
        let now = Date.now
        let limit = now.addingTimeInterval(14 * 24 * 3600)
        return scheduled.filter {
            guard let date = $0.scheduledAt else { return false }
            return date >= now && date <= limit && !assignments.contains($0.id)
        }
    }

    func refreshQueue() async {
        queueGeneration += 1
        let generation = queueGeneration
        loadingQueue = true
        queueError = nil
        defer {
            if generation == queueGeneration { loadingQueue = false }
        }
        do {
            async let first = api.posts(status: .draft)
            async let second = api.posts(status: .queued)
            async let third = api.posts(status: .publishing)
            async let fourth = api.posts(status: .failed)
            let (drafts, queued, publishing, failed) = try await (first, second, third, fourth)
            try Task.checkCancellation()
            guard generation == queueGeneration else { return }
            self.drafts = drafts
            self.queued = queued
            self.publishing = publishing
            self.failed = failed
            loadedQueue = true
        } catch {
            guard !Task.isCancelled, generation == queueGeneration else { return }
            queueError = error.localizedDescription
        }
    }

    func refreshCalendar() async {
        calendarGeneration += 1
        let generation = calendarGeneration
        loadingCalendar = true
        calendarError = nil
        defer {
            if generation == calendarGeneration { loadingCalendar = false }
        }
        do {
            let preview = try await api.preview()
            try Task.checkCancellation()
            guard generation == calendarGeneration else { return }
            slots = preview.sorted { $0.at < $1.at }
            loadedCalendar = true
        } catch {
            guard !Task.isCancelled, generation == calendarGeneration else { return }
            calendarError = error.localizedDescription
        }
    }

    func refreshAll() async {
        async let queue: Void = refreshQueue()
        async let calendar: Void = refreshCalendar()
        _ = await (queue, calendar)
    }

    func refreshHistory() async {
        historyGeneration += 1
        let generation = historyGeneration
        loadingHistory = true
        historyError = nil
        defer {
            if generation == historyGeneration { loadingHistory = false }
        }
        do {
            async let first = api.recentPosts(status: .published)
            async let second = api.recentPosts(status: .cancelled)
            let (published, cancelled) = try await (first, second)
            try Task.checkCancellation()
            guard generation == historyGeneration else { return }
            self.published = published
            self.cancelled = cancelled
            loadedHistory = true
        } catch {
            guard !Task.isCancelled, generation == historyGeneration else { return }
            historyError = error.localizedDescription
        }
    }

    /// Loads the Instagram accounts. A server with Instagram turned off
    /// (503 feature_disabled) has none.
    func refreshAccounts() async {
        accountsGeneration += 1
        let generation = accountsGeneration
        accountsError = nil
        do {
            let accounts = try await api.instagramAccounts()
            try Task.checkCancellation()
            guard generation == accountsGeneration else { return }
            self.accounts = accounts
            loadedAccounts = true
        } catch JesterError.rejected(503, _, _) {
            guard generation == accountsGeneration else { return }
            accounts = []
            accountsError = "Instagram publishing is turned off."
            loadedAccounts = true
        } catch {
            guard !Task.isCancelled, generation == accountsGeneration else { return }
            accountsError = error.localizedDescription
        }
    }

    var defaultAccount: InstagramAccount? { accounts.first(where: \.isDefault) }

    /// The account a post publishes to: its own, or the default account.
    func account(for post: Post) -> InstagramAccount? {
        if let id = post.accountId { return accounts.first { $0.id == id } }
        return defaultAccount
    }

    func loadViewer() async {
        guard viewer == nil else { return }
        viewer = try? await api.me()
    }

    /// Creates a draft from approved memes and refreshes the queue. Callers
    /// then open `.post(draft.id)`.
    func createDraft(memeIDs: [String]) async throws -> Post {
        do {
            let draft = try await api.createDraft(memeIDs: memeIDs)
            Task { await refreshAll() }
            return draft
        } catch {
            if let error = error as? JesterError, error.requiresRefresh { await refreshQueue() }
            throw error
        }
    }

    /// Creates a draft for an account and, for a hard set, as a slideshow Reel.
    func createDraft(memeIDs: [String], accountID: String?, slideshow: SlideshowOptions?) async throws -> Post {
        do {
            let draft = try await api.createDraft(memeIDs: memeIDs, accountID: accountID, slideshow: slideshow)
            Task { await refreshAll() }
            return draft
        } catch {
            if let error = error as? JesterError, error.requiresRefresh { await refreshQueue() }
            throw error
        }
    }

    /// Refreshes every list a post change can affect.
    func refreshAfterPostChange() async {
        await refreshAll()
        if loadedHistory { await refreshHistory() }
    }

    func move(_ id: String, by offset: Int) async {
        guard !movingQueue, !loadingQueue else { return }
        let original = unscheduled.map(\.id)
        guard let index = original.firstIndex(of: id), original.indices.contains(index + offset) else { return }
        var proposed = original
        proposed.swapAt(index, index + offset)
        movingQueue = true
        defer { movingQueue = false }
        do {
            try await api.reorder(from: original, to: proposed)
            await refreshAll()
        } catch {
            await refreshAll()
            if !Task.isCancelled { queueError = error.localizedDescription }
        }
    }

    func dateLabel(_ date: Date) -> String {
        var style = Date.FormatStyle(date: .abbreviated, time: .shortened)
        style.timeZone = timeZone
        return date.formatted(style)
    }
}
