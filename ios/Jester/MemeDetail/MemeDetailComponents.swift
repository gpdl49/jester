import SwiftUI
import UIKit

/// Sensitivity and quality flags, shown near the top of the form.
struct MemeWarningsSection: View {
    let meme: MemeDetail

    var body: some View {
        Section {
            let sensitivity = meme.summary.sensitivity?.flags ?? []
            let quality = meme.quality?.flags ?? []
            if !sensitivity.isEmpty {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sensitive content").font(.headline)
                        Text(sensitivity.joined(separator: " · "))
                    }
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                }
                .accessibilityElement(children: .combine)
            }
            if let notes = meme.summary.sensitivity?.notes, !notes.isEmpty {
                Text(notes).font(.subheadline).foregroundStyle(.secondary)
            }
            if !quality.isEmpty {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Quality").font(.headline)
                        Text(quality.joined(separator: " · "))
                    }
                } icon: {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                }
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text("Warnings")
        }
    }
}

/// Attribution: confirmed credit, credit text, candidates and the search.
struct MemeAttributionSection: View {
    let store: MemeDetailStore
    let meme: MemeDetail

    var body: some View {
        Section {
            Button(searchTitle, systemImage: store.isSearching(.attribution) ? "hourglass" : "sparkle.magnifyingglass") {
                Task { await store.runAnalysis(.attribution) }
            }
            .disabled(store.isSearching(.attribution) || store.deleted)
            if store.isSearching(.attribution) {
                HStack(spacing: 12) {
                    ProgressView()
                    VStack(alignment: .leading) {
                        Text("Searching the web for the original creator")
                        Text("Checking image matches, text, handles and watermarks.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if let confirmed = meme.attribution {
                LabeledContent("Credited", value: "\(confirmed.displayName) on \(confirmed.platformLabel)")
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Credit text").font(.subheadline).foregroundStyle(.secondary)
                TextField("e.g. @artist on Instagram", text: Binding(
                    get: { store.edits?[.creditText] ?? "" }, set: { store.edits?[.creditText] = $0 }
                ))
                .textInputAutocapitalization(.never)
                .disabled(!store.canChange)
                .accessibilityLabel("Credit text")
                Text("Included in the Instagram caption. Save to apply.").font(.caption).foregroundStyle(.secondary)
            }
            if meme.candidates.isEmpty && !store.isSearching(.attribution) {
                Text("No candidates yet. Find the creator to search the web.").foregroundStyle(.secondary)
            }
            ForEach(meme.rankedCandidates) { candidate in
                MemeCandidateRow(store: store, candidate: candidate, confirmed: meme.attribution?.id == candidate.id)
            }
        } header: {
            Text(meme.candidates.isEmpty ? "Attribution" : "Attribution · \(meme.candidates.count) candidates")
        }
    }

    private var searchTitle: String {
        if store.isSearching(.attribution) { return "Searching" }
        return meme.candidates.isEmpty && !meme.analyses.contains { $0.kind == "attribution" } ? "Find Creator" : "Search Again"
    }
}

struct MemeCandidateRow: View {
    let store: MemeDetailStore
    let candidate: AttributionCandidate
    let confirmed: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(candidate.displayName).font(.headline)
                    if let name = candidate.creatorName, candidate.handle?.isEmpty == false, !name.isEmpty {
                        Text(name).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Text(candidate.platformLabel).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if confirmed {
                    Label("Confirmed", systemImage: "checkmark.seal.fill").font(.caption.weight(.semibold)).foregroundStyle(.green)
                } else if candidate.isRejected {
                    Label("Rejected", systemImage: "xmark.circle").font(.caption.weight(.semibold)).foregroundStyle(.red)
                }
                Text("\(candidate.percent)%").font(.subheadline.monospacedDigit())
            }
            ProgressView(value: Double(candidate.percent), total: 100)
                .tint(candidate.percent > 70 ? .accentColor : candidate.percent > 40 ? .orange : .gray)
                .accessibilityHidden(true)
            if let evidence = candidate.evidence, !evidence.isEmpty {
                Text(evidence).font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                if let link = candidate.link {
                    Link(destination: link) {
                        Label("View Source", systemImage: "arrow.up.right.square")
                    }
                    .accessibilityHint(link.host ?? "")
                } else {
                    Text("No direct link").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if !confirmed {
                    Button("Confirm", systemImage: "checkmark") { Task { await store.confirm(candidate) } }
                        .accessibilityLabel("Confirm \(candidate.displayName)")
                }
                if !candidate.isRejected {
                    Button("Reject", systemImage: "xmark", role: .destructive) { Task { await store.reject(candidate) } }
                        .accessibilityLabel("Reject \(candidate.displayName)")
                }
            }
            .buttonStyle(.borderless)
            .disabled(!store.canChange)
        }
        .padding(.vertical, 4)
        .opacity(candidate.isRejected && !confirmed ? 0.6 : 1)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(candidate.displayName) on \(candidate.platformLabel), \(candidate.percent) percent confidence"
            + (confirmed ? ", confirmed" : candidate.isRejected ? ", rejected" : ""))
    }
}

/// Wraps tag chips onto as many lines as needed.
struct MemeTagFlow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
        }
    }

    private struct Row { var indices: [Int] = []; var y: CGFloat = 0; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if !row.indices.isEmpty, row.width + spacing + size.width > width {
                rows.append(row)
                row = Row(y: row.y + row.height + spacing)
            }
            row.width += (row.indices.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}

/// Full-screen original image with pinch and double-tap zoom.
struct MemeZoomView: View {
    let api: JesterAPI
    let path: String
    let label: String
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Group {
                if let image {
                    MemeZoomingImage(image: image)
                        .ignoresSafeArea(edges: .bottom)
                        .accessibilityLabel(label)
                        .accessibilityAddTraits(.isImage)
                } else if failed {
                    ContentUnavailableView {
                        Label("Image Unavailable", systemImage: "photo.badge.exclamationmark")
                    } actions: {
                        Button("Try Again") { Task { await load() } }.buttonStyle(.bordered)
                    }
                } else {
                    ProgressView("Loading original")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .toolbarBackground(.visible, for: .navigationBar)
            .task { await load() }
        }
        .preferredColorScheme(.dark)
    }

    private func load() async {
        failed = false
        do {
            let data = try await api.media(path)
            try Task.checkCancellation()
            image = UIImage(data: data)
            failed = image == nil
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}

/// A UIScrollView-backed zoomable image (SwiftUI has no zooming scroll view on iOS 17).
struct MemeZoomingImage: UIViewRepresentable {
    let image: UIImage

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 6
        scroll.bouncesZoom = true
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.backgroundColor = .black
        let view = UIImageView(image: image)
        view.contentMode = .scaleAspectFit
        view.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(view)
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            view.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            view.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            view.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            view.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
        ])
        context.coordinator.imageView = view
        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.toggleZoom(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)
        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        context.coordinator.imageView?.image = image
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate {
        var imageView: UIImageView?

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        @objc func toggleZoom(_ gesture: UITapGestureRecognizer) {
            guard let scroll = gesture.view as? UIScrollView else { return }
            if scroll.zoomScale > 1 {
                scroll.setZoomScale(1, animated: true)
            } else {
                let point = gesture.location(in: imageView)
                let size = CGSize(width: scroll.bounds.width / 3, height: scroll.bounds.height / 3)
                scroll.zoom(to: CGRect(origin: CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2), size: size),
                            animated: true)
            }
        }
    }
}
