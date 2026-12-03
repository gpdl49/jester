#if DEBUG
import Foundation

/// In-memory routes for the MemeDetail slice in previews and `-fixture-workspace`.
struct MemeDetailFixtureRoutes: FixtureRoutes {
    func respond(to request: URLRequest) async throws -> (Data, HTTPURLResponse)? { nil }
}
#endif
