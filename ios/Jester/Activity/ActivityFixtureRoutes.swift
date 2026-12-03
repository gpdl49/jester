#if DEBUG
import Foundation

/// In-memory routes for the Activity slice in previews and `-fixture-workspace`.
struct ActivityFixtureRoutes: FixtureRoutes {
    func respond(to request: URLRequest) async throws -> (Data, HTTPURLResponse)? { nil }
}
#endif
