#if DEBUG
import Foundation

/// In-memory routes for the Triage slice in previews and `-fixture-workspace`.
struct TriageFixtureRoutes: FixtureRoutes {
    func respond(to request: URLRequest) async throws -> (Data, HTTPURLResponse)? { nil }
}
#endif
