import SwiftUI

struct PostEditor: View {
    let workspace: Workspace
    let id: String

    @State private var original: Post?
    @State private var edits: DraftEdits?
    @State private var latest: Post?
    @State private var errorMessage: String?
    @State private var loading = false
    @State private var saving = false
    @State private var picker = false
    @State private var explicit = false
    @State private var scheduledAt = Date(timeIntervalSince1970: ceil((Date.now.timeIntervalSince1970 + 3600) / 60) * 60)
    @State private var confirmCancel = false
    @State private var confirmPublish = false
    @State private var limit: PublishingLimit?
    @State private var limitError: String?
    @State private var renderer: SlideshowRenderer?

    var body: some View {
        Group {
            if let original, let edits {
                Form {
                    summary(original)
                    PostStatusSection(post: original, workspace: workspace, busy: !canAct) {
                        Task { await perform { try await workspace.api.returnToQueue($0) } }
                    }
                    if let errorMessage {
                        Section { RetryRow(message: errorMessage) { await refresh() } }
                    }
                    if let latest { conflict(latest, original: original, edits: edits) }
                    images(original, edits: edits)
                    caption(original, edits: edits)
                    preview(original, edits: edits)
                    if original.slideshow != nil, original.status != .cancelled, let renderer {
                        SlideshowSection(post: original, renderer: renderer)
                    }
                    if original.status == .draft && !original.finishesInInstagram {
                        schedule(original, edits: edits)
                    }
                    actions(original, edits: edits)
                }
                .environment(\.timeZone, workspace.timeZone)
                .refreshable { await refresh() }
            } else if let errorMessage {
                ContentUnavailableView {
                    Label("Post Unavailable", systemImage: "exclamationmark.circle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("Try Again") { Task { await refresh() } }.buttonStyle(.bordered)
                }
            } else {
                ProgressView("Loading post")
            }
        }
        .navigationTitle("Post")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: id) {
            await refresh()
            if !workspace.loadedAccounts { await workspace.refreshAccounts() }
        }
        .task(id: original?.updatedAt) { await followPublishing() }
        .task(id: limitKey) { await loadLimit() }
        .onChange(of: original?.slideshow != nil, initial: true) { _, isSlideshow in
            if isSlideshow, renderer == nil {
                renderer = SlideshowRenderer(api: workspace.api, postID: id, storage: workspace.videoTransport)
            }
        }
        .sheet(isPresented: $picker) {
            if let edits {
                MemePicker(api: workspace.api, initial: edits.memes, postID: id, action: "Use Selection") { memes in
                    self.edits?.memes = memes
                }
            }
        }
        .confirmationDialog("Cancel this post?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Cancel Post", role: .destructive) {
                Task { await perform { try await workspace.api.cancel($0) } }
            }
            Button("Keep Post", role: .cancel) {}
        } message: {
            Text("Its memes will become available for another post.")
        }
        .confirmationDialog("Publish this post now?", isPresented: $confirmPublish, titleVisibility: .visible) {
            Button("Publish Now") {
                Task { await perform { try await workspace.api.publishNow($0) } }
            }
            Button("Not Now", role: .cancel) {}
        } message: {
            Text(publishMessage)
        }
    }

    private var canChange: Bool { original?.canEdit == true && canAct }
    private var canAct: Bool { latest == nil && !saving && !loading }
    private var isDirty: Bool {
        guard let original, let edits else { return false }
        return edits != DraftEdits(original)
    }

    private var account: InstagramAccount? { original.flatMap(workspace.account(for:)) }
    private var limitKey: String? {
        guard let original, original.canEdit || original.status == .failed else { return nil }
        return account?.id
    }

    private var publishMessage: String {
        let target = account.map { " to \($0.handle)" } ?? ""
        return "Jester publishes it\(target) right away, outside the schedule. This cannot be undone from Jester."
    }

    // MARK: Sections

    private func summary(_ post: Post) -> some View {
        Section {
            LabeledContent("Status", value: post.status.title)
            if let kind = post.kindLabel { LabeledContent("Format", value: kind) }
            accountRow(post)
            if let date = post.scheduledAt, post.status != .published {
                LabeledContent(post.status == .cancelled || post.status == .failed ? "Previous schedule" : "Scheduled",
                               value: workspace.dateLabel(date))
            } else if post.isUnscheduled {
                Text("Waiting for a slot").foregroundStyle(.secondary)
            }
            if saving { ProgressView("Saving post") }
        }
    }

    @ViewBuilder
    private func accountRow(_ post: Post) -> some View {
        if let account {
            LabeledContent("Instagram account", value: post.accountId == nil ? "\(account.handle) (default)" : account.handle)
            if account.needsReconnect {
                Label("Reconnect this account on the web console before publishing.", systemImage: "exclamationmark.triangle")
                    .font(.subheadline).foregroundStyle(.orange)
            }
            if let limit {
                LabeledContent("Publishing limit", value: limit.label)
                    .foregroundStyle(limit.isNearlyExhausted ? .orange : .primary)
            } else if let limitError {
                LabeledContent("Publishing limit", value: limitError).foregroundStyle(.secondary)
            }
        } else if workspace.loadedAccounts {
            if post.accountId != nil {
                LabeledContent("Instagram account", value: "Unavailable")
            } else if let note = workspace.accountsError {
                LabeledContent("Instagram account", value: note)
            } else if workspace.accounts.isEmpty {
                LabeledContent("Instagram account", value: "None connected")
            } else {
                LabeledContent("Instagram account", value: "No default. Choose one on the web console.")
            }
        }
    }

    private func conflict(_ latest: Post, original: Post, edits: DraftEdits) -> some View {
        Section("Server version changed") {
            Text("Current status · \(latest.status.title)")
            if let date = latest.scheduledAt { Text(workspace.dateLabel(date)) }
            if original.caption != latest.caption {
                Text(latest.caption.isEmpty ? "The server caption is empty." : latest.caption)
                    .textSelection(.enabled)
            }
            if DraftEdits(original).memeIDs != DraftEdits(latest).memeIDs {
                Text("Server images").font(.subheadline)
                ForEach(latest.orderedItems, id: \.position) { item in Text(item.meme.title) }
            }
            Button("Use Server Version") { adopt(latest) }
            if latest.canEdit && edits != DraftEdits(original) {
                Button("Keep My Edits") {
                    let previous = DraftEdits(original)
                    adopt(latest)
                    if edits.caption != previous.caption { self.edits?.caption = edits.caption }
                    if edits.memeIDs != previous.memeIDs { self.edits?.memes = edits.memes }
                }
            }
        }
    }

    private func images(_ post: Post, edits: DraftEdits) -> some View {
        Section(post.slideshow == nil ? "Images" : "Panels") {
            ForEach(Array(edits.memes.enumerated()), id: \.element.id) { index, meme in
                HStack {
                    Thumbnail(api: workspace.api, path: meme.renditionsReady ? meme.thumbUrl : nil)
                    Text(meme.title)
                    Spacer()
                    if post.canEdit && edits.memes.count > 1 && post.hardSet != true {
                        imageMove(meme, index: index, offset: -1, count: edits.memes.count)
                        imageMove(meme, index: index, offset: 1, count: edits.memes.count)
                    }
                }
            }
            if post.canEdit && post.hardSet != true {
                Button("Choose Memes", systemImage: "photo.on.rectangle") { picker = true }.disabled(!canChange)
            }
        }
    }

    private func imageMove(_ meme: Meme, index: Int, offset: Int, count: Int) -> some View {
        Button(offset < 0 ? "Move earlier" : "Move later", systemImage: offset < 0 ? "arrow.up" : "arrow.down") {
            edits?.memes.swapAt(index, index + offset)
        }
        .buttonStyle(.borderless)
        .labelStyle(.iconOnly)
        .frame(minWidth: 44, minHeight: 44)
        .accessibilityLabel("\(offset < 0 ? "Move earlier" : "Move later"), \(meme.title)")
        .disabled(!canChange || original?.hardSet == true || !(0..<count).contains(index + offset))
    }

    @ViewBuilder
    private func caption(_ post: Post, edits draft: DraftEdits) -> some View {
        if post.canEdit {
            Section("Caption") {
                TextEditor(text: Binding(get: { edits?.caption ?? "" }, set: { edits?.caption = $0 }))
                    .frame(minHeight: 110)
                    .accessibilityLabel("Caption")
                    .disabled(!canChange)
                Button("Save Changes") { Task { await write(draft.patch(from: post)) } }
                    .disabled(!canChange || draft == DraftEdits(post))
            }
        }
    }

    private func preview(_ post: Post, edits: DraftEdits) -> some View {
        let live = CaptionPreview(saved: post.caption, rendered: post.renderedCaption ?? "", edited: edits.caption)
        let alt = Dictionary(post.orderedItems.map { ($0.meme.id, $0.altText) }, uniquingKeysWith: { first, _ in first })
        return Section {
            InstagramPreview(api: workspace.api, username: account?.username, memes: edits.memes,
                             altTexts: edits.memes.map { alt[$0.id] ?? nil }, caption: live.text)
                .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
            CaptionCounters(preview: live)
            ForEach(live.warnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.octagon").font(.subheadline).foregroundStyle(.red)
            }
            ForEach(Array((post.captionWarnings ?? []).enumerated()), id: \.offset) { _, warning in
                Label(warning, systemImage: "exclamationmark.triangle").font(.subheadline)
            }
        } header: {
            Text("Instagram Preview")
        } footer: {
            if isDirty {
                Text("Credits and hashtags come from the saved post. They update after you save.")
            } else {
                Text("The caption as Jester will publish it.")
            }
        }
    }

    private func schedule(_ post: Post, edits: DraftEdits) -> some View {
        Section {
            Picker("Schedule", selection: $explicit) {
                Text("Next available slot").tag(false)
                Text("Specific date and time").tag(true)
            }
            if explicit {
                DatePicker("Date and time", selection: $scheduledAt, displayedComponents: [.date, .hourAndMinute])
                LabeledContent("Time zone", value: workspace.timeZone.identifier)
                Text(workspace.dateLabel(scheduledAt)).foregroundStyle(.secondary)
            }
            Button(explicit ? "Queue for This Time" : "Queue for Next Slot") {
                let choice: ScheduleChoice = explicit ? .explicit(scheduledAt) : .nextSlot
                Task { await write(edits.patch(from: post, schedule: choice)) }
            }
            .disabled(explicit && scheduledAt <= .now)
        } header: {
            Text("Schedule")
        } footer: {
            Text(explicit ? "Jester queues this post for the selected time." : "Jester assigns the next available slot in queue order.")
        }
        .disabled(!canChange)
    }

    @ViewBuilder
    private func actions(_ post: Post, edits: DraftEdits) -> some View {
        if post.canPublishNow || post.canCancel {
            Section {
                if post.canPublishNow {
                    Button("Publish Now", systemImage: "paperplane") { confirmPublish = true }
                        .disabled(!canChange || isDirty || account?.needsReconnect == true)
                }
                if post.canCancel {
                    Button(post.status == .draft ? "Cancel Draft" : "Cancel Post", role: .destructive) {
                        confirmCancel = true
                    }
                    .disabled(!canAct)
                }
            } footer: {
                if post.canPublishNow && isDirty {
                    Text("Save your changes before publishing.")
                } else if post.finishesInInstagram {
                    Text("This Reel is finished in Instagram, so Jester does not publish it.")
                }
            }
        }
    }

    // MARK: Loading and writes

    private func adopt(_ post: Post) {
        original = post
        edits = DraftEdits(post)
        latest = nil
        errorMessage = nil
    }

    private func refresh() async {
        guard !loading, !saving else { return }
        loading = true
        defer { loading = false }
        do {
            let post = try await workspace.api.post(id)
            try Task.checkCancellation()
            reconcile(post)
        } catch {
            if !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }

    private func reconcile(_ post: Post) {
        errorMessage = nil
        if let original, let edits, edits != DraftEdits(original) {
            latest = post == original ? nil : post
        } else {
            adopt(post)
        }
    }

    /// While the publisher works on the post (or is about to, after Publish
    /// Now), reload it every five seconds for up to two minutes. Reads only.
    private func followPublishing() async {
        guard original?.isPublishingSoon() == true else { return }
        for _ in 0..<24 {
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            await refresh()
            guard original?.isPublishingSoon() == true else {
                await workspace.refreshAfterPostChange()
                return
            }
        }
    }

    private func loadLimit() async {
        limit = nil
        limitError = nil
        guard let accountID = limitKey else { return }
        do {
            let value = try await workspace.api.publishingLimit(accountID: accountID)
            try Task.checkCancellation()
            limit = value
        } catch {
            if !Task.isCancelled { limitError = "Unavailable" }
        }
    }

    private func write(_ patch: PostPatch) async {
        guard canChange else { return }
        await perform { try await workspace.api.update($0, patch: patch) }
    }

    /// Runs one write against the version on screen. Never retried; conflicts
    /// load the latest version for review.
    private func perform(_ action: @escaping (Post) async throws -> Post) async {
        guard canAct, let original else { return }
        saving = true
        errorMessage = nil
        defer { saving = false }
        do {
            let updated = try await action(original)
            adopt(updated)
            await workspace.refreshAfterPostChange()
        } catch {
            guard !Task.isCancelled else { return }
            if let error = error as? JesterError, error.requiresRefresh {
                if let current = try? await workspace.api.post(id) { reconcile(current) }
                await workspace.refreshAfterPostChange()
            }
            errorMessage = error.localizedDescription
        }
    }
}

