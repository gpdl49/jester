import Foundation
import Security

protocol NativeCredentialStore: Sendable {
    func load() throws -> NativeCredentials?
    func save(_ credentials: NativeCredentials) throws
    func clear() throws
}

/// Credentials live in the `<team>.xyz.vidur.jester.shared` Keychain access
/// group so the app and its share extension use one session.
struct KeychainCredentialStore: NativeCredentialStore {
    static let sharedGroup = "xyz.vidur.jester.shared"

    let account: String
    let accessGroup: String?

    init(account: String, accessGroup: String? = KeychainCredentialStore.sharedAccessGroup) {
        self.account = account
        self.accessGroup = accessGroup
    }

    init(configuration: NativeAuthConfiguration) {
        self.init(account: "\(configuration.issuer.absoluteString)/\(configuration.publicClientID ?? "")")
    }

    /// The explicit shared group with this build's team prefix. Items added
    /// without a group go to the first entitled group, which names the prefix.
    static let sharedAccessGroup: String? = {
        let probe: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "xyz.vidur.jester.access-group-probe",
            kSecAttrAccount: "probe",
            kSecAttrSynchronizable: false
        ]
        var result: CFTypeRef?
        var status = SecItemCopyMatching(probe.merging([kSecReturnAttributes: true]) { $1 } as CFDictionary, &result)
        if status == errSecItemNotFound {
            status = SecItemAdd(probe.merging([kSecReturnAttributes: true,
                                               kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 }
                                as CFDictionary, &result)
        }
        guard status == errSecSuccess, let group = (result as? [String: Any])?[kSecAttrAccessGroup as String] as? String
        else { return nil }
        return sharedGroup(from: group)
    }()

    static func sharedGroup(from group: String) -> String? {
        if group.hasSuffix(sharedGroup) { return group }
        let prefix = group.prefix { $0 != "." }
        guard prefix.count == 10, prefix.allSatisfy({ $0.isUppercase || $0.isNumber }), group.count > 11 else { return nil }
        return "\(prefix).\(sharedGroup)"
    }

