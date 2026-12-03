#if DEBUG
import Foundation

/// In-memory routes for the Library slice in previews and `-fixture-workspace`.
struct LibraryFixtureRoutes: FixtureRoutes {
    func respond(to request: URLRequest) async throws -> (Data, HTTPURLResponse)? { nil }
}
#endif
