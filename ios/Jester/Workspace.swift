import SwiftUI

@MainActor
@Observable
final class Workspace {
    let api: JesterAPI
    let timeZone: TimeZone
    /// The signed-in user from `GET /api/me`; admin-only actions check `isAdmin`.
    var viewer: Viewer?
    var isAdmin: Bool { viewer?.isAdmin == true }
    var drafts: [Post] = []
    var queued: [Post] = []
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

    init(api: JesterAPI, viewer: Viewer? = nil) {
        self.api = api
        self.viewer = viewer
        self.timeZone = api.session.schedulingTimeZone ?? .current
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
            let (drafts, queued) = try await (first, second)
            try Task.checkCancellation()
            guard generation == queueGeneration else { return }
            self.drafts = drafts
            self.queued = queued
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
