import Foundation
import Security
import SharedOIDC

enum NativeAuthError: LocalizedError {
    case configuration, invalidCallback, invalidIdentity, invalidResponse, unavailable
    case storage(OSStatus)

    var errorDescription: String? {
        switch self {
        case .configuration: "This build is missing its Jester sign-in configuration."
        case .invalidCallback, .invalidIdentity: "Jester could not verify your sign-in. Try again."
        case .invalidResponse, .unavailable: "Jester could not reach sign-in or received an unexpected response. Try again."
        case .storage: "Jester could not access its saved sign-in on this device. Try again."
        }
    }
}

protocol NativeCredentialStore: Sendable {
    func load() throws -> OIDCCredentials?
    func save(_ credentials: OIDCCredentials) throws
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
            kSecAttrService: "xyz.vidur.jester.native-sign-in.v2",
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

    func load() throws -> OIDCCredentials? {
        var value: CFTypeRef?
        let status = perform { query in
            var request = query
            request[kSecReturnData] = true
            request[kSecMatchLimit] = kSecMatchLimitOne
            return SecItemCopyMatching(request as CFDictionary, &value)
        }
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw NativeAuthError.storage(status) }
        guard let data = value as? Data, let credentials = try? JSONDecoder().decode(OIDCCredentials.self, from: data)
        else { throw NativeAuthError.storage(errSecDecode) }
        return credentials
    }

    func save(_ credentials: OIDCCredentials) throws {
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
    private let oauth: OIDCClient
    private nonisolated let subject: String
    private let store: any NativeCredentialStore
    private var credentials: OIDCCredentials?
    private var inFlight: Task<OIDCCredentials, Error>?

    init(credentials: OIDCCredentials, oauth: OIDCClient, store: any NativeCredentialStore) {
        self.credentials = credentials
        self.oauth = oauth
        self.store = store
        subject = credentials.subject
    }

    static func restore(oauth: OIDCClient, store: any NativeCredentialStore) throws -> NativeTokenSession? {
        guard let credentials = try store.load() else { return nil }
        return NativeTokenSession(credentials: credentials, oauth: oauth, store: store)
    }

    nonisolated func session(configuration: NativeAuthConfiguration) -> JesterSession {
        JesterSession(origin: configuration.origin, mediaHost: configuration.mediaHost, tokens: self, subject: subject)
    }

    func accessToken(replacing rejectedToken: String?) async throws -> String {
        guard let current = credentials else { throw JesterError.signedOut }
        if let inFlight { return try await token(from: inFlight) }
        if isUsable(current, rejecting: rejectedToken) { return current.accessToken }
        let flight = Task { try await refresh(current, rejecting: rejectedToken) }
        inFlight = flight
        return try await token(from: flight)
    }

    private func isUsable(_ credentials: OIDCCredentials, rejecting rejectedToken: String?) -> Bool {
        rejectedToken != credentials.accessToken && credentials.expiresAt.timeIntervalSinceNow > 30
    }

    private enum Stored {
        case unchanged
        case updated(OIDCCredentials)
        case removed
    }

    /// Compare both tokens because an exchange can update only the access
    /// token. A different subject means another session owns the stored item.
    private func stored(comparedWith current: OIDCCredentials) -> Stored {
        let stored: OIDCCredentials?
        do { stored = try store.load() } catch { return .unchanged }
        guard let stored, stored.subject == current.subject else { return .removed }
        if stored.refreshToken == current.refreshToken && stored.accessToken == current.accessToken { return .unchanged }
        return .updated(stored)
    }

    private func token(from flight: Task<OIDCCredentials, Error>) async throws -> String {
        let replacement = try await flight.value
        try Task.checkCancellation()
        guard credentials != nil else { throw JesterError.signedOut }
        return replacement.accessToken
    }

    private func refresh(_ held: OIDCCredentials, rejecting rejectedToken: String?) async throws -> OIDCCredentials {
        defer { inFlight = nil }
        var current = held
        switch stored(comparedWith: held) {
        case .unchanged: break
        case .removed:
            // Another process signed out. Its storage is not this session's to clear.
            credentials = nil
            throw JesterError.signedOut
        case .updated(let newer):
            credentials = newer
            if isUsable(newer, rejecting: rejectedToken) { return newer }
            current = newer
        }

        let replacement: OIDCCredentials
        do {
            replacement = try await oauth.refresh(current)
        } catch OIDCError.invalidGrant {
            // The other process can rotate the token between the read above and
            // this exchange. Adopt its credentials instead of signing out.
            if credentials != nil {
                switch stored(comparedWith: current) {
                case .updated(let newer):
                    credentials = newer
                    return newer
                case .unchanged:
                    // The expiration handler also clears storage and reports any failure.
                    try? store.clear()
                case .removed:
                    break
                }
                credentials = nil
            }
            throw JesterError.signedOut
        } catch let error as OIDCError {
            throw error.jesterError
        }

        // Allow an exchange already sent at logout to return so a rotated
        // token can be revoked. An inactive session can never write Keychain.
        guard credentials != nil else {
            await revoke(replacement.refreshToken)
            throw JesterError.signedOut
        }
        if case .removed = stored(comparedWith: current) {
            credentials = nil
            await revoke(replacement.refreshToken)
            throw JesterError.signedOut
        }
        do {
            try store.save(replacement)
        } catch {
            credentials = nil
            await revoke(replacement.refreshToken)
            throw JesterError.signedOut
        }
        credentials = replacement
        return replacement
    }

    func signOut() async throws {
        var token = credentials?.refreshToken
        credentials = nil
        do {
            if let stored = try? store.load() {
                guard stored.subject == subject else { return }
                token = stored.refreshToken ?? token
            }
            try store.clear()
        } catch {
            await revoke(token)
            throw error
        }
        await revoke(token)
    }

    private func revoke(_ token: String?) async {
        if let token { try? await oauth.revoke(refreshToken: token) }
    }
}

extension OIDCError {
    var jesterError: any Error {
        switch self {
        case .cancelled: CancellationError()
        case .invalidConfiguration: NativeAuthError.configuration
        case .invalidCallback: NativeAuthError.invalidCallback
        case .invalidIdentity: NativeAuthError.invalidIdentity
        default: NativeAuthError.unavailable
        }
    }
}
