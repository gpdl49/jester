import SwiftUI

@main
struct JesterApp: App {
    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-fixture-workspace") {
                FixtureWorkspaceView()
            } else {
                sessionView
            }
            #else
            sessionView
            #endif
        }
    }

    private var sessionView: some View {
        SessionView(signIn: PendingNativeSignIn(configuration: NativeAuthConfiguration()))
    }
}

#if DEBUG
private struct FixtureWorkspaceView: View {
    @State private var workspace = Fixture.workspace()
    var body: some View { WorkspaceView(workspace: workspace) }
}
#endif

private struct SessionView: View {
    let signIn: any NativeSignIn
    @State private var workspace: Workspace?
    @State private var sessionID: UUID?
    @State private var loading = false
    @State private var message: String?

    var body: some View {
        Group {
            if let workspace, let sessionID {
                WorkspaceView(workspace: workspace, onSignOut: { Task { await signOut() } })
                    .id(sessionID)
            } else {
                ContentUnavailableView {
                    Label("Jester", systemImage: "calendar")
                } description: {
                    Text(message ?? (signIn.isAvailable
                        ? "Sign in to manage your drafts and queue."
                        : "Native sign-in is awaiting integration."))
                } actions: {
                    if loading {
                        ProgressView("Signing in")
                    } else if signIn.isAvailable {
                        Button("Sign In") { Task { await connect(restore: false) } }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .task { await connect(restore: true) }
    }

    private func connect(restore: Bool) async {
        guard !loading, signIn.isAvailable else { return }
        loading = true
        defer { loading = false }
        do {
            let session: JesterSession?
            if restore { session = try await signIn.restore() }
            else { session = try await signIn.signIn() }
            if let session {
                let id = UUID()
                sessionID = id
                let api = JesterAPI(session: session, transport: URLSessionTransport()) {
                    await expire(id)
                }
                _ = try await api.me()
                try Task.checkCancellation()
                guard sessionID == id else { return }
                workspace = Workspace(api: api)
                message = nil
            }
        } catch {
            if !Task.isCancelled { message = error.localizedDescription }
        }
    }

    @MainActor
    private func expire(_ id: UUID) async {
        guard sessionID == id else { return }
        message = JesterError.signedOut.localizedDescription
        await signOut()
    }

    private func signOut() async {
        loading = true
        sessionID = nil
        workspace = nil
        await signIn.signOut()
        loading = false
    }
}
