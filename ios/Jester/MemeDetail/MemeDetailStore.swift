import Foundation
import Observation

/// State for one meme detail screen.
@MainActor
@Observable
final class MemeDetailStore {
    let api: JesterAPI
    let id: String

    /// The server version the edits are based on.
    private(set) var original: MemeDetail?
    var edits: MemeDetailEdits?
    /// A newer server version found while there were unsaved edits.
    private(set) var latest: MemeDetail?
    /// Load failure when nothing is shown yet.
    private(set) var loadError: String?
    /// Failure of the last action; the meme stays on screen.
    var actionError: String?
    private(set) var loading = false
    private(set) var working = false
    private(set) var requesting: Set<MemeAnalysisKind> = []
    private(set) var deleted = false

    init(api: JesterAPI, id: String) {
        self.api = api
        self.id = id
    }

    var isDirty: Bool {
        guard let original, let edits else { return false }
        return !edits.changedFields(from: original).isEmpty
    }

    var canChange: Bool { original != nil && latest == nil && !working && !loading && !deleted }

    var isPolling: Bool { original?.hasActiveAnalysis == true }

    func isSearching(_ kind: MemeAnalysisKind) -> Bool {
        requesting.contains(kind) || original?.isRunning(kind) == true
    }

    /// Fields that changed on the server and that the user also edited.
    var conflictingFields: [MemeTextField] {
        guard let original, let latest, let edits else { return [] }
        return edits.dirtyFields(from: original).filter {
            MemeDetailEdits.serverValue($0, original) != MemeDetailEdits.serverValue($0, latest)
        }
    }

    // MARK: Loading

    func refresh() async {
        guard !loading, !deleted else { return }
        loading = true
        defer { loading = false }
        do {
            let meme = try await api.memeDetail(id)
            try Task.checkCancellation()
            reconcile(meme)
        } catch {
            guard !Task.isCancelled else { return }
            if original == nil { loadError = error.localizedDescription } else { actionError = error.localizedDescription }
        }
    }

    /// Refreshes every `interval` while an analysis is queued or running.
    func pollWhileActive(every interval: Duration = .seconds(3)) async {
        while isPolling, !Task.isCancelled {
            do { try await Task.sleep(for: interval) } catch { return }
            guard !working else { continue }
            await refresh()
        }
    }

    /// A refreshed server version: adopt it unless that would discard edits.
    func reconcile(_ meme: MemeDetail) {
        loadError = nil
        guard let original, let edits, !edits.dirtyFields(from: original).isEmpty else {
            adopt(meme)
            return
        }
        if meme.updatedAt == original.updatedAt {
            // Same version (analysis rows may still change): keep the edits.
            self.original = meme
            self.edits = edits.rebased(from: original, onto: meme)
        } else {
            latest = meme
        }
    }

    func adopt(_ meme: MemeDetail) {
        original = meme
        edits = MemeDetailEdits(meme)
        latest = nil
        loadError = nil
    }

    func useServerVersion() {
        guard let latest else { return }
        adopt(latest)
        actionError = nil
    }

    /// Bases the local edits on the newer server version.
    func keepMyEdits() {
        guard let latest, let original, let edits else { return }
        self.edits = edits.rebased(from: original, onto: latest)
        self.original = latest
        self.latest = nil
        actionError = nil
    }

    // MARK: Writes

    /// Saves the changed text fields.
    func save() async {
        guard let original, let edits else { return }
        let patch = edits.patch(from: original)
        guard !patch.isEmpty else { return }
        await mutate(patch, saving: edits.changedFields(from: original))
    }

    func setStatus(_ status: MemeStatus) async {
        guard original?.status != status else { return }
        await mutate(MemeDetailPatch(status: status))
    }

    /// Tapping the current rating clears it, like the web console.
    func rate(_ stars: Int) async {
        guard (1...5).contains(stars), let original else { return }
        await mutate(MemeDetailPatch(rating: .some(original.summary.rating == stars ? nil : stars)))
    }

    func addTag(_ name: String) async -> Bool {
        let tag = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !tag.isEmpty, let original else { return false }
        let names = original.tags.map(\.name)
        guard !names.contains(tag) else { return true }
        return await mutate(MemeDetailPatch(tags: names + [tag]))
    }

    /// Removes a user tag. AI tags stay; the server only replaces user tags.
    func removeTag(_ name: String) async {
        guard let original, original.tags.contains(where: { $0.name == name && $0.source == "user" }) else { return }
        await mutate(MemeDetailPatch(tags: original.tags.map(\.name).filter { $0 != name }))
    }