    private func query(group: String?) -> [CFString: Any] {
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "xyz.vidur.jester.native-sign-in",
            kSecAttrAccount: account,
            kSecAttrSynchronizable: false
        ]
        if let group { query[kSecAttrAccessGroup] = group }
        return query
    }

    /// Runs against the shared group. A build signed without the shared group
    /// entitlement falls back to the app's own default group.
    private func perform(_ operation: ([CFString: Any]) -> OSStatus) -> OSStatus {
        let status = operation(query(group: accessGroup))
        guard status == errSecMissingEntitlement, accessGroup != nil else { return status }
        return operation(query(group: nil))
    }

    func load() throws -> NativeCredentials? {
        var value: CFTypeRef?
        let status = perform { query in
            var request = query
            request[kSecReturnData] = true
            request[kSecMatchLimit] = kSecMatchLimitOne
            return SecItemCopyMatching(request as CFDictionary, &value)
        }
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw NativeAuthError.storage(status) }
        guard let data = value as? Data, let credentials = try? JSONDecoder().decode(NativeCredentials.self, from: data)
        else { throw NativeAuthError.storage(errSecDecode) }
        return credentials
    }

    func save(_ credentials: NativeCredentials) throws {
        let value: [CFString: Any] = [
            kSecValueData: try JSONEncoder().encode(credentials),
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let status = perform { query in
            let status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
            guard status == errSecItemNotFound else { return status }
            return SecItemAdd(query.merging(value) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw NativeAuthError.storage(status) }
    }

    func clear() throws {
        let status = perform { SecItemDelete($0 as CFDictionary) }
        guard status == errSecSuccess || status == errSecItemNotFound else { throw NativeAuthError.storage(status) }
    }
}

/// Serializes refresh within one process. The app and the share extension
/// share stored credentials and a rotating refresh token, so the session
/// re-reads storage before refreshing and after a rejected refresh.
actor NativeTokenSession: AccessTokenProviding {
    private let oauth: NativeOAuth
    private let store: any NativeCredentialStore
    private var credentials: NativeCredentials?
    private var inFlight: Task<NativeCredentials, Error>?

    init(credentials: NativeCredentials, oauth: NativeOAuth, store: any NativeCredentialStore) {
        self.credentials = credentials
        self.oauth = oauth
        self.store = store
    }

    func accessToken(replacing rejectedToken: String?) async throws -> String {
        guard let current = credentials else { throw JesterError.signedOut }
        if let inFlight { return try await token(from: inFlight) }
        if isUsable(current, rejecting: rejectedToken) { return current.accessToken }
        let flight = Task { try await refresh(current, rejecting: rejectedToken) }
        inFlight = flight
        return try await token(from: flight)
    }

    private func isUsable(_ credentials: NativeCredentials, rejecting rejectedToken: String?) -> Bool {
        rejectedToken != credentials.accessToken && credentials.expiresAt.timeIntervalSince(oauth.now()) > 30
    }

    private enum Stored {
        case unchanged
        case rotated(NativeCredentials)
        case removed
    }

    /// Compares storage with the refresh token this session holds. Another
    /// process may have rotated it, signed out, or signed in as someone else.
    private func stored(comparedWith current: NativeCredentials) -> Stored {
        let stored: NativeCredentials?
        do { stored = try store.load() } catch { return .unchanged }
        guard let stored else { return .removed }
        if stored.refreshToken == current.refreshToken { return .unchanged }
        return stored.subject == current.subject ? .rotated(stored) : .removed
    }

    private func token(from flight: Task<NativeCredentials, Error>) async throws -> String {
        let replacement = try await flight.value
        try Task.checkCancellation()
        guard credentials != nil else { throw JesterError.signedOut }
        return replacement.accessToken
    }

    private func refresh(_ held: NativeCredentials, rejecting rejectedToken: String?) async throws -> NativeCredentials {
        defer { inFlight = nil }
        var current = held
        switch stored(comparedWith: held) {
        case .unchanged: break
        case .removed:
            // Another process signed out. Its storage is not this session's to clear.
            credentials = nil
            throw JesterError.signedOut
        case .rotated(let newer):
            credentials = newer
            if isUsable(newer, rejecting: rejectedToken) { return newer }
            current = newer
        }

        let replacement: NativeCredentials
        do {
            replacement = try await oauth.refresh(current)
        } catch JesterError.signedOut {
            // The other process can rotate the token between the read above and
            // this exchange. Adopt its credentials instead of signing out.
            if credentials != nil, case .rotated(let newer) = stored(comparedWith: current) {
                credentials = newer
                return newer
            }
            if credentials != nil {
                credentials = nil
                // The expiration handler also clears storage and reports any failure.
                try? store.clear()
            }
            throw JesterError.signedOut
        }

        // Allow an exchange already sent at logout to return so a rotated
        // token can be revoked. An inactive session can never write Keychain.
        guard credentials != nil else {
            await oauth.revoke(replacement.refreshToken)
            throw JesterError.signedOut
        }
        do {
            try store.save(replacement)
        } catch {
            credentials = nil
            await oauth.revoke(replacement.refreshToken)
            throw JesterError.signedOut
        }
        credentials = replacement
        return replacement
    }

    func signOut() async throws {
        let token = credentials?.refreshToken
        credentials = nil
        do {
            try store.clear()
        } catch {
            if let token { await oauth.revoke(token) }
            throw error
        }
        if let token { await oauth.revoke(token) }
    }
}

@MainActor
protocol NativeAuthBrowser {
    func open(_ url: URL, callbackScheme: String) async throws -> URL
}

@MainActor
final class OAuthNativeSignIn: NativeSignIn {
    private let oauth: NativeOAuth?
    private let store: any NativeCredentialStore
    private let browser: any NativeAuthBrowser
    private var active: NativeTokenSession?

    var isAvailable: Bool { oauth != nil }

    init(configuration: NativeAuthConfiguration, transport: any HTTPTransport,
         store: any NativeCredentialStore, browser: any NativeAuthBrowser) {
        oauth = configuration.publicClientID.map {
            NativeOAuth(configuration: configuration, clientID: $0, transport: transport)
        }
        self.store = store
        self.browser = browser
    }

    func restore() async throws -> JesterSession? {
        guard let oauth, let credentials = try store.load() else { return nil }
        return activate(credentials, oauth: oauth)
    }

    func signIn() async throws -> JesterSession {
        guard let oauth, let scheme = oauth.configuration.callback.scheme else { throw NativeAuthError.configuration }
        let authorization = try oauth.authorization()
        let callback = try await browser.open(authorization.url, callbackScheme: scheme)
        try Task.checkCancellation()
        let credentials = try await oauth.exchange(callback, authorization: authorization)
        do {
            try Task.checkCancellation()
            try store.save(credentials)
        } catch {
            await oauth.revoke(credentials.refreshToken)
            throw error
        }
        return activate(credentials, oauth: oauth)
    }

    func signOut() async throws {
        if let active {
            self.active = nil
            try await active.signOut()
        } else {
            try store.clear()
        }
    }

    private func activate(_ credentials: NativeCredentials, oauth: NativeOAuth) -> JesterSession {
        let tokens = NativeTokenSession(credentials: credentials, oauth: oauth, store: store)
        active = tokens
        return JesterSession(origin: oauth.configuration.origin, mediaHost: oauth.configuration.mediaHost,
                             tokens: tokens, subject: credentials.subject)
    }
}
