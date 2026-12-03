import CryptoKit
import Foundation
import Security
import SharedOIDC
import XCTest
@testable import Jester

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

private final class TestCredentialStore: NativeCredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var credentials: OIDCCredentials?

    func load() -> OIDCCredentials? { lock.withLock { credentials } }
    func save(_ credentials: OIDCCredentials) { lock.withLock { self.credentials = credentials } }
    func clear() { lock.withLock { credentials = nil } }
}

@MainActor
private struct FixtureBrowser: OIDCBrowser {
    let issuer: OAuthFixture
    var changeCallback: (inout URLComponents) -> Void = { _ in }

    func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        XCTAssertEqual(callbackScheme, "xyz.vidur.jester")
        XCTAssertEqual(url.path, "/oauth/v2/authorize")
        XCTAssertEqual(url.host, "z.vidur.xyz")
        let fields = OAuthFixture.fields(url)
        XCTAssertEqual(fields["response_type"], "code")
        XCTAssertEqual(fields["code_challenge_method"], "S256")
        XCTAssertEqual(fields["client_id"], OAuthFixture.clientID)
        XCTAssertEqual(Set(fields["scope"]?.split(separator: " ").map(String.init) ?? []),
                       ["openid", "email", "profile", "offline_access", "urn:zitadel:iam:org:project:id:382791829931688161:aud"])
        let state = try XCTUnwrap(fields["state"])
        let nonce = try XCTUnwrap(fields["nonce"])
        let challenge = try XCTUnwrap(fields["code_challenge"])
        XCTAssertEqual(Set([state, nonce, challenge]).count, 3)
        XCTAssertTrue([state, nonce, challenge].allSatisfy { $0.count == 43 })
        await issuer.authorize(nonce: nonce, challenge: challenge)
        var callback = URLComponents(string: try XCTUnwrap(fields["redirect_uri"]))!
        XCTAssertEqual(callback.string, "xyz.vidur.jester://oauth/callback")
        callback.queryItems = [URLQueryItem(name: "state", value: state), URLQueryItem(name: "code", value: "fixture+code")]
        changeCallback(&callback)
        return try XCTUnwrap(callback.url)
    }
}

