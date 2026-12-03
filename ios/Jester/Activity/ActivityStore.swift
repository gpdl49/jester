import Foundation

/// State for the Activity page: the audit log, filtered by an action prefix
/// or showing Immich deletions, loaded page by page.
@MainActor
@Observable
final class ActivityStore {
    let api: JesterAPI
    let pageSize: Int
    private(set) var mode = ActivityMode.log
    private(set) var filter = ActivityFilter.all
    private(set) var events: [AuditEvent] = []
    private(set) var nextCursor: String?
    private(set) var loaded = false
    private(set) var loading = false
    private(set) var loadingMore = false
    /// A failure loading the first page.
    private(set) var error: String?
    /// A failure loading a later page; the loaded events stay.
    private(set) var moreError: String?
    private(set) var expanded: Set<String> = []
    /// The action the listed events were loaded for.
    private var loadedAction: String??
    private var generation = 0

    init(api: JesterAPI, pageSize: Int = 50) {
        self.api = api
        self.pageSize = pageSize
    }

    /// The `action` query for the current mode and filter.
    var action: String? { mode == .deletions ? ActivityMode.deletionAction : filter.action }
    var hasMore: Bool { nextCursor != nil }

    func select(mode: ActivityMode) async {
        guard mode != self.mode else { return }
        self.mode = mode
        reset()
        await refresh()
    }

    func select(filter: ActivityFilter) async {
        guard filter != self.filter else { return }
        self.filter = filter
        reset()
        await refresh()
    }

    /// Clears events from the previous mode or filter so they never show
    /// under the new one.
    private func reset() {
        events = []
        nextCursor = nil
        loaded = false
        loadedAction = nil
        expanded = []
    }

    func toggle(_ id: String) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }

    /// Reloads the first page for the current mode and filter.
    func refresh() async {
        generation += 1
        let current = generation
        let action = action
        loading = true
        loadingMore = false
        error = nil
        moreError = nil
        defer {
            if current == generation { loading = false }
        }
        do {
            let page = try await api.auditEvents(action: action, limit: pageSize)
            try Task.checkCancellation()
            guard current == generation else { return }
            events = Self.unique(page.items)
            nextCursor = page.nextCursor
            expanded = expanded.intersection(events.map(\.id))
            loadedAction = .some(action)
            loaded = true
        } catch {
            guard !Task.isCancelled, current == generation else { return }
            // Keep a refreshed list on screen, but never show events from
            // another filter under the new one.
            if loadedAction != .some(action) {
                events = []
                nextCursor = nil
                loaded = false
                loadedAction = nil
            }
            self.error = error.localizedDescription
        }
    }

    /// Loads the page after the last one. Safe to call repeatedly from
    /// scrolling: it does nothing while a request is in flight.
    func loadMore() async {
        guard let cursor = nextCursor, !loading, !loadingMore else { return }
        let current = generation
        loadingMore = true
        moreError = nil
        defer {
            if current == generation { loadingMore = false }
        }
        do {
            let page = try await api.auditEvents(cursor: cursor, action: action, limit: pageSize)
            try Task.checkCancellation()
            guard current == generation else { return }
            let seen = Set(events.map(\.id))
            events += Self.unique(page.items.filter { !seen.contains($0.id) })
            // A server that hands back the same cursor would loop forever.
            nextCursor = page.nextCursor == cursor ? nil : page.nextCursor
        } catch {
            guard !Task.isCancelled, current == generation else { return }
            moreError = error.localizedDescription
        }
    }

    private static func unique(_ events: [AuditEvent]) -> [AuditEvent] {
        var seen = Set<String>()
        return events.filter { seen.insert($0.id).inserted }
    }
}
