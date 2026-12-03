import SwiftUI
import UIKit

final class ShareViewController: UIViewController {
    private var model: ShareModel?

    override func viewDidLoad() {
        super.viewDidLoad()
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        let model = ShareModel(
            providers: providers,
            onFinish: { [weak self] in
                self?.extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
            },
            onCancel: { [weak self] in
                self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
            })
        self.model = model
        let host = UIHostingController(rootView: ShareView(model: model))
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        host.didMove(toParent: self)
        Task { await model.start() }
    }
}

struct ShareView: View {
    @Bindable var model: ShareModel

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Upload to Jester")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if model.phase != .done {
                            Button("Cancel", role: .cancel) { model.cancel() }
                        }
                    }
                }
        }
        .interactiveDismissDisabled(model.phase == .uploading)
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView("Loading…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .notConfigured:
            message("Sign-in Unavailable", systemImage: "exclamationmark.triangle",
                    NativeAuthError.configuration.localizedDescription)
        case .signedOut:
            message("Open Jester and sign in", systemImage: "person.crop.circle.badge.exclamationmark",
                    "Sign in to the Jester app, then share the images again.")
        case .denied:
            message("Access Denied", systemImage: "lock", "Your account does not have access to Jester.")
        case .failed(let text):
            ContentUnavailableView {
                Label("Can't Upload", systemImage: "exclamationmark.triangle")
            } description: {
                Text(text)
            } actions: {
                Button("Try Again") { Task { await model.retry() } }
                    .buttonStyle(.borderedProminent)
            }
        case .done:
            ContentUnavailableView {
                Label("Uploaded", systemImage: "checkmark.circle")
            } description: {
                Text(model.hardSetID != nil
                     ? "The set will appear in Jester when all panels have imported."
                     : model.uploadedCount == 1
                     ? "Jester will import the image shortly."
                     : "Jester will import the \(model.uploadedCount) images shortly.")
            } actions: {
                Button("Done") { model.finish() }
                    .buttonStyle(.borderedProminent)
            }
        case .ready, .uploading:
            uploadList
            .safeAreaInset(edge: .bottom) {
                Button {
                    model.upload()
                } label: {
                    Group {
                        if model.phase == .uploading {
                            ProgressView()
                        } else {
                            Text(model.items.contains { if case .failed = $0.status { true } else { false } }
                                 ? "Retry Upload" : "Upload to Jester")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!model.canUpload)
                .padding()
                .background(.bar)
            }
        }
    }

    private var canReorder: Bool {
        model.keepTogether && model.phase == .ready && model.hardSetID == nil
    }

    private var uploadList: some View {
        List {
            if model.canGroup {
                Toggle("Keep these images together", isOn: $model.keepTogether)
                    .disabled(model.phase == .uploading || model.hardSetID != nil || model.uploadedCount > 0)
                if model.keepTogether {
                    Text("Jester saves these panels in the order shown.").font(.footnote)
                    if canReorder { EditButton() }
                }
            }
            ForEach($model.items) { $item in
                ShareItemRow(item: $item, editable: model.phase == .ready && model.hardSetID == nil)
                    .moveDisabled(!canReorder)
            }
            .onMove(perform: movePanels)
        }
    }

    private func movePanels(from offsets: IndexSet, to destination: Int) {
        guard canReorder else { return }
        model.items.move(fromOffsets: offsets, toOffset: destination)
    }

    private func message(_ title: String, systemImage: String, _ text: String) -> some View {
        ContentUnavailableView(title, systemImage: systemImage, description: Text(text))
    }
}

private struct ShareItemRow: View {
    @Binding var item: ShareModel.Item
    let editable: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if let preview = item.preview {
                    Image(uiImage: preview)
                        .resizable()
                        .scaledToFit()
                } else {
                    Rectangle().fill(.quaternary)
                        .overlay { if item.status == .loading { ProgressView() } }
                }
            }
            .frame(width: 96, height: 128)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 8) {
                Text(cropDescription)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if item.crop != nil {
                    Toggle("Keep original", isOn: $item.keepOriginal)
                        .disabled(!editable || !item.isPending)
                }
                statusView
            }
        }
        .padding(.vertical, 4)
    }

    private var cropDescription: String {
        if item.status == .loading { return "Loading…" }
        if item.animated { return "Animation, uploaded as is" }
        if item.crop == nil { return "No crop suggested" }
        return item.keepOriginal ? "Original framing" : "Auto-cropped"
    }

    @ViewBuilder
    private var statusView: some View {
        switch item.status {
        case .loading, .ready:
            EmptyView()
        case .preparing:
            Label { Text("Preparing…") } icon: { ProgressView() }.font(.footnote)
        case .uploading:
            Label { Text("Uploading…") } icon: { ProgressView() }.font(.footnote)
        case .uploaded:
            Label("Uploaded", systemImage: "checkmark.circle.fill").font(.footnote).foregroundStyle(.green)
        case .unsupported(let text), .failed(let text):
            Label(text, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.red)
        }
    }
}
