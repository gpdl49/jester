import SwiftUI

/// The audit log (web: `components/activity/activity-view.tsx`): every event
/// with an action filter, plus an Immich deletions tab.
struct ActivityView: View {
    let workspace: Workspace
    @State private var store: ActivityStore

    init(workspace: Workspace) {
        self.workspace = workspace
        _store = State(initialValue: ActivityStore(api: workspace.api))
    }

    /// Applies a filter or tab requested by a link (e.g. the Dashboard).
    private func applyRequest() {
        guard let request = workspace.activityRequest else { return }
        workspace.activityRequest = nil
        Task {
            switch request {
            case .deletions:
                await store.select(mode: .deletions)
            case .filter(let filter):
                await store.select(mode: .log)
                await store.select(filter: filter)
            }
        }
    }

    var body: some View {
        List {
            Section {
                Picker("View", selection: Binding(get: { store.mode }, set: { mode in
                    Task { await store.select(mode: mode) }
                })) {
                    ForEach(ActivityMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            } footer: {
                if store.mode == .deletions {
                    Text("Jester deletes a photo from Immich only after the accepted original is stored and verified. Skipped deletions stay in Immich.")
                } else if store.filter != .all {
                    Text("Showing \(store.filter.title.lowercased()).")
                }
            }

            if let error = store.error {
                RetryRow(message: error) { await store.refresh() }
            }

            if !store.loaded && store.loading {
                ProgressView("Loading activity").frame(maxWidth: .infinity)
            } else if store.loaded && store.events.isEmpty {
                Text(emptyMessage).foregroundStyle(.secondary)
            }

            if !store.events.isEmpty {
                Section {
                    ForEach(store.events) { event in
                        if store.mode == .deletions {
                            DeletionRow(workspace: workspace, event: event)
                        } else {
                            AuditEventRow(workspace: workspace, event: event,
                                          expanded: store.expanded.contains(event.id)) { store.toggle(event.id) }
                        }
                    }
                }
            }

            if store.hasMore {
                Section {
                    if let error = store.moreError {
                        RetryRow(message: error) { await store.loadMore() }
                    } else {
                        ProgressView("Loading more")
                            .frame(maxWidth: .infinity)
                            .task(id: store.nextCursor) { await store.loadMore() }
                    }
                }
            }
        }
        .refreshable { await store.refresh() }
        .toolbar {
            if store.mode == .log {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Picker("Action", selection: Binding(get: { store.filter }, set: { filter in
                            Task { await store.select(filter: filter) }
                        })) {
                            ForEach(ActivityFilter.allCases) { Text($0.title).tag($0) }
                        }
                    } label: {
                        Label("Filter", systemImage: store.filter == .all
                              ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    }
                    .accessibilityLabel("Filter actions")
                    .accessibilityValue(store.filter.title)
                }
            }
        }
        .task { if !store.loaded { await store.refresh() } }
        .onAppear(perform: applyRequest)
        .onChange(of: workspace.activityRequest) { applyRequest() }
    }

    private var emptyMessage: String {
        if let action = store.action { return "No audit events found matching “\(action)”." }
        return "No audit events found."
    }
}

// MARK: Rows

/// Relative and absolute timestamps for an event.
private struct EventTime: View {
    let workspace: Workspace
    let date: Date

    var body: some View {
        Text(date.formatted(.relative(presentation: .named)))
            .accessibilityLabel(workspace.dateLabel(date))
    }
}

private struct AuditEventRow: View {
    let workspace: Workspace
    let event: AuditEvent
    let expanded: Bool
    let toggle: () -> Void
    @Environment(\.openRoute) private var openRoute

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(event.actionTitle).font(.headline)
            Text(event.action)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            subject
            HStack(spacing: 6) {
                Label(event.actorName, systemImage: event.actor == nil ? "gearshape" : "person")
                Text("·").accessibilityHidden(true)
                EventTime(workspace: workspace, date: event.at)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)

            Button(action: toggle) {
                Label(expanded ? "Hide details" : "Show details", systemImage: expanded ? "chevron.down" : "chevron.right")
                    .font(.footnote)
            }
            .buttonStyle(.borderless)
            .accessibilityHint(expanded ? "Hides the event details" : "Shows the time, IDs and recorded data")

            if expanded { details }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var subject: some View {
        let text = "\(event.subjectTitle)" + (event.shortSubjectID.map { " (\($0))" } ?? "")
        if let route = event.subjectRoute {
            Button {
                openRoute(route)
            } label: {
                HStack(spacing: 4) {
                    Text("On \(text)")
                    Image(systemName: "arrow.up.right").imageScale(.small).accessibilityHidden(true)
                }
                .font(.subheadline)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Open \(routeName(route))")
        } else {
            Text("On \(text)").font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func routeName(_ route: Route) -> String {
        switch route {
        case .meme: "meme"
        case .post: "post"
        case .page, .library, .activity: route.page?.title ?? "page"
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent("Time", value: workspace.dateLabel(event.at))
            if let id = event.subjectId {
                LabeledContent("Subject ID") { Text(id).font(.caption.monospaced()).textSelection(.enabled) }
            }
            LabeledContent("Event ID") { Text(event.id).font(.caption.monospaced()).textSelection(.enabled) }
            if event.hasDetails {
                ScrollView(.horizontal) {
                    Text(event.data.pretty)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(10)
                }
                .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 8))
                .accessibilityLabel("Recorded data")
                .accessibilityValue(event.data.pretty)
            }
        }
        .font(.footnote)
    }
}

private struct DeletionRow: View {
    let workspace: Workspace
    let event: AuditEvent
    @Environment(\.openRoute) private var openRoute

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(event.deletionStatus.uppercased())
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(statusColor.opacity(0.18), in: .rect(cornerRadius: 4))
                    .foregroundStyle(statusColor)
                    .accessibilityLabel("Status \(event.deletionStatus)")
                if let immich = event.immichID {
                    Text("Immich: \(immich.prefix(8))…")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Immich asset \(immich)")
                }
            }
            if let error = event.deletionError {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
            if let sha = event.verifiedSHA256 {
                Text("Verified SHA-256: \(sha)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            HStack(spacing: 6) {
                Text(event.actorName)
                Text("·").accessibilityHidden(true)
                EventTime(workspace: workspace, date: event.at)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            if let route = event.subjectRoute, case .meme = route {
                Button {
                    openRoute(route)
                } label: {
                    Label("View Meme", systemImage: "arrow.up.right")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }

    private var statusColor: Color {
        switch event.deletionStatus {
        case "done": .green
        case "skipped": .orange
        default: .red
        }
    }
}

#if DEBUG
#Preview("Activity") {
    let workspace = Fixture.workspace()
    NavigationStack {
        ActivityView(workspace: workspace).navigationTitle("Activity")
    }
}

#Preview("Activity, dark") {
    let workspace = Fixture.workspace()
    NavigationStack {
        ActivityView(workspace: workspace).navigationTitle("Activity")
    }
    .preferredColorScheme(.dark)
}
#endif
