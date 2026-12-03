import SwiftUI

@main
struct JesterApp: App {
    @State private var onboarding = NativeOnboarding(signIn: OAuthNativeSignIn(), transport: URLSessionTransport())

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-fixture-workspace") {
                FixtureWorkspaceView()
            } else {
                SessionView(onboarding: onboarding)
            }
            #else
            SessionView(onboarding: onboarding)
            #endif
        }
    }
}

#if DEBUG
private struct FixtureWorkspaceView: View {
    @State private var workspace = Fixture.workspace()
    var body: some View { WorkspaceView(workspace: workspace) }
}
#endif

@MainActor
@Observable
final class NativeOnboarding {
    enum Status: Equatable {
        case signedOut, loading, denied, failed(String), cleanupFailed(String), ready
    }

    let signIn: any NativeSignIn
    private let transport: any HTTPTransport
    private(set) var status: Status = .signedOut
    private(set) var workspace: Workspace?
    private(set) var sessionID: UUID?
    private var attemptedRestore = false
    private var pendingSession: JesterSession?
    var hasPendingSession: Bool { pendingSession != nil }

    init(signIn: any NativeSignIn, transport: any HTTPTransport) {
        self.signIn = signIn
        self.transport = transport
    }

    func restore() async {
        guard !attemptedRestore else { return }
        attemptedRestore = true
        await connect(restoring: true)
    }

    func connect(restoring: Bool = false) async {
        guard status != .loading, workspace == nil, signIn.isAvailable else { return }
        status = .loading
        do {
            let session: JesterSession?
            if let pendingSession { session = pendingSession }
            else if restoring { session = try await signIn.restore() }
            else { session = try await signIn.signIn() }
            guard let session else {
                status = .signedOut
                return
            }
            pendingSession = session
            let id = UUID()
            sessionID = id
            let api = JesterAPI(session: session, transport: transport) { [weak self] in
                await self?.expire(id)
            }
            let viewer = try await api.me()
            guard sessionID == id else { return }
            workspace = Workspace(api: api, viewer: viewer)
            status = .ready
        } catch is CancellationError {
            status = .signedOut
        } catch JesterError.rejected(403, _, _) {
            await disconnect(to: .denied)
        } catch JesterError.signedOut {
            if status == .loading { await disconnect(to: .failed(JesterError.signedOut.localizedDescription)) }
        } catch {
            status = .failed(error.localizedDescription)
        }
    }

    func signOut() async {
        await disconnect(to: .signedOut)
    }

    private func expire(_ id: UUID) async {
        guard sessionID == id else { return }
        await disconnect(to: .failed(JesterError.signedOut.localizedDescription))
    }

    private func disconnect(to next: Status) async {
        status = .loading
        sessionID = nil
        workspace = nil
        pendingSession = nil
        do {
            try await signIn.signOut()
            status = next
        } catch {
            status = .cleanupFailed(error.localizedDescription)
        }
    }
}

private struct SessionView: View {
    let onboarding: NativeOnboarding

    var body: some View {
        Group {
            if let workspace = onboarding.workspace, let id = onboarding.sessionID {
                WorkspaceView(workspace: workspace, onSignOut: { Task { await onboarding.signOut() } })
                    .id(id)
            } else {
                ContentUnavailableView {
                    if onboarding.status == .denied {
                        Label("Access Denied", systemImage: "lock")
                    } else {
                        Label("Jester", systemImage: "calendar")
                    }
                } description: {
                    switch onboarding.status {
                    case .denied:
                        Text("Your account does not have access to Jester.")
                    case .failed(let message), .cleanupFailed(let message):
                        Text(message)
                    default:
                        Text(onboarding.signIn.isAvailable
                            ? "Sign in to manage your drafts and queue."
                            : NativeAuthError.configuration.localizedDescription)
                    }
                } actions: {
                    if onboarding.status == .loading {
                        ProgressView()
                    } else if case .cleanupFailed = onboarding.status {
                        Button("Retry Sign Out") { Task { await onboarding.signOut() } }
                            .buttonStyle(.borderedProminent)
                    } else if onboarding.signIn.isAvailable {
                        if onboarding.hasPendingSession {
                            Button("Retry") { Task { await onboarding.connect() } }
                                .buttonStyle(.borderedProminent)
                            Button("Sign Out") { Task { await onboarding.signOut() } }
                        } else {
                            Button(onboarding.status == .denied ? "Sign In Again" : "Sign In") {
                                Task { await onboarding.connect() }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }
            }
        }
        .onAppear { Task { await onboarding.restore() } }
    }
}
