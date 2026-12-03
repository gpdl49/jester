import SwiftUI

struct QueueView: View {
    let workspace: Workspace
    @Environment(\.openRoute) private var openRoute
    @Environment(\.selectedRoute) private var selectedRoute
    @Environment(\.scenePhase) private var scenePhase
    @State private var creating = false
    @State private var draftPicker = false

    var body: some View {
        List {
            if let error = workspace.queueError {
                RetryRow(message: error) { await workspace.refreshQueue() }
            }
            if !workspace.loadedQueue && workspace.loadingQueue {
                ProgressView("Loading queue")
            }
            Section {
                if workspace.loadedQueue && workspace.unscheduled.isEmpty { Text("No posts waiting for a slot.").foregroundStyle(.secondary) }
                ForEach(Array(workspace.unscheduled.enumerated()), id: \.element.id) { index, post in
                    VStack(alignment: .leading, spacing: 6) {
                        PostRow(workspace: workspace, post: post, subtitle: "Position \(index + 1)")
                        HStack {
                            moveButton(post, offset: -1, disabled: index == 0)
                            moveButton(post, offset: 1, disabled: index == workspace.unscheduled.count - 1)
                        }
                    }
                }
            } header: {
                Text("Waiting for a slot")
            } footer: {
                if !workspace.unscheduled.isEmpty { Text("Jester assigns available slots in queue order.") }
            }
            Section("Scheduled") {
                if workspace.loadedQueue && workspace.scheduled.isEmpty { Text("No posts scheduled.").foregroundStyle(.secondary) }
                ForEach(workspace.scheduled) { post in
                    PostRow(workspace: workspace, post: post, subtitle: post.scheduledAt.map(workspace.dateLabel))
                }
            }
            Section("Drafts") {
                if workspace.loadedQueue && workspace.drafts.isEmpty { Text("No drafts yet.").foregroundStyle(.secondary) }
                ForEach(workspace.drafts) { post in PostRow(workspace: workspace, post: post) }
            }
        }
        .refreshable { await workspace.refreshQueue() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("New Draft", systemImage: "square.and.pencil") { draftPicker = true }
            }
        }
        .task { if !workspace.loadedQueue { await workspace.refreshQueue() } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await workspace.refreshQueue() } }
        }
        .sheet(isPresented: $draftPicker) {
            MemePicker(api: workspace.api, initial: [], postID: nil, action: "Create Draft") { memes in
                creating = true
                defer { creating = false }
                let draft = try await workspace.createDraft(memeIDs: memes.map(\.id))
                openRoute(.post(draft.id))
            }
            .interactiveDismissDisabled(creating)
        }
    }

    private func moveButton(_ post: Post, offset: Int, disabled: Bool) -> some View {
        Button(offset < 0 ? "Move up" : "Move down", systemImage: offset < 0 ? "arrow.up" : "arrow.down") {
            Task { await workspace.move(post.id, by: offset) }
        }
        .buttonStyle(.bordered)
        .labelStyle(.iconOnly)
        .frame(minWidth: 44, minHeight: 44)
        .accessibilityLabel("\(offset < 0 ? "Move up" : "Move down"), \(post.title)")
        .disabled(disabled || workspace.loadingQueue || workspace.movingQueue)
    }
}

/// A tappable post row that opens the post editor.
struct PostRow: View {
    let workspace: Workspace
    let post: Post
    var subtitle: String?
    @Environment(\.openRoute) private var openRoute
    @Environment(\.selectedRoute) private var selectedRoute

    var body: some View {
        Button {
            openRoute(.post(post.id))
        } label: {
            HStack(spacing: 12) {
                Thumbnail(api: workspace.api, path: post.thumbUrl)
                VStack(alignment: .leading, spacing: 4) {
                    Text(post.title).font(.headline).lineLimit(2)
                    if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(.secondary) }
                    Text("\(post.itemCount) images").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selectedRoute == .post(post.id) ? .isSelected : [])
    }
}
