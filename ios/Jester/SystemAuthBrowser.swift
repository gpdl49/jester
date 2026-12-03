import AuthenticationServices
import SharedOIDC
import UIKit

// App-only: interactive sign-in presents from the active window scene, which
// app extensions cannot access. The share extension only restores sessions.

@MainActor
final class OAuthNativeSignIn: NativeSignIn {
    private let configuration: NativeAuthConfiguration
    private let oauth: OIDCClient?
    private let store: any NativeCredentialStore
    private let browser: any OIDCBrowser
    private var active: NativeTokenSession?

    var isAvailable: Bool { oauth != nil }

    init(configuration: NativeAuthConfiguration, transport: any HTTPTransport,
         store: any NativeCredentialStore, browser: any OIDCBrowser) {
        self.configuration = configuration
        oauth = configuration.oidcClient(transport: transport)
        self.store = store
        self.browser = browser
    }

    convenience init(configuration: NativeAuthConfiguration = NativeAuthConfiguration()) {
        self.init(configuration: configuration, transport: URLSessionTransport(),
                  store: KeychainCredentialStore(configuration: configuration),
                  browser: SystemAuthBrowser())
    }

    func restore() async throws -> JesterSession? {
        guard let oauth, let tokens = try NativeTokenSession.restore(oauth: oauth, store: store) else { return nil }
        active = tokens
        return tokens.session(configuration: configuration)
    }

    func signIn() async throws -> JesterSession {
        guard let oauth else { throw NativeAuthError.configuration }
        let credentials: OIDCCredentials
        do {
            credentials = try await oauth.signIn(using: browser)
        } catch let error as OIDCError {
            throw error.jesterError
        }
        guard let refreshToken = credentials.refreshToken else { throw NativeAuthError.invalidResponse }
        do {
            try Task.checkCancellation()
            try store.save(credentials)
        } catch {
            try? await oauth.revoke(refreshToken: refreshToken)
            throw error
        }
        let tokens = NativeTokenSession(credentials: credentials, oauth: oauth, store: store)
        active = tokens
        return tokens.session(configuration: configuration)
    }

    func signOut() async throws {
        if let active {
            self.active = nil
            try await active.signOut()
        } else {
            try store.clear()
        }
    }
}

@MainActor
final class SystemAuthBrowser: NSObject, OIDCBrowser, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var anchor: ASPresentationAnchor?
    private var callback: CheckedContinuation<URL, Error>?
    private var attempt: UUID?

    func authenticate(url: URL, callbackScheme: String) async throws -> URL {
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
                    finish(id, with: .failure(OIDCError.cancelled))
                    return
                }
                let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { url, error in
                    let result: Result<URL, Error>
                    if let url {
                        result = .success(url)
                    } else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                        result = .failure(OIDCError.cancelled)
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
                self.finish(id, with: .failure(OIDCError.cancelled))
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
