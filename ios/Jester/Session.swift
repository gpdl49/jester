import Foundation

/// The native auth adapter supplies an access token and owns persistence and
/// refresh serialization. When given a rejected token it should return the
/// already-refreshed token or refresh once. Loss of session throws .signedOut.
protocol AccessTokenProviding: Sendable {
    func accessToken(replacing rejectedToken: String?) async throws -> String
}

struct JesterSession: Sendable {
    let origin: URL
    let mediaHost: String
    let tokens: any AccessTokenProviding
    /// Deployment timezone, when available from the integration.
    var schedulingTimeZone: TimeZone? = nil
}

struct NativeAuthConfiguration {
    let origin = URL(string: "https://jester-api.vidur.xyz")!
    let mediaHost = "centerpoint-jester-media.s3.eu-central-1.amazonaws.com"
    let issuer = URL(string: "https://z.vidur.xyz")!
    let callback = URL(string: "xyz.vidur.jester://oauth/callback")!
    let logoutCallback = URL(string: "xyz.vidur.jester://oauth/logout")!
    let scopes = ["openid", "email", "profile", "offline_access",
                  "urn:zitadel:iam:org:project:id:382791829931688161:aud"]

    var publicClientID: String? {
        let value = (Bundle.main.object(forInfoDictionaryKey: "JesterOIDCClientID") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value?.isEmpty == false ? value : nil
    }
}

@MainActor
protocol NativeSignIn {
    var isAvailable: Bool { get }
    func restore() async throws -> JesterSession?
    func signIn() async throws -> JesterSession
    func signOut() async
}

/// Composition point for the Homestacks native sign-in integration.
struct PendingNativeSignIn: NativeSignIn {
    let configuration: NativeAuthConfiguration
    let isAvailable = false
    func restore() async throws -> JesterSession? { nil }
    func signIn() async throws -> JesterSession { throw JesterError.signedOut }
    func signOut() async {}
}