    /// "Keep this": this meme is no longer a duplicate of another.
    func unlinkDuplicateOf() async {
        guard original?.summary.duplicateOfId != nil else { return }
        await mutate(MemeDetailPatch(duplicateOfId: .some(nil)))
    }

    /// Unlinks another meme that is marked as a duplicate of this one.
    func unlinkDuplicate(_ duplicate: Meme) async {
        guard canChange else { return }
        working = true
        actionError = nil
        defer { working = false }
        do {
            _ = try await api.patchMeme(duplicate.id, expecting: duplicate.updatedAt,
                                        patch: MemeDetailPatch(duplicateOfId: .some(nil)))
            let meme = try await api.memeDetail(id)
            reconcile(meme)
        } catch {
            guard !Task.isCancelled else { return }
            if error is MemeDetailConflict {
                actionError = "That duplicate changed on the server. Review it and try again."
                if let meme = try? await api.memeDetail(id) { reconcile(meme) }
            } else {
                await fail(error)
            }
        }
    }

    @discardableResult
    private func mutate(_ patch: MemeDetailPatch, saving fields: [MemeTextField] = []) async -> Bool {
        guard canChange, let original else { return false }
        working = true
        actionError = nil
        defer { working = false }
        do {
            let updated = try await api.patchMeme(id, expecting: original.updatedAt, patch: patch)
            applyOwnWrite(updated, saved: fields)
            return true
        } catch let conflict as MemeDetailConflict {
            if let edits, !edits.dirtyFields(from: original).isEmpty { latest = conflict.current } else { adopt(conflict.current) }
            actionError = conflict.localizedDescription
            return false
        } catch {
            if !Task.isCancelled { await fail(error) }
            return false
        }
    }

    /// The server's response to our own write: unsaved edits to fields the
    /// write did not touch survive.
    private func applyOwnWrite(_ meme: MemeDetail, saved: [MemeTextField] = []) {
        guard let original, let edits else { return adopt(meme) }
        var next = edits.rebased(from: original, onto: meme)
        let server = MemeDetailEdits(meme)
        for field in saved { next[field] = server[field] }
        self.original = meme
        self.edits = next
        latest = nil
    }

    private func fail(_ error: any Error) async {
        actionError = error.localizedDescription
        if let error = error as? JesterError, error.requiresRefresh,
           let meme = try? await api.memeDetail(id) {
            reconcile(meme)
        }
    }

    // MARK: Analyses and attribution

    func runAnalysis(_ kind: MemeAnalysisKind) async {
        guard original != nil, !deleted, !isSearching(kind) else { return }
        requesting.insert(kind)
        actionError = nil
        defer { requesting.remove(kind) }
        do {
            _ = try await api.requestMemeAnalysis(id, kind: kind)
            let meme = try await api.memeDetail(id)
            reconcile(meme)
        } catch {
            guard !Task.isCancelled else { return }
            actionError = JesterError.analysisMessage(error)
            if case .rejected(409, _, _)? = error as? JesterError, let meme = try? await api.memeDetail(id) {
                reconcile(meme)
            }
        }
    }

    func confirm(_ candidate: AttributionCandidate) async {
        await attribution { try await $0.confirmAttribution(memeID: $1, candidateID: candidate.id) }
    }

    func reject(_ candidate: AttributionCandidate) async {
        await attribution { try await $0.rejectAttribution(memeID: $1, candidateID: candidate.id) }
    }

    private func attribution(_ action: (JesterAPI, String) async throws -> MemeDetail) async {
        guard canChange else { return }
        working = true
        actionError = nil
        defer { working = false }
        do {
            applyOwnWrite(try await action(api, id))
        } catch {
            if !Task.isCancelled { await fail(error) }
        }
    }

    // MARK: Drafts and deletion

    /// Creates a draft with this meme (or its whole hard set) and returns it.
    func createDraft(in workspace: Workspace) async -> Post? {
        guard canChange, let original, original.draftBlocker == nil else { return nil }
        working = true
        actionError = nil
        defer { working = false }
        do {
            return try await workspace.createDraft(memeIDs: original.draftMemeIDs)
        } catch {
            if !Task.isCancelled { await fail(error) }
            return nil
        }
    }

    /// Admin only. Returns true once the meme is gone.
    func delete() async -> Bool {
        guard canChange, original?.canDelete == true else { return false }
        working = true
        actionError = nil
        defer { working = false }
        do {
            try await api.deleteMeme(id)
            deleted = true
            return true
        } catch {
            guard !Task.isCancelled else { return false }
            if case .rejected(404, _, _)? = error as? JesterError {
                deleted = true
                return true
            }
            await fail(error)
            return false
        }
    }
}
