#if DEBUG
import Foundation

/// In-memory routes for the Dashboard slice in previews and `-fixture-workspace`.
struct DashboardFixtureRoutes: FixtureRoutes {
    func respond(to request: URLRequest) async throws -> (Data, HTTPURLResponse)? { nil }
}
#endif
