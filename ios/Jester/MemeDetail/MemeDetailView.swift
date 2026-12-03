import SwiftUI

/// `/memes/[id]`: image, status, editable fields, tags, warnings, analyses,
/// attribution, duplicates and posts.
struct MemeDetailView: View {
    let workspace: Workspace
    let id: String

    @State private var store: MemeDetailStore
    @State private var zooming = false
    @State private var newTag = ""
    @State private var confirmDelete = false
    @State private var showDeleted = false
    @Environment(\.openRoute) private var openRoute
    @Environment(\.dismiss) private var dismiss

    init(workspace: Workspace, id: String) {
        self.workspace = workspace
        self.id = id
        _store = State(initialValue: MemeDetailStore(api: workspace.api, id: id))
    }

    var body: some View {
        Group {
            if store.deleted {
                ContentUnavailableView("Meme Deleted", systemImage: "trash",
                                       description: Text("This meme was permanently deleted."))
            } else if let meme = store.original {
                form(meme)
            } else if let message = store.loadError {
                ContentUnavailableView {
                    Label("Meme Unavailable", systemImage: "exclamationmark.circle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") { Task { await store.refresh() } }.buttonStyle(.bordered)
                }
            } else {
                ProgressView("Loading meme")
            }
        }
        .navigationTitle("Meme")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .task(id: id) { await store.refresh() }
        .task(id: store.isPolling) { await store.pollWhileActive() }
        .fullScreenCover(isPresented: $zooming) {
            if let meme = store.original {
                MemeZoomView(api: workspace.api, path: meme.originalUrl, label: meme.title)
            }
        }
        .confirmationDialog("Delete this meme permanently?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Meme", role: .destructive) {
                Task { if await store.delete() { showDeleted = true } }
            }
            Button("Keep Meme", role: .cancel) {}
        } message: {
            Text("Jester removes the meme, its images and any draft items that use it. This cannot be undone.")
        }
        .alert("Meme Deleted", isPresented: $showDeleted) {
            Button("OK") { dismiss() }
        } message: {
            Text("The meme was permanently deleted.")
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            if store.working || store.loading && store.original != nil {
                ProgressView().accessibilityLabel(store.working ? "Saving" : "Loading")
            } else if store.isDirty {
                Button("Save") { Task { await store.save() } }
                    .disabled(!store.canChange)
            }
        }
        if store.isDirty {
            ToolbarItem(placement: .cancellationAction) {
                Button("Discard") { if let meme = store.original { store.adopt(meme) } }
                    .disabled(store.working)
            }
        }
    }

    // MARK: Form

    private func form(_ meme: MemeDetail) -> some View {
        Form {
            imageSection(meme)
            if !meme.warnings.isEmpty || meme.summary.sensitivity?.notes?.isEmpty == false {
                MemeWarningsSection(meme: meme)
            }
            if let message = store.actionError {
                Section {
                    Label(message, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red)
                        .accessibilityAddTraits(.isStaticText)
                    Button("Dismiss") { store.actionError = nil }
                }
            }
            if let latest = store.latest { conflict(latest) }
            statusSection(meme)
            editSection(meme)
            tagsSection(meme)
            MemeAttributionSection(store: store, meme: meme)
            analysesSection(meme)
            infoSection(meme)
            if meme.summary.duplicateOfId != nil || !meme.duplicates.isEmpty { duplicatesSection(meme) }
            if !meme.posts.isEmpty { postsSection(meme) }
            if workspace.isAdmin && meme.canDelete {
                Section {
                    Button("Delete Meme", systemImage: "trash", role: .destructive) { confirmDelete = true }
                        .disabled(!store.canChange)
                } footer: {
                    Text("Admins can delete a meme that is not in a queued, publishing or published post.")
                }
            }
        }
        .refreshable { await store.refresh() }
    }

    private func imageSection(_ meme: MemeDetail) -> some View {
        Section {
            Button { zooming = true } label: {
                RemoteImage(api: workspace.api, path: meme.summary.renditionsReady ? meme.displayUrl : nil)
                    .aspectRatio(aspect(meme), contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 480)
                    .clipShape(.rect(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
            .accessibilityLabel(meme.altText ?? meme.title)
            .accessibilityHint("Opens the original image full screen")
            if !meme.summary.renditionsReady {
                Text("Images are still being prepared.").font(.footnote).foregroundStyle(.secondary)
            }
            if let set = meme.summary.hardSet, let members = meme.hardSetMemberIds, !members.isEmpty {
                hardSetPanels(meme, count: set.count, members: members)
            }
        }
    }

    private func aspect(_ meme: MemeDetail) -> CGFloat {
        guard let width = meme.summary.width, let height = meme.summary.height, width > 0, height > 0 else { return 1 }
        return min(max(CGFloat(width) / CGFloat(height), 0.3), 3)
    }

    private func hardSetPanels(_ meme: MemeDetail, count: Int, members: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Hard set · \(count) panels").font(.headline)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(Array(members.enumerated()), id: \.element) { index, member in
                        Button {
                            if member != meme.id { openRoute(.meme(member)) }
                        } label: {
                            VStack(spacing: 4) {
                                Thumbnail(api: workspace.api, path: "/api/memes/\(member)/media/thumb", size: 64)
                                    .overlay {
                                        if member == meme.id {
                                            RoundedRectangle(cornerRadius: 9).stroke(Color.accentColor, lineWidth: 3)
                                        }
                                    }
                                Text("Panel \(index + 1)").font(.caption)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Panel \(index + 1) of \(members.count)")
                        .accessibilityAddTraits(member == meme.id ? .isSelected : [])
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: Status

    private func statusSection(_ meme: MemeDetail) -> some View {
        Section("Status") {
            LabeledContent("Status", value: meme.summary.status.capitalized)
            ViewThatFits(in: .horizontal) {
                HStack { statusButtons(meme) }
                VStack(alignment: .leading) { statusButtons(meme) }
            }
            .buttonStyle(.bordered)
            .disabled(!store.canChange)
            ratingRow(meme)
            if let blocker = meme.draftBlocker {
                if meme.summary.memeStatus == .approved {
                    Text(blocker).font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Button(meme.summary.hardSet == nil ? "Add to New Draft" : "Create Carousel Draft",
                       systemImage: "plus.rectangle.on.rectangle") {
                    Task {
                        if let post = await store.createDraft(in: workspace) { openRoute(.post(post.id)) }
                    }
                }
                .disabled(!store.canChange)
            }
        }
    }

    @ViewBuilder
    private func statusButtons(_ meme: MemeDetail) -> some View {
        let current = meme.summary.memeStatus
        if current != .approved {
            Button("Approve", systemImage: "checkmark") { Task { await store.setStatus(.approved) } }.tint(.green)
        }
        if current != .rejected {
            Button("Reject", systemImage: "xmark") { Task { await store.setStatus(.rejected) } }.tint(.red)
        }
        if current != .archived {
            Button("Archive", systemImage: "archivebox") { Task { await store.setStatus(.archived) } }
        }
        if current != .inbox {
            Button("Back to Inbox", systemImage: "tray") { Task { await store.setStatus(.inbox) } }
        }
    }

    private func ratingRow(_ meme: MemeDetail) -> some View {
        let rating = meme.summary.rating ?? 0
        return HStack {
            Text("Rating")
            Spacer()
            ForEach(1...5, id: \.self) { star in
                Button {
                    Task { await store.rate(star) }
                } label: {
                    Image(systemName: star <= rating ? "star.fill" : "star")
                        .foregroundStyle(star <= rating ? Color.orange : Color.secondary)
                        .frame(minWidth: 32, minHeight: 44)
                }
                .buttonStyle(.borderless)
                .disabled(!store.canChange)
                .accessibilityLabel("\(star) star\(star == 1 ? "" : "s")")
                .accessibilityAddTraits(star == rating ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(rating == 0 ? "Rating, none" : "Rating, \(rating) of 5")
    }

    // MARK: Conflict

    private func conflict(_ latest: MemeDetail) -> some View {
        Section {
            Text("Someone else changed this meme while you were editing.")
            let fields = store.conflictingFields
            if !fields.isEmpty {
                ForEach(fields, id: \.self) { field in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Server \(field.label.lowercased())").font(.subheadline.weight(.semibold))
                        Text(MemeDetailEdits.serverValue(field, latest).flatMap { $0.isEmpty ? nil : $0 } ?? "Empty")
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
            Button("Use Server Version") { store.useServerVersion() }
            Button("Keep My Edits") { store.keepMyEdits() }
        } header: {
            Label("Server version changed", systemImage: "arrow.triangle.2.circlepath")
        }
    }

    // MARK: Editable fields

    private func editSection(_ meme: MemeDetail) -> some View {
        Section {
            ForEach([MemeTextField.description, .captionDraft, .altText, .template, .hashtags], id: \.self) { field in
                textField(field, meme: meme)
            }
            textField(.notes, meme: meme)
            if store.isDirty {
                Button("Save Changes") { Task { await store.save() } }
                    .disabled(!store.canChange)
            }
        } header: {
            Text("Details")
        } footer: {
            Text("Changing a field the AI wrote marks it as edited, so re-running the analysis keeps your text.")
        }
    }

    private func binding(_ field: MemeTextField) -> Binding<String> {
        Binding(get: { store.edits?[field] ?? "" }, set: { store.edits?[field] = $0 })
    }

    private func textField(_ field: MemeTextField, meme: MemeDetail) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(field == .hashtags ? "Hashtags (comma separated)" : field.label)
                    .font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                if field.isAIField && meme.isUserEdited(field) {
                    Text("Edited")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.15), in: .capsule)
                        .foregroundStyle(Color.accentColor)
                        .accessibilityLabel("Edited by a person")
                }
            }
            TextField(field.label, text: binding(field), axis: .vertical)
                .lineLimit(field == .hashtags || field == .template ? 1...3 : 2...8)
                .textInputAutocapitalization(field == .hashtags ? .never : .sentences)
                .disabled(!store.canChange)
                .accessibilityLabel(field.label)
        }
    }

    // MARK: Tags

    private func tagsSection(_ meme: MemeDetail) -> some View {
        Section("Tags") {
            if meme.tags.isEmpty {
                Text("No tags yet.").foregroundStyle(.secondary)
            } else {
                MemeTagFlow(spacing: 6) {
                    ForEach(meme.tags, id: \.name) { tag in tagChip(tag) }
                }
                .padding(.vertical, 4)
            }
            HStack {
                TextField("Add tag", text: $newTag)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit(addTag)
                Button("Add", action: addTag)
                    .disabled(!store.canChange || newTag.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func addTag() {
        let name = newTag
        Task { if await store.addTag(name) { newTag = "" } }
    }

    private func tagChip(_ tag: Tag) -> some View {
        let user = tag.source == "user"
        return HStack(spacing: 4) {
            Text("#\(tag.name)")
            Text(user ? "user" : "AI").font(.caption2).foregroundStyle(.secondary)
            if user {
                Button {
                    Task { await store.removeTag(tag.name) }
                } label: {
                    Image(systemName: "xmark.circle.fill").imageScale(.small)
                }
                .buttonStyle(.borderless)
                .disabled(!store.canChange)
                .accessibilityLabel("Remove tag \(tag.name)")
            }
        }
        .font(.footnote)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(user ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.12), in: .capsule)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(tag.name), \(user ? "user tag" : "AI tag")")
    }

    // MARK: Analyses

    private func analysesSection(_ meme: MemeDetail) -> some View {
        Section("Analyses") {
            Button(store.isSearching(.meme) ? "Analysis Running" : "Re-run Analysis", systemImage: "arrow.clockwise") {
                Task { await store.runAnalysis(.meme) }
            }
            .disabled(store.isSearching(.meme) || store.deleted)
            if meme.analyses.isEmpty {
                Text("No analyses recorded yet.").foregroundStyle(.secondary)
            }
            ForEach(meme.analyses) { analysis in analysisRow(analysis) }
        }
    }

    private func analysisRow(_ analysis: MemeAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("\(analysis.kind.capitalized) · \(analysis.model ?? "default")").font(.subheadline.weight(.medium))
                Spacer()
                if analysis.isActive { ProgressView().controlSize(.small) }
                Text(analysis.status.capitalized)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(statusColor(analysis.status).opacity(0.15), in: .capsule)
                    .foregroundStyle(statusColor(analysis.status))
            }
            HStack {
                if let date = analysis.createdAt { Text(workspace.dateLabel(date)) }
                Spacer()
                if let cost = analysis.costUsd { Text(cost, format: .currency(code: "USD").precision(.fractionLength(4))) }
            }
            .font(.caption).foregroundStyle(.secondary)
            if let summary = analysis.summary { Text(summary).font(.caption) }
            if let error = analysis.error { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .accessibilityElement(children: .combine)
    }

    private func statusColor(_ status: String) -> Color {
        switch status {
        case "done": .green
        case "failed": .red
        default: .orange
        }
    }

    // MARK: Info

    private func infoSection(_ meme: MemeDetail) -> some View {
        Section("Info") {
            LabeledContent("Source", value: meme.summary.source.map { $0 == "immich" ? "Immich" : $0.capitalized } ?? "Unknown")
            if let width = meme.summary.width, let height = meme.summary.height {
                LabeledContent("Dimensions", value: "\(width) × \(height)")
            }
            if let type = meme.contentType { LabeledContent("Type", value: type) }
            if let size = meme.size {
                LabeledContent("Size", value: Int64(size).formatted(.byteCount(style: .file)))
            }
            if let date = meme.summary.takenAt { LabeledContent("Taken", value: workspace.dateLabel(date)) }
            if let date = meme.summary.createdAt { LabeledContent("Added", value: workspace.dateLabel(date)) }
            if let approver = meme.approvedBy {
                LabeledContent("Approved by", value: approver.label)
            }
            if let date = meme.approvedAt { LabeledContent("Approved", value: workspace.dateLabel(date)) }
            if let score = meme.summary.postability { LabeledContent("Postability", value: "\(score)/100") }
            if let language = meme.language, !language.isEmpty { LabeledContent("Language", value: language) }
            if let era = meme.era, !era.isEmpty { LabeledContent("Era", value: era) }
            if let text = meme.ocrText, !text.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Text in image").font(.subheadline).foregroundStyle(.secondary)
                    Text(text).textSelection(.enabled)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    // MARK: Duplicates and posts

    private func duplicatesSection(_ meme: MemeDetail) -> some View {
        Section("Duplicates") {
            if let original = meme.summary.duplicateOfId {
                Button { openRoute(.meme(original)) } label: {
                    HStack {
                        Thumbnail(api: workspace.api, path: "/api/memes/\(original)/media/thumb", size: 44)
                        Text("Duplicate of another meme")
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open the meme this duplicates")
                Button("Keep This (Unlink)") { Task { await store.unlinkDuplicateOf() } }
                    .disabled(!store.canChange)
            }
            if !meme.duplicates.isEmpty {
                Text("Marked as duplicates of this meme").font(.subheadline).foregroundStyle(.secondary)
                ForEach(meme.duplicates) { duplicate in
                    HStack {
                        Button { openRoute(.meme(duplicate.id)) } label: {
                            HStack {
                                Thumbnail(api: workspace.api, path: duplicate.renditionsReady ? duplicate.thumbUrl : nil, size: 44)
                                Text(duplicate.title).lineLimit(2)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Open duplicate, \(duplicate.title)")
                        Spacer()
                        Button("Unlink") { Task { await store.unlinkDuplicate(duplicate) } }
                            .buttonStyle(.borderless)
                            .disabled(!store.canChange)
                            .accessibilityLabel("Unlink duplicate \(duplicate.title)")
                    }
                }
            }
        }
    }

    private func postsSection(_ meme: MemeDetail) -> some View {
        Section("Posts") {
            ForEach(meme.posts) { post in
                Button { openRoute(.post(post.id)) } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(post.title).lineLimit(2)
                            Text(postSubtitle(post)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens the post")
            }
        }
    }

    private func postSubtitle(_ post: Post) -> String {
        var parts = [post.status.rawValue.capitalized]
        if let date = post.publishedAt ?? post.scheduledAt { parts.append(workspace.dateLabel(date)) }
        return parts.joined(separator: " · ")
    }
}

#if DEBUG
#Preview("Meme detail") {
    let workspace = Fixture.workspace()
    NavigationStack { MemeDetailView(workspace: workspace, id: Fixture.memeID) }
}

#Preview("Hard set, unapproved") {
    let workspace = Fixture.workspace()
    NavigationStack { MemeDetailView(workspace: workspace, id: Fixture.secondMemeID) }
        .preferredColorScheme(.dark)
}

#Preview("Ready for a draft") {
    let workspace = Fixture.workspace()
    NavigationStack { MemeDetailView(workspace: workspace, id: Fixture.thirdMemeID) }
}
#endif
