import AuthenticationServices
import Foundation
import Security
import UIKit

protocol NativeCredentialStore: Sendable {
    func load() throws -> NativeCredentials?
    func save(_ credentials: NativeCredentials) throws
    func clear() throws
}

struct KeychainCredentialStore: NativeCredentialStore {
    let account: String

    private var query: [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "xyz.vidur.jester.native-sign-in",
            kSecAttrAccount: account,
            kSecAttrSynchronizable: false
        ]
    }

    func load() throws -> NativeCredentials? {
        var request = query
        request[kSecReturnData] = true
        request[kSecMatchLimit] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &value)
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
        var status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(value) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw NativeAuthError.storage(status) }
    }

    func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw NativeAuthError.storage(status) }
    }
}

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
        if rejectedToken != current.accessToken, current.expiresAt.timeIntervalSince(oauth.now()) > 30 {
            return current.accessToken
        }
        let flight = Task { try await refresh(current) }
        inFlight = flight
        return try await token(from: flight)
    }

    private func token(from flight: Task<NativeCredentials, Error>) async throws -> String {
        let replacement = try await flight.value
        try Task.checkCancellation()
        guard credentials != nil else { throw JesterError.signedOut }
        return replacement.accessToken
    }

    private func refresh(_ current: NativeCredentials) async throws -> NativeCredentials {
        defer { inFlight = nil }
        let replacement: NativeCredentials
        do {
            replacement = try await oauth.refresh(current)
        } catch JesterError.signedOut {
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
final class SystemAuthBrowser: NSObject, NativeAuthBrowser, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var anchor: ASPresentationAnchor?
    private var callback: CheckedContinuation<URL, Error>?
    private var attempt: UUID?

    func open(_ url: URL, callbackScheme: String) async throws -> URL {
        guard session == nil,
              let window = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive && $0.keyWindow != nil })?.keyWindow
        else { throw NativeAuthError.unavailable }

        let id = UUID()
        attempt = id
        anchor = window
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                callback = continuation
                if Task.isCancelled {
                    finish(id, with: .failure(CancellationError()))
                    return
                }
                let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { url, error in
                    let result: Result<URL, Error>
                    if let url {
                        result = .success(url)
                    } else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                        result = .failure(CancellationError())
                    } else {
                        result = .failure(NativeAuthError.unavailable)
                    }
                    Task { @MainActor in self.finish(id, with: result) }
                }
                session.presentationContextProvider = self
                // App sign-out is independent of a shared browser SSO session.
                session.prefersEphemeralWebBrowserSession = true
                self.session = session
                if !session.start() { finish(id, with: .failure(NativeAuthError.unavailable)) }
            }
        } onCancel: {
            Task { @MainActor in
                guard self.attempt == id else { return }
                self.session?.cancel()
                self.finish(id, with: .failure(CancellationError()))
            }
        }
    }

    private func finish(_ id: UUID, with result: Result<URL, Error>) {
        guard attempt == id, let callback else { return }
        self.callback = nil
        attempt = nil
        session = nil
        anchor = nil
        callback.resume(with: result)
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        anchor!
    }
}

@MainActor
final class OAuthNativeSignIn: NativeSignIn {
    private let oauth: NativeOAuth?
    private let store: any NativeCredentialStore
    private let browser: any NativeAuthBrowser
    private var active: NativeTokenSession?

    var isAvailable: Bool { oauth != nil }

    convenience init(configuration: NativeAuthConfiguration = NativeAuthConfiguration()) {
        self.init(configuration: configuration, transport: URLSessionTransport(),
                  store: KeychainCredentialStore(account: "\(configuration.issuer.absoluteString)/\(configuration.publicClientID ?? "")"),
                  browser: SystemAuthBrowser())
    }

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
