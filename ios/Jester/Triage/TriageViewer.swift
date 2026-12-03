import SwiftUI

/// Full-screen view of one candidate, uncropped, with accept/reject and
/// next/previous (buttons, horizontal swipe, `j`/`k` and arrow keys).
struct TriageViewer: View {
    let store: TriageStore
    @State private var dragOffset: CGFloat = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let candidate = store.viewed, let index = store.viewedIndex {
                    image(candidate)
                    details(candidate, index: index)
                } else {
                    ContentUnavailableView("Nothing to Show", systemImage: "photo")
                        .frame(maxHeight: .infinity)
                }
            }
            .navigationTitle(store.viewed?.originalFileName ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { store.view(nil) }
                        .keyboardShortcut(.cancelAction)
                }
            }
            .background { TriageKeyCommands(commands: commands) }
        }
    }

    private func image(_ candidate: TriageCandidate) -> some View {
        RemoteImage(api: store.api, path: candidate.previewUrl, contentMode: .fit)
            .id(candidate.id)
            .offset(x: dragOffset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 20)
                    .onChanged { value in
                        if abs(value.translation.width) > abs(value.translation.height) { dragOffset = value.translation.width }
                    }
                    .onEnded { value in
                        let width = value.translation.width
                        withAnimation(.snappy) { dragOffset = 0 }
                        guard abs(width) > abs(value.translation.height), abs(width) > 60 else { return }
                        store.move(by: width < 0 ? 1 : -1)
                    }
            )
            .accessibilityElement()
            .accessibilityLabel(candidate.originalFileName)
            .accessibilityAddTraits(.isImage)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: store.move(by: 1)
                case .decrement: store.move(by: -1)
                @unknown default: break
                }
            }
    }

    private func details(_ candidate: TriageCandidate, index: Int) -> some View {
        let total = store.visible.count
        return VStack(alignment: .leading, spacing: 10) {
            Text(subtitle(candidate, index: index, total: total))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Text(candidate.reasonText)
                .font(.callout)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
            if !store.pending.isEmpty { TriageUndoBanner(store: store, inline: true) }
            if let error = store.actionError {
                TriageBanner(message: error, systemImage: "exclamationmark.triangle.fill", tint: .red) { store.actionError = nil }
            }
            HStack(spacing: 12) {
                Button("Previous", systemImage: "chevron.left") { store.move(by: -1) }
                    .disabled(index == 0)
                Button("Next", systemImage: "chevron.right") { store.move(by: 1) }
                    .disabled(index >= total - 1)
                Spacer()
                if store.canDecide {
                    Button("Reject", systemImage: "xmark.circle", role: .destructive) { store.decideViewed(.reject) }
                        .buttonStyle(.bordered)
                        .tint(.red)
                    Button("Accept", systemImage: "checkmark.circle") { store.decideViewed(.accept) }
                        .buttonStyle(.borderedProminent)
                } else if store.canReset {
                    Button("Reset", systemImage: "arrow.uturn.backward") { Task { await store.reset(candidate.id) } }
                        .buttonStyle(.bordered)
                        .disabled(store.working)
                }
            }
            .labelStyle(.titleAndIcon)
            .controlSize(.large)
        }
        .padding()
        .background(.bar)
    }

    private func subtitle(_ candidate: TriageCandidate, index: Int, total: Int) -> String {
        var parts = ["\(index + 1) of \(total)\(store.hasMore ? "+" : "")"]
        if let percent = candidate.percent { parts.append(percent) }
        if let dimensions = candidate.dimensions { parts.append(dimensions) }
        if let kind = candidate.triageResult?.kindTitle { parts.append(kind) }
        return parts.joined(separator: " · ")
    }

    private var commands: [TriageKeyCommand] {
        [
            .init("Accept", "a") { store.decideViewed(.accept) },
            .init("Reject", "r") { store.decideViewed(.reject) },
            .init("Next", "j") { store.move(by: 1) },
            .init("Previous", "k") { store.move(by: -1) },
            .init("Next", .rightArrow) { store.move(by: 1) },
            .init("Previous", .leftArrow) { store.move(by: -1) },
            .init("Close", "v") { store.view(nil) },
            .init("Close", .space) { store.view(nil) },
            .init("Undo", "z", modifiers: .command) { store.undo() }
        ]
    }
}

#if DEBUG
#Preview("Viewer") {
    let store = TriageStore(api: Fixture.workspace().api, isAdmin: true)
    TriageViewer(store: store)
        .task {
            await store.reload()
            store.view(store.visible.first?.id)
        }
}
#endif
