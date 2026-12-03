import SwiftUI

enum WorkspacePage: String, CaseIterable, Identifiable, Hashable, Sendable {
    case dashboard, triage, library, queue, calendar, upload, activity

    var id: Self { self }

    var title: String {
        switch self {
        case .dashboard: "Dashboard"
        case .triage: "Triage"
        case .library: "Library"
        case .queue: "Queue"
        case .calendar: "Calendar"
        case .upload: "Upload"
        case .activity: "Activity"
        }
    }

    var icon: String {
        switch self {
        case .dashboard: "square.grid.2x2"
        case .triage: "rectangle.and.text.magnifyingglass"
        case .library: "photo.on.rectangle"
        case .queue: "list.bullet.rectangle"
        case .calendar: "calendar"
        case .upload: "square.and.arrow.up"
        case .activity: "clock.arrow.circlepath"
        }
    }

    /// Tabs on iPhone. The rest are listed under More.
    static let primary: [WorkspacePage] = [.dashboard, .triage, .library, .queue]
    static let secondary: [WorkspacePage] = [.calendar, .upload, .activity]

    /// On iPad, list-style pages keep a detail column for the post or meme
    /// they open. Wide pages use the full width and push instead.
    var hasDetailColumn: Bool {
        switch self {
        case .library, .queue, .calendar: true
        case .dashboard, .triage, .upload, .activity: false
        }
    }
}

/// The root view of each page. Each case belongs to one slice (ios/SLICES.md).
struct PageView: View {
    let workspace: Workspace
    let page: WorkspacePage

    var body: some View {
        switch page {
        case .dashboard: DashboardView(workspace: workspace)
        case .triage: TriageView(workspace: workspace)
        case .library: LibraryView(workspace: workspace)
        case .queue: QueueView(workspace: workspace)
        case .calendar: CalendarView(workspace: workspace)
        case .upload: UploadView(workspace: workspace)
        case .activity: ActivityView(workspace: workspace)
        }
    }
}
