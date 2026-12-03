#if DEBUG
import Foundation

/// In-memory routes for the Upload slice in previews and `-fixture-workspace`.
struct UploadFixtureRoutes: FixtureRoutes {
    func respond(to request: URLRequest) async throws -> (Data, HTTPURLResponse)? { nil }
}
#endif
