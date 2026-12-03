import AuthenticationServices
import UIKit

// App-only: interactive sign-in presents from the active window scene, which
// app extensions cannot access. The share extension only restores sessions.

extension OAuthNativeSignIn {
    convenience init(configuration: NativeAuthConfiguration = NativeAuthConfiguration()) {
        self.init(configuration: configuration, transport: URLSessionTransport(),
                  store: KeychainCredentialStore(configuration: configuration),
                  browser: SystemAuthBrowser())
    }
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
