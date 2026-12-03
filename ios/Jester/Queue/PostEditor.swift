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

    var body: some View {
        Group {
            if let original, let edits {
                Form {
                    summary(original)
                    if let errorMessage {
                        Section { RetryRow(message: errorMessage) { await refresh() } }
                    }
                    if let latest { conflict(latest, original: original, edits: edits) }
                    images(original, edits: edits)
                    caption(original, edits: edits)
                    if original.status == .draft && original.slideshow?.finishInInstagram != true {
                        schedule(original, edits: edits)
                    }
                    if original.canEdit {
                        Section {
                            Button(original.status == .draft ? "Cancel Draft" : "Cancel Post", role: .destructive) {
                                confirmCancel = true
                            }
                            .disabled(saving || loading || latest != nil)
                        }
                    }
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
        .task(id: id) { await refresh() }
        .sheet(isPresented: $picker) {
            if let edits {
                MemePicker(api: workspace.api, initial: edits.memes, postID: id, action: "Use Selection") { memes in
                    self.edits?.memes = memes
                }
            }
        }
        .confirmationDialog("Cancel this post?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Cancel Post", role: .destructive) {
                Task { await write(PostPatch(cancel: true)) }
            }
            Button("Keep Post", role: .cancel) {}
        } message: {
            Text("Its memes will become available for another post.")
        }
    }

    private var canChange: Bool { original?.canEdit == true && latest == nil && !saving && !loading }

    private func summary(_ post: Post) -> some View {
        Section {
            LabeledContent("Status", value: post.status.rawValue.capitalized)
            if let date = post.scheduledAt {
                LabeledContent(post.status == .cancelled ? "Previous schedule" : "Scheduled", value: workspace.dateLabel(date))
            } else if post.isUnscheduled {
                Text("Waiting for a slot").foregroundStyle(.secondary)
            }
            if saving { ProgressView("Saving post") }
        }
    }

    private func conflict(_ latest: Post, original: Post, edits: DraftEdits) -> some View {
        Section("Server version changed") {
            Text("Current status · \(latest.status.rawValue.capitalized)")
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
        Section("Images") {
            ForEach(Array(edits.memes.enumerated()), id: \.element.id) { index, meme in
                HStack {
                    Thumbnail(api: workspace.api, path: meme.renditionsReady ? meme.thumbUrl : nil)
                    Text(meme.title)
                    Spacer()
                    if post.canEdit && edits.memes.count > 1 {
                        imageMove(meme, index: index, offset: -1, count: edits.memes.count)
                        imageMove(meme, index: index, offset: 1, count: edits.memes.count)
                    }
                }
            }
            if post.canEdit {
                Button("Choose Memes", systemImage: "photo.on.rectangle") { picker = true }.disabled(!canChange || post.hardSet == true)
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
        Section("Caption") {
            if post.canEdit {
                TextEditor(text: Binding(get: { edits?.caption ?? "" }, set: { edits?.caption = $0 }))
                    .frame(minHeight: 110)
                    .accessibilityLabel("Caption")
                    .disabled(!canChange)
                Text("\(draft.caption.utf16.count) characters before formatting")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Save Changes") { Task { await write(draft.patch(from: post)) } }
                    .disabled(!canChange || draft == DraftEdits(post))
            }
        }
        Section("Saved Caption Preview") {
            if let rendered = post.renderedCaption, !rendered.isEmpty {
                Text(rendered).textSelection(.enabled)
            } else {
                Text("No rendered caption.").foregroundStyle(.secondary)
            }
            ForEach(Array((post.captionWarnings ?? []).enumerated()), id: \.offset) { _, warning in
                Label(warning, systemImage: "exclamationmark.triangle").font(.subheadline)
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

    private func write(_ patch: PostPatch) async {
        guard canChange, let original else { return }
        saving = true
        errorMessage = nil
        defer { saving = false }
        do {
            let updated = try await workspace.api.update(original, patch: patch)
            adopt(updated)
            await workspace.refreshAll()
        } catch {
            guard !Task.isCancelled else { return }
            if let error = error as? JesterError, error.requiresRefresh {
                if let current = try? await workspace.api.post(id) { reconcile(current) }
                await workspace.refreshAll()
            }
            errorMessage = error.localizedDescription
        }
    }
}
