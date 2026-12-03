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
                Text(model.queue.hardSetID != nil
                     ? "The set will appear in Jester when all panels have imported."
                     : model.queue.uploadedCount == 1
                     ? "Jester will import the image shortly."
                     : "Jester will import the \(model.queue.uploadedCount) images shortly.")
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
                            Text(model.queue.failedCount > 0 ? "Retry Upload" : "Upload to Jester")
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

    private var queue: UploadQueue { model.queue }

    private var canReorder: Bool {
        model.phase == .ready && queue.canReorder
    }

    private var uploadList: some View {
        List {
            if queue.canGroup {
                Toggle("Keep these images together", isOn: Binding(
                    get: { queue.keepTogether }, set: { queue.keepTogether = $0 }))
                    .disabled(model.phase == .uploading || !queue.canChangeGrouping)
                if queue.keepTogether {
                    Text("Jester saves these panels in the order shown.").font(.footnote)
                    if canReorder { EditButton() }
                }
            }
            ForEach(Array(queue.items.enumerated()), id: \.element.id) { index, item in
                UploadItemRow(item: item, queue: queue, position: queue.isGrouped ? index : nil)
                    .moveDisabled(!canReorder)
            }
            .onMove(perform: movePanels)
        }
    }

    private func movePanels(from offsets: IndexSet, to destination: Int) {
        guard canReorder else { return }
        queue.move(fromOffsets: offsets, toOffset: destination)
    }

    private func message(_ title: String, systemImage: String, _ text: String) -> some View {
        ContentUnavailableView(title, systemImage: systemImage, description: Text(text))
    }
}
