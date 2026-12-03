import Foundation
import XCTest
@testable import Jester

/// Shared by slice tests: answers requests in order from scripted steps and
/// records what was sent. Never touches the network.
actor ScriptTransport: HTTPTransport {
    typealias Step = @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)
    private var steps: [Step]
    private(set) var requests: [URLRequest] = []

    init(_ steps: [Step]) { self.steps = steps }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        guard !steps.isEmpty else {
            XCTFail("Unexpected request \(request.httpMethod ?? "GET") \(request.url?.path ?? "")")
            throw JesterError.invalidResponse
        }
        return try steps.removeFirst()(request)
    }

    var remaining: Int { steps.count }
}

struct StaticTokens: AccessTokenProviding {
    func accessToken(replacing rejectedToken: String?) async throws -> String { "fixture" }
}

extension JesterAPI {
    /// A client against `Fixture.origin` with media on `objects.example.invalid`.
    static func scripted(_ transport: some HTTPTransport) -> JesterAPI {
        JesterAPI(session: JesterSession(origin: Fixture.origin, mediaHost: "objects.example.invalid", tokens: StaticTokens()),
                  transport: transport)
    }
}

extension URLRequest {
    var queryItems: [URLQueryItem] { URLComponents(url: url!, resolvingAgainstBaseURL: false)?.queryItems ?? [] }
    var jsonBody: [String: Any] {
        httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }
}