private actor OAuthFixture: HTTPTransport {
    static let clientID = "native-fixture"
    static let mediaHost = "centerpoint-jester-media.s3.eu-central-1.amazonaws.com"

    enum IdentityFault: CaseIterable {
        case signature, issuer, audience, authorizedParty, nonce, expiry, accessHash
    }

    var groups = ["jester"]
    var denied = false
    var wrongSubject = false
    var fault: IdentityFault?
    var rejectOriginalAccess = false
    var rejectAllAccess = false
    var rejectRefresh = false
    var transientRefreshFailure = false
    var omitRefreshReplacement = false
    var refreshStarted: XCTestExpectation?
    var releaseRefresh: CheckedContinuation<Void, Never>?
    var redirect = "https://\(mediaHost)/thumb?X-Amz-Signature=fixture"
    var storageStatus = 200
    private var nonce = ""
    private var challenge = ""
    private var signingKey: SecKey?
    private(set) var requests: [URLRequest] = []
    private(set) var revoked: [String] = []
    private(set) var refreshes = 0

    func authorize(nonce: String, challenge: String) {
        self.nonce = nonce
        self.challenge = challenge
    }

    func configure(groups: [String] = ["jester"], denied: Bool = false, wrongSubject: Bool = false,
                   fault: IdentityFault? = nil, rejectOriginalAccess: Bool = false, rejectAllAccess: Bool = false,
                   rejectRefresh: Bool = false, pauseRefresh: XCTestExpectation? = nil,
                   transientRefreshFailure: Bool = false, omitRefreshReplacement: Bool = false) {
        self.groups = groups
        self.denied = denied
        self.wrongSubject = wrongSubject
        self.fault = fault
        self.rejectOriginalAccess = rejectOriginalAccess
        self.rejectAllAccess = rejectAllAccess
        self.rejectRefresh = rejectRefresh
        self.transientRefreshFailure = transientRefreshFailure
        self.omitRefreshReplacement = omitRefreshReplacement
        self.refreshStarted = pauseRefresh
    }

    func configureMedia(redirect: String, storageStatus: Int = 200) {
        self.redirect = redirect
        self.storageStatus = storageStatus
    }

    func resumeRefresh() {
        releaseRefresh?.resume()
        releaseRefresh = nil
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertFalse(request.httpShouldHandleCookies)
        let url = try XCTUnwrap(request.url)
        switch url.host {
        case "z.vidur.xyz":
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            if url.path == "/.well-known/openid-configuration" {
                return Fixture.reply(request, """
                    {"issuer":"https://z.vidur.xyz",
                    "authorization_endpoint":"https://z.vidur.xyz/oauth/v2/authorize",
                    "token_endpoint":"https://z.vidur.xyz/oauth/v2/token",
                    "revocation_endpoint":"https://z.vidur.xyz/oauth/v2/revoke",
                    "jwks_uri":"https://z.vidur.xyz/oauth/v2/keys"}
                    """)
            }
            if url.path == "/oauth/v2/keys" {
                return Fixture.reply(request, try publicKeys())
            }
            XCTAssertEqual(request.httpMethod, "POST")
            let body = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
            let fields = Self.fields(URL(string: "https://fixture.invalid/?\(body)")!)
            XCTAssertEqual(fields["client_id"], Self.clientID)
            XCTAssertNil(fields["client_secret"])
            switch (url.path, fields["grant_type"]) {
            case ("/oauth/v2/token", "authorization_code"):
                XCTAssertEqual(fields["code"], "fixture+code")
                XCTAssertEqual(fields["redirect_uri"], "xyz.vidur.jester://oauth/callback")
                let verifier = try XCTUnwrap(fields["code_verifier"])
                XCTAssertEqual(Data(SHA256.hash(data: Data(verifier.utf8))).base64URL, challenge)
                let identity = try idToken()
                return Fixture.reply(request, """
                    {"access_token":"original-access","refresh_token":"refresh-0","token_type":"Bearer",
                    "expires_in":3600,"id_token":"\(identity)"}
                    """)
            case ("/oauth/v2/token", "refresh_token"):
                if !omitRefreshReplacement && !transientRefreshFailure {
                    XCTAssertEqual(fields["refresh_token"], "refresh-\(refreshes)")
                } else {
                    XCTAssertEqual(fields["refresh_token"], "refresh-0")
                }
                refreshes += 1
                if let refreshStarted {
                    await withCheckedContinuation { continuation in
                        releaseRefresh = continuation
                        refreshStarted.fulfill()
                    }
                }
                if rejectRefresh { return Fixture.reply(request, #"{"error":"invalid_grant"}"#, status: 400) }
                if transientRefreshFailure { return Fixture.reply(request, #"{"error":"temporarily_unavailable"}"#, status: 503) }
                if omitRefreshReplacement {
                    return Fixture.reply(request, """
                        {"access_token":"new-access-\(refreshes)","token_type":"Bearer","expires_in":3600}
                        """)
                }
                return Fixture.reply(request, """
                    {"access_token":"new-access-\(refreshes)","refresh_token":"refresh-\(refreshes)",
                    "token_type":"Bearer","expires_in":3600}
                    """)
            case ("/oauth/v2/revoke", nil):
                XCTAssertEqual(fields["token_type_hint"], "refresh_token")
                revoked.append(try XCTUnwrap(fields["token"]))
                return Fixture.reply(request)
            default: throw JesterError.invalidResponse
            }
        case "jester-api.vidur.xyz":
            let token = try XCTUnwrap(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertTrue(token == "Bearer original-access" || token.hasPrefix("Bearer new-access-"))
            if rejectAllAccess || (rejectOriginalAccess && token == "Bearer original-access") {
                return Fixture.reply(request, #"{"error":"unauthorized","message":"Expired"}"#, status: 401)
            }
            if url.path == "/api/me" {
                if denied { return Fixture.reply(request, #"{"error":"forbidden","message":"No role"}"#, status: 403) }
                let data = try JSONSerialization.data(withJSONObject: [
                    "id": "jester-user", "sub": wrongSubject ? "other-user" : "oidc-user",
                    "groups": groups, "isAdmin": groups.contains("jester-admin")
                ])
                return Fixture.reply(request, String(decoding: data, as: UTF8.self))
            }
            if url.path == "/api/posts", request.httpMethod == "POST" {
                return Fixture.reply(request, Fixture.post(), status: 201)
            }
            XCTAssertEqual(url.path, "/api/memes/\(Fixture.memeID)/media/thumb")
            return Fixture.reply(request, status: 302, headers: ["Location": redirect])
        case Self.mediaHost:
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Accept"))
            XCTAssertNil(request.httpBody)
            XCTAssertEqual(request.httpMethod, "GET")
            return Fixture.reply(request, "image-data", status: storageStatus, headers: ["Content-Type": "image/png"])
        default:
            XCTFail("Unexpected destination")
            throw JesterError.invalidResponse
        }
    }

    nonisolated static func fields(_ url: URL) -> [String: String] {
        Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .compactMap { item in item.value.map { (item.name, $0) } })
    }

    private func key() throws -> SecKey {
        if let signingKey { return signingKey }
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary
        let key = try XCTUnwrap(SecKeyCreateRandomKey(attributes, nil))
        signingKey = key
        return key
    }

    private func idToken() throws -> String {
        let instant = Date.now.timeIntervalSince1970
        let claims: [String: Any] = [
            "iss": fault == .issuer ? "https://other.invalid" : "https://z.vidur.xyz",
            "sub": "oidc-user", "aud": [fault == .audience ? "different-client" : Self.clientID, "382791829931688161"],
            "azp": fault == .authorizedParty ? "different-client" : Self.clientID,
            "iat": instant - 5, "exp": fault == .expiry ? instant - 600 : instant + 3600,
            "nonce": fault == .nonce ? "different-nonce" : nonce,
            "at_hash": fault == .accessHash ? "different-access" :
                Data(SHA256.hash(data: Data("original-access".utf8)).prefix(16)).base64URL
        ]
        let header = Data(#"{"alg":"RS256","kid":"fixture-key"}"#.utf8).base64URL
        let body = try JSONSerialization.data(withJSONObject: claims).base64URL
        let message = "\(header).\(body)"
        let signingKey = try key()
        let signature = try XCTUnwrap(SecKeyCreateSignature(signingKey, .rsaSignatureMessagePKCS1v15SHA256,
                                                           Data(message.utf8) as CFData, nil)) as Data
        return "\(message).\((fault == .signature ? Data([0]) : signature).base64URL)"
    }

    private func publicKeys() throws -> String {
        let publicKey = try XCTUnwrap(SecKeyCopyPublicKey(try key()))
        let bytes = [UInt8](try XCTUnwrap(SecKeyCopyExternalRepresentation(publicKey, nil)) as Data)
        var offset = 0
        func read(_ tag: UInt8) throws -> [UInt8] {
            XCTAssertEqual(bytes[offset], tag)
            offset += 1
            let first = Int(bytes[offset])
            offset += 1
            var length = first
            if first > 127 {
                length = 0
                for _ in 0..<(first - 128) {
                    length = length * 256 + Int(bytes[offset])
                    offset += 1
                }
            }
            defer { offset += length }
            return Array(bytes[offset..<(offset + length)])
        }
        // Security exports the public key as a PKCS#1 sequence.
        XCTAssertEqual(bytes.first, 0x30)
        offset = 2 + (Int(bytes[1]) & 0x7F)
        let modulus = Data(try read(0x02).drop(while: { $0 == 0 })).base64URL
        let exponent = Data(try read(0x02)).base64URL
        return """
            {"keys":[{"kty":"RSA","use":"sig","alg":"RS256","kid":"fixture-key","n":"\(modulus)","e":"\(exponent)"}]}
            """
    }
}

@MainActor
final class NativeAuthTests: XCTestCase {
    private func adapter(_ fixture: OAuthFixture, store: any NativeCredentialStore,
                         changeCallback: @escaping (inout URLComponents) -> Void = { _ in }) -> OAuthNativeSignIn {
        var configuration = NativeAuthConfiguration()
        configuration.publicClientID = OAuthFixture.clientID
        return OAuthNativeSignIn(configuration: configuration, transport: fixture, store: store,
                                 browser: FixtureBrowser(issuer: fixture, changeCallback: changeCallback))
    }

    func testOnboardingAllowsMembersAndAdminsAndClearsDeniedSessions() async throws {
        for (groups, denied) in [(["jester"], false), (["jester", "jester-admin"], false),
                                 ([], true), (["jester-admin"], false)] {
            let fixture = OAuthFixture()
            let store = TestCredentialStore()
            await fixture.configure(groups: groups, denied: denied)
            let onboarding = NativeOnboarding(signIn: adapter(fixture, store: store), transport: fixture)
            await onboarding.restore()
            XCTAssertEqual(onboarding.status, .signedOut)
            await onboarding.connect()
            if groups.contains("jester") {
                XCTAssertEqual(onboarding.status, .ready)
                XCTAssertNotNil(onboarding.workspace)
                await onboarding.signOut()
                XCTAssertEqual(onboarding.status, .signedOut)
            } else {
                XCTAssertEqual(onboarding.status, .denied)
            }
            XCTAssertNil(onboarding.workspace)
            XCTAssertNil(store.load())
            let revoked = await fixture.revoked
            XCTAssertEqual(revoked, ["refresh-0"])
        }
    }

    func testOnboardingRejectsDifferentGatewaySubject() async throws {
        let fixture = OAuthFixture()
        await fixture.configure(wrongSubject: true)
        let onboarding = NativeOnboarding(signIn: adapter(fixture, store: TestCredentialStore()), transport: fixture)
        await onboarding.connect()
        XCTAssertEqual(onboarding.status, .failed(JesterError.invalidResponse.localizedDescription))
        XCTAssertNil(onboarding.workspace)
    }

    func testMalformedCallbacksNeverExchangeACode() async throws {
        let changes: [(inout URLComponents) -> Void] = [
            { $0.path = "/logout" },
            { $0.host = "other" },
            { $0.fragment = "unexpected" },
            { $0.queryItems?.removeAll { $0.name == "state" } },
            { $0.queryItems?.append(URLQueryItem(name: "state", value: "duplicate")) },
            { $0.queryItems?.append(URLQueryItem(name: "iss", value: "https://other.invalid")) }
        ]
        for change in changes {
            let fixture = OAuthFixture()
            let signIn = adapter(fixture, store: TestCredentialStore(), changeCallback: change)
            do {
                _ = try await signIn.signIn()
                XCTFail("Accepted an invalid callback")
            } catch NativeAuthError.invalidCallback {}
            let requests = await fixture.requests
            XCTAssertFalse(requests.contains { $0.url?.path == "/oauth/v2/token" })
        }
    }

    func testInvalidSignedIdentityNeverPersists() async throws {
        for fault in OAuthFixture.IdentityFault.allCases {
            let fixture = OAuthFixture()
            let store = TestCredentialStore()
            await fixture.configure(fault: fault)
            do {
                _ = try await adapter(fixture, store: store).signIn()
                XCTFail("Accepted invalid identity: \(fault)")
            } catch NativeAuthError.invalidIdentity {}
            XCTAssertNil(store.load())
            let revoked = await fixture.revoked
            XCTAssertEqual(revoked, ["refresh-0"])
        }
    }

    func testDeviceKeychainRoundTripWhenEntitled() throws {
        let store = KeychainCredentialStore(account: "native-auth-tests/\(UUID())")
        let first = OIDCCredentials(accessToken: "first", refreshToken: "refresh-0", idToken: nil,
                                      expiresAt: .distantFuture, subject: "fixture")
        do {
            try store.save(first)
        } catch NativeAuthError.storage(errSecMissingEntitlement) {
            throw XCTSkip("This simulator build has no Keychain entitlement")
        }
        defer { try? store.clear() }
        // Entitled builds use the explicit group shared with the share extension.
        XCTAssertTrue(store.accessGroup?.hasSuffix("xyz.vidur.jester.shared") == true)
        XCTAssertEqual(try store.load()?.accessToken, "first")
        try store.save(OIDCCredentials(accessToken: "second", refreshToken: "refresh-1", idToken: nil,
                                         expiresAt: .distantFuture, subject: "fixture"))
        XCTAssertEqual(try store.load()?.refreshToken, "refresh-1")
        try store.clear()
        XCTAssertNil(try store.load())
    }

    func testSharedAccessGroupUsesTheTeamPrefix() {
        XCTAssertEqual(KeychainCredentialStore.sharedGroup(from: "ABCDE12345.xyz.vidur.jester.shared"),
                       "ABCDE12345.xyz.vidur.jester.shared")
        XCTAssertEqual(KeychainCredentialStore.sharedGroup(from: "ABCDE12345.xyz.vidur.jester"),
                       "ABCDE12345.xyz.vidur.jester.shared")
        XCTAssertEqual(KeychainCredentialStore.sharedGroup(from: "xyz.vidur.jester.shared"), "xyz.vidur.jester.shared")
        XCTAssertNil(KeychainCredentialStore.sharedGroup(from: "com.apple.token"))
        XCTAssertEqual(KeychainCredentialStore(account: "fixture", accessGroup: nil).accessGroup, nil)
    }

    func testRestoreSingleFlightRotationAndLogout() async throws {
        let store: any NativeCredentialStore = TestCredentialStore()
        let fixture = OAuthFixture()
        let original = adapter(fixture, store: store)
        let session = try await original.signIn()
        let loginToken = try await session.tokens.accessToken(replacing: nil)
        XCTAssertEqual(loginToken, "original-access")
        let saved = try XCTUnwrap(store.load())
        try store.save(OIDCCredentials(accessToken: saved.accessToken, refreshToken: saved.refreshToken, idToken: saved.idToken,
                                         expiresAt: .distantPast, subject: saved.subject))
        let restored = adapter(fixture, store: store)
        let restoredSession = try await restored.restore()
        let tokens = try XCTUnwrap(restoredSession).tokens
        let started = expectation(description: "refresh requested")
        await fixture.configure(pauseRefresh: started)
        async let first = tokens.accessToken(replacing: nil)
        async let second = tokens.accessToken(replacing: nil)
        await fulfillment(of: [started], timeout: 5)
        await fixture.resumeRefresh()
        let values = try await [first, second]
        XCTAssertEqual(values, ["new-access-1", "new-access-1"])
        let refreshes = await fixture.refreshes
        XCTAssertEqual(refreshes, 1)
        XCTAssertEqual(try store.load()?.refreshToken, "refresh-1")
        try await restored.signOut()
        XCTAssertNil(try store.load())
        let revoked = await fixture.revoked
        XCTAssertEqual(revoked, ["refresh-1"])
        do {
            _ = try await tokens.accessToken(replacing: nil)
            XCTFail("Old session remained active")
        } catch JesterError.signedOut {}
    }

    func testSignOutDuringRefreshRevokesLateRotationWithoutResaving() async throws {
        let fixture = OAuthFixture()
        let store = TestCredentialStore()
        let signIn = adapter(fixture, store: store)
        let session = try await signIn.signIn()
        let started = expectation(description: "refresh awaiting response")
        await fixture.configure(pauseRefresh: started)
        let refresh = Task { try await session.tokens.accessToken(replacing: "original-access") }
        await fulfillment(of: [started], timeout: 5)
        try await signIn.signOut()
        XCTAssertNil(store.load())
        await fixture.resumeRefresh()
        do {
            _ = try await refresh.value
            XCTFail("Late refresh reactivated a signed-out session")
        } catch JesterError.signedOut {}
        let revoked = await fixture.revoked
        XCTAssertEqual(revoked, ["refresh-0", "refresh-1"])
        XCTAssertNil(store.load())
    }

    func testUnauthorizedOnboardingRefreshesOnceAndExpiresOnRepeated401() async throws {
        for rejectAll in [false, true] {
            let fixture = OAuthFixture()
            let store = TestCredentialStore()
            await fixture.configure(rejectOriginalAccess: true, rejectAllAccess: rejectAll)
            let onboarding = NativeOnboarding(signIn: adapter(fixture, store: store), transport: fixture)
            await onboarding.connect()
            let requests = await fixture.requests.filter { $0.url?.path == "/api/me" }
            XCTAssertEqual(requests.map { $0.value(forHTTPHeaderField: "Authorization") },
                           ["Bearer original-access", "Bearer new-access-1"])
            if rejectAll {
                XCTAssertEqual(onboarding.status, .failed(JesterError.signedOut.localizedDescription))
                XCTAssertNil(store.load())
            } else {
                XCTAssertEqual(onboarding.status, .ready)
                XCTAssertEqual(store.load()?.refreshToken, "refresh-1")
            }
        }
    }

    func testDraftCreationReplaysIdenticalBodyOnlyAfter401() async throws {
        let fixture = OAuthFixture()
        let session = try await adapter(fixture, store: TestCredentialStore()).signIn()
        await fixture.configure(rejectOriginalAccess: true)
        let api = JesterAPI(session: session, transport: fixture)
        let draft = try await api.createDraft(memeIDs: [Fixture.memeID])
        XCTAssertEqual(draft.id, Fixture.draftID)
        let requests = await fixture.requests.filter { $0.url?.path == "/api/posts" }
        XCTAssertEqual(requests.map { $0.httpMethod }, ["POST", "POST"])
        XCTAssertEqual(requests.map { $0.value(forHTTPHeaderField: "Authorization") },
                       ["Bearer original-access", "Bearer new-access-1"])
        XCTAssertNotNil(requests.first?.httpBody)
        XCTAssertEqual(requests.first?.httpBody, requests.last?.httpBody)
    }

    func testInvalidRefreshClearsSavedSession() async throws {
        let fixture = OAuthFixture()
        let store = TestCredentialStore()
        await fixture.configure(rejectOriginalAccess: true, rejectRefresh: true)
        let onboarding = NativeOnboarding(signIn: adapter(fixture, store: store), transport: fixture)
        await onboarding.connect()
        XCTAssertEqual(onboarding.status, .failed(JesterError.signedOut.localizedDescription))
        XCTAssertNil(store.load())
        let requests = await fixture.requests.filter { $0.url?.path == "/api/me" }
        XCTAssertEqual(requests.count, 1)
    }

    private func rotated(_ access: String, _ refresh: String, expiresAt: Date = .distantFuture,
                         subject: String = "oidc-user") -> OIDCCredentials {
        OIDCCredentials(accessToken: access, refreshToken: refresh, idToken: nil, expiresAt: expiresAt, subject: subject)
    }

    func testSessionAdoptsCredentialsAnotherProcessRotated() async throws {
        let fixture = OAuthFixture()
        let store = TestCredentialStore()
        let session = try await adapter(fixture, store: store).signIn()
        // The share extension refreshed and stored a new pair.
        store.save(rotated("other-access", "refresh-other"))
        let token = try await session.tokens.accessToken(replacing: "original-access")
        XCTAssertEqual(token, "other-access")
        let refreshes = await fixture.refreshes
        XCTAssertEqual(refreshes, 0)
        XCTAssertEqual(store.load()?.refreshToken, "refresh-other")
    }

    func testShareRestoreRefreshesWithoutBrowserAndKeepsRefreshToken() async throws {
        let fixture = OAuthFixture()
        let store = TestCredentialStore()
        let appSession = try await adapter(fixture, store: store).signIn()
        var configuration = NativeAuthConfiguration()
        configuration.publicClientID = OAuthFixture.clientID
        let oauth = try XCTUnwrap(configuration.oidcClient(transport: fixture))
        let extensionTokens = try XCTUnwrap(NativeTokenSession.restore(oauth: oauth, store: store))

        await fixture.configure(omitRefreshReplacement: true)
        let refreshed = try await extensionTokens.accessToken(replacing: "original-access")
        XCTAssertEqual(refreshed, "new-access-1")
        XCTAssertEqual(store.load()?.refreshToken, "refresh-0")

        let adopted = try await appSession.tokens.accessToken(replacing: "original-access")
        XCTAssertEqual(adopted, refreshed)
        let refreshes = await fixture.refreshes
        XCTAssertEqual(refreshes, 1)
    }

    func testTransientRefreshFailureKeepsSavedSession() async throws {
        let fixture = OAuthFixture()
        let store = TestCredentialStore()
        let session = try await adapter(fixture, store: store).signIn()
        await fixture.configure(transientRefreshFailure: true)
        do {
            _ = try await session.tokens.accessToken(replacing: "original-access")
            XCTFail("Accepted a failed exchange")
        } catch NativeAuthError.unavailable {}
        XCTAssertEqual(store.load()?.refreshToken, "refresh-0")
        let retained = try await session.tokens.accessToken(replacing: nil)
        XCTAssertEqual(retained, "original-access")
    }

    func testExpiredStoredRotationRefreshesWithTheStoredToken() async throws {
        let fixture = OAuthFixture()
        let store = TestCredentialStore()
        var configuration = NativeAuthConfiguration()
        configuration.publicClientID = OAuthFixture.clientID
        let oauth = try XCTUnwrap(configuration.oidcClient(transport: fixture))
        store.save(rotated("stored-access", "refresh-0", expiresAt: .distantPast))
        let tokens = NativeTokenSession(credentials: rotated("stale-access", "refresh-stale", expiresAt: .distantPast),
                                        oauth: oauth, store: store)
        let token = try await tokens.accessToken(replacing: nil)
        XCTAssertEqual(token, "new-access-1")
        XCTAssertEqual(store.load()?.refreshToken, "refresh-1")
    }

    func testRejectedRefreshAdoptsAConcurrentRotation() async throws {
        let fixture = OAuthFixture()
        let store = TestCredentialStore()
        let session = try await adapter(fixture, store: store).signIn()
        let started = expectation(description: "refresh awaiting response")
        await fixture.configure(rejectRefresh: true, pauseRefresh: started)
        let refresh = Task { try await session.tokens.accessToken(replacing: "original-access") }
        await fulfillment(of: [started], timeout: 5)
        // The other process wins the rotation, so this exchange gets invalid_grant.
        store.save(rotated("other-access", "refresh-other"))
        await fixture.resumeRefresh()
        let token = try await refresh.value
        XCTAssertEqual(token, "other-access")
        XCTAssertEqual(store.load()?.refreshToken, "refresh-other")
        let revoked = await fixture.revoked
        XCTAssertTrue(revoked.isEmpty)
        let next = try await session.tokens.accessToken(replacing: nil)
        XCTAssertEqual(next, "other-access")
    }

    func testInFlightRefreshCannotOverwriteAnotherUsersSession() async throws {
        for rejected in [false, true] {
            let fixture = OAuthFixture()
            let store = TestCredentialStore()
            let signIn = adapter(fixture, store: store)
            let session = try await signIn.signIn()
            let started = expectation(description: "refresh awaiting response")
            await fixture.configure(rejectRefresh: rejected, pauseRefresh: started)
            let refresh = Task { try await session.tokens.accessToken(replacing: "original-access") }
            await fulfillment(of: [started], timeout: 5)
            store.save(rotated("other-access", "other-refresh", subject: "other-user"))

            await fixture.resumeRefresh()
            do {
                _ = try await refresh.value
                XCTFail("Refresh revived a replaced session")
            } catch JesterError.signedOut {}
            try await signIn.signOut()
            XCTAssertEqual(store.load()?.refreshToken, "other-refresh")
            let revoked = await fixture.revoked
            XCTAssertEqual(revoked, rejected ? [] : ["refresh-1"])
        }
    }

    func testSignOutElsewhereEndsTheSessionWithoutRefreshing() async throws {
        for replacement in [nil, rotated("someone-else", "refresh-else", subject: "other-user")] {
            let fixture = OAuthFixture()
            let store = TestCredentialStore()
            let session = try await adapter(fixture, store: store).signIn()
            store.clear()
            if let replacement { store.save(replacement) }
            do {
                _ = try await session.tokens.accessToken(replacing: "original-access")
                XCTFail("Session outlived sign-out in another process")
            } catch JesterError.signedOut {}
            let refreshes = await fixture.refreshes
            XCTAssertEqual(refreshes, 0)
            XCTAssertEqual(store.load()?.refreshToken, replacement?.refreshToken)
        }
    }

    func testMediaRefreshesBearerAndUsesFreshBucketRequest() async throws {
        let fixture = OAuthFixture()
        let session = try await adapter(fixture, store: TestCredentialStore()).signIn()
        await fixture.configure(rejectOriginalAccess: true)
        let api = JesterAPI(session: session, transport: fixture)
        let path = "/api/memes/\(Fixture.memeID)/media/thumb"
        let data = try await api.media(path)
        XCTAssertEqual(data, Data("image-data".utf8))
        let requests = await fixture.requests
        XCTAssertEqual(requests.filter { $0.url?.path == path }.map { $0.value(forHTTPHeaderField: "Authorization") },
                       ["Bearer original-access", "Bearer new-access-1"])
        for destination in ["https://\(OAuthFixture.mediaHost).other.invalid/object",
                            "https://\(OAuthFixture.mediaHost):444/object",
                            "https://user@\(OAuthFixture.mediaHost)/object",
                            "http://\(OAuthFixture.mediaHost)/object"] {
            await fixture.configureMedia(redirect: destination)
            do {
                _ = try await api.media(path)
                XCTFail("Followed an unexpected media destination")
            } catch JesterError.mediaUnavailable {}
        }
        let storage = await fixture.requests.filter { $0.url?.host == OAuthFixture.mediaHost }
        XCTAssertEqual(storage.count, 1)
        XCTAssertEqual(storage.first?.url?.query, "X-Amz-Signature=fixture")

        await fixture.configureMedia(redirect: "https://\(OAuthFixture.mediaHost)/object", storageStatus: 302)
        do {
            _ = try await api.media(path)
            XCTFail("Accepted a second media redirect")
        } catch JesterError.mediaUnavailable {}
        let allStorage = await fixture.requests.filter { $0.url?.host == OAuthFixture.mediaHost }
        XCTAssertEqual(allStorage.count, 2)
    }
}
