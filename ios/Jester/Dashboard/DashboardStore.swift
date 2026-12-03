import Foundation

/// State for the Dashboard page: `GET /api/stats` plus the next scheduled
/// posts from the queue.
@MainActor
@Observable
final class DashboardStore {
    let api: JesterAPI
    private(set) var stats: DashboardStats?
    /// Scheduled posts due soonest. `nil` until loaded or when that request failed.
    private(set) var upcoming: [Post]?
    private(set) var error: String?
    private(set) var loading = false
    private var generation = 0

    init(api: JesterAPI) {
        self.api = api
    }

    var loaded: Bool { stats != nil }

    /// The posts the "Scheduled posts" card lists: the queue's scheduled
    /// posts, or the stats' next post when that list is empty or unavailable.
    var nextPosts: [Post] {
        if let upcoming, !upcoming.isEmpty { return upcoming }
        return stats?.nextPost.map { [$0] } ?? []
    }

    func refresh() async {
        generation += 1
        let current = generation
        loading = true
        error = nil
        defer {
            if current == generation { loading = false }
        }
        async let statsRequest = api.dashboardStats()
        // The upcoming list is a nicety: a failure falls back to `nextPost`.
        async let upcomingRequest: [Post]? = try? api.upcomingScheduledPosts()
        do {
            let stats = try await statsRequest
            let upcoming = await upcomingRequest
            try Task.checkCancellation()
            guard current == generation else { return }
            self.stats = stats
            self.upcoming = upcoming
        } catch {
            _ = await upcomingRequest
            guard !Task.isCancelled, current == generation else { return }
            self.error = error.localizedDescription
        }
    }
}
