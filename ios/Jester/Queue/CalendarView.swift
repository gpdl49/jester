import SwiftUI

struct CalendarView: View {
    let workspace: Workspace
    @Environment(\.openRoute) private var openRoute
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        List {
            if let error = workspace.calendarError {
                RetryRow(message: error) { await workspace.refreshAll() }
            }
            if let error = workspace.queueError {
                RetryRow(message: error) { await workspace.refreshQueue() }
            }
            if !workspace.loadedCalendar && workspace.loadingCalendar {
                ProgressView("Loading calendar")
            }
            Section {
                if workspace.loadedCalendar && workspace.slots.isEmpty {
                    Text("No configured slots in the next 14 days.").foregroundStyle(.secondary)
                }
                ForEach(Array(workspace.slots.enumerated()), id: \.offset) { _, slot in
                    if let id = slot.postId {
                        let post = workspace.queued.first { $0.id == id }
                        let label = post?.isUnscheduled == true ? "Projected" : "Assigned"
                        Button { openRoute(.post(id)) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(workspace.dateLabel(slot.at)).font(.headline)
                                Text("\(label) · \(post?.title ?? "View post")")
                                    .foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(workspace.dateLabel(slot.at)).font(.headline)
                            Text("Available").foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            } header: {
                Text("Next 14 days · \(workspace.timeZone.identifier)")
            } footer: {
                Text("Slot assignments are a preview. Jester decides when to assign the queue.")
            }
            if workspace.loadedCalendar && !workspace.scheduledOutsideSlots.isEmpty {
                Section("Other scheduled posts") {
                    ForEach(workspace.scheduledOutsideSlots) { post in
                        PostRow(workspace: workspace, post: post, subtitle: post.scheduledAt.map(workspace.dateLabel))
                    }
                }
            }
        }
        .refreshable { await workspace.refreshAll() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh Calendar", systemImage: "arrow.clockwise") {
                    Task { await workspace.refreshAll() }
                }
                .disabled(workspace.loadingCalendar)
            }
        }
        .task {
            if !workspace.loadedQueue { await workspace.refreshQueue() }
            if !workspace.loadedCalendar { await workspace.refreshCalendar() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await workspace.refreshAll() } }
        }
    }
}
