import Foundation

extension JesterAPI {
    /// `GET /api/stats`: counts, next post, AI spend, Immich sync and features.
    func dashboardStats() async throws -> DashboardStats {
        try await get("/api/stats")
    }

    /// The scheduled queued posts due soonest. `/api/posts?status=queued` is
    /// ordered by queue position with unscheduled posts first, so this sorts
    /// by time (as the web dashboard does).
    func upcomingScheduledPosts(limit: Int = 3) async throws -> [Post] {
        let queued = try await posts(status: .queued)
        return Array(
            queued.filter { $0.scheduledAt != nil }
                .sorted { ($0.scheduledAt ?? .distantFuture) < ($1.scheduledAt ?? .distantFuture) }
                .prefix(limit)
        )
    }
}