/// Status-specific details: publishing progress, failure and attempts,
/// the published link, or the cancellation note.
struct PostStatusSection: View {
    let post: Post
    let workspace: Workspace
    let busy: Bool
    let onReturnToQueue: () -> Void

    var body: some View {
        switch post.status {
        case .publishing:
            Section {
                ProgressView("Publishing to Instagram")
                Text("Jester refreshes this post until the publisher finishes.").font(.subheadline).foregroundStyle(.secondary)
            }
        case .failed:
            Section {
                Label {
                    Text(post.error.map { "Publishing failed: \($0)" } ?? "Publishing failed.")
                } icon: {
                    Image(systemName: "xmark.octagon").foregroundStyle(.red)
                }
                .textSelection(.enabled)
                if let attempts = post.attempts {
                    LabeledContent("Attempts", value: "\(attempts) of \(Post.maxAttempts)")
                }
                Button("Return to Queue", systemImage: "arrow.uturn.backward") { onReturnToQueue() }
                    .disabled(busy)
            } header: {
                Text("Failed")
            } footer: {
                Text("Returning the post resets its attempts. Jester keeps a future time or assigns the next available slot.")
            }
        case .published:
            Section("Published") {
                if let date = post.publishedAt {
                    LabeledContent("Published", value: workspace.dateLabel(date))
                }
                if let url = post.instagramURL {
                    Link(destination: url) {
                        Label("View on Instagram", systemImage: "arrow.up.right.square")
                    }
                }
            }
        case .cancelled:
            Section {
                Label("This post was cancelled. Its memes are available for other posts.", systemImage: "xmark.circle")
                    .foregroundStyle(.secondary)
            }
        case .draft, .queued:
            EmptyView()
        }
    }
}

#if DEBUG
#Preview("Failed post") {
    NavigationStack { PostEditor(workspace: Fixture.workspace(showcase: true), id: Fixture.failedID) }
}

#Preview("Published post") {
    NavigationStack { PostEditor(workspace: Fixture.workspace(showcase: true), id: Fixture.publishedID) }
}

#Preview("Slideshow draft") {
    NavigationStack { PostEditor(workspace: Fixture.workspace(showcase: true), id: Fixture.slideshowID) }
}
#endif
