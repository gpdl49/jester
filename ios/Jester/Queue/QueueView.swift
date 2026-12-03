import SwiftUI

struct QueueView: View {
    let workspace: Workspace
    @Environment(\.openRoute) private var openRoute
    @Environment(\.selectedRoute) private var selectedRoute
    @Environment(\.scenePhase) private var scenePhase
    @State private var filter = QueueFilter.upcoming
    @State private var creating = false
    @State private var draftPicker = false
    /// Memes chosen in the picker that still need draft options.
    @State private var pending: PendingDraft?

    struct PendingDraft: Identifiable {
        let id = UUID()
        let memes: [Meme]
    }

    var body: some View {
        List {
            Section {
                Picker("Show", selection: $filter) {
                    ForEach(QueueFilter.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            switch filter {
            case .upcoming: upcoming
            case .history: history
            }
        }
        .refreshable { await refresh() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("New Draft", systemImage: "square.and.pencil") { draftPicker = true }
            }
        }
        .task {
            if !workspace.loadedQueue { await workspace.refreshQueue() }
            if !workspace.loadedAccounts { await workspace.refreshAccounts() }
        }
        .task(id: filter) {
            if filter == .history && !workspace.loadedHistory { await workspace.refreshHistory() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refresh() } }
        }
        .sheet(isPresented: $draftPicker) {
            MemePicker(api: workspace.api, initial: [], postID: nil, action: "Create Draft") { memes in
                if DraftOptions.needed(for: memes, accounts: workspace.accounts) {
                    // Continue in the options sheet once the picker closes.
                    pending = PendingDraft(memes: memes)
                    return
                }
                creating = true
                defer { creating = false }
                let draft = try await workspace.createDraft(memeIDs: memes.map(\.id))
                openRoute(.post(draft.id))
            }
            .interactiveDismissDisabled(creating)
        }
        .sheet(item: Binding(get: { draftPicker ? nil : pending }, set: { pending = $0 })) { draft in
            DraftOptionsSheet(memes: draft.memes, accounts: workspace.accounts) { options in
                let post = try await workspace.createDraft(memeIDs: draft.memes.map(\.id), accountID: options.accountID,
                                                           slideshow: options.slideshow)
                openRoute(.post(post.id))
            }
        }
    }

    private func refresh() async {
        switch filter {
        case .upcoming: await workspace.refreshQueue()
        case .history: await workspace.refreshHistory()
        }
    }

    @ViewBuilder
    private var upcoming: some View {
        if let error = workspace.queueError {
            RetryRow(message: error) { await workspace.refreshQueue() }
        }
        if !workspace.loadedQueue && workspace.loadingQueue {
            ProgressView("Loading queue")
        }
        if !workspace.publishing.isEmpty {
            Section("Publishing") {
                ForEach(workspace.publishing) { post in
                    PostRow(workspace: workspace, post: post, subtitle: "Publishing to Instagram")
                }
            }
        }
        if !workspace.failed.isEmpty {
            Section {
                ForEach(workspace.failed) { post in
                    PostRow(workspace: workspace, post: post, subtitle: post.error.map { "Failed · \($0)" } ?? "Failed")
                }
            } header: {
                Text("Failed")
            } footer: {
                Text("Open a failed post to return it to the queue or cancel it.")
            }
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

    @ViewBuilder
    private var history: some View {
        if let error = workspace.historyError {
            RetryRow(message: error) { await workspace.refreshHistory() }
        }
        if !workspace.loadedHistory && workspace.loadingHistory {
            ProgressView("Loading history")
        }
        Section("Recently published") {
            if workspace.loadedHistory && workspace.published.isEmpty { Text("Nothing published yet.").foregroundStyle(.secondary) }
            ForEach(workspace.published) { post in
                PostRow(workspace: workspace, post: post,
                        subtitle: post.publishedAt.map { "Published \(workspace.dateLabel($0))" } ?? "Published")
            }
        }
        Section("Recently cancelled") {
            if workspace.loadedHistory && workspace.cancelled.isEmpty { Text("No cancelled posts.").foregroundStyle(.secondary) }
            ForEach(workspace.cancelled) { post in PostRow(workspace: workspace, post: post, subtitle: "Cancelled") }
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
                    if let subtitle {
                        Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Text(details).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selectedRoute == .post(post.id) ? .isSelected : [])
    }

    private var details: String {
        let count = post.itemCount == 1 ? "1 image" : "\(post.itemCount) images"
        guard post.kind == "reel", let label = post.kindLabel else { return count }
        return "\(label) · \(post.itemCount) panels"
    }
}

#if DEBUG
#Preview("Queue") {
    NavigationStack { QueueView(workspace: Fixture.workspace(showcase: true)).navigationTitle("Queue") }
}
#endif
