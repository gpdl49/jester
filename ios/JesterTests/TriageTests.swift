import Foundation
import XCTest
@testable import Jester

final class TriageTests: XCTestCase {
    static func id(_ n: Int) -> String { String(format: "0190a000-0000-7000-8000-%012d", n) }

    static func candidate(_ n: Int, status: String = "scored", probability: Double? = 0.9) -> String {
        let p = probability.map { "\($0)" } ?? "null"
        let result = probability.map { #"{"memeProbability":\#($0),"kind":"reaction_image","reason":"A face"}"# } ?? "null"
        return """
        {"id":"\(id(n))","immichId":"imm-\(n)","originalFileName":"IMG_\(n).PNG","mimeType":"image/png",
        "width":1170,"height":2532,"fileCreatedAt":"2030-01-02T03:04:05.000Z","prefilterScore":4,
        "prefilterSignals":{"mime":true},"smartHits":["meme"],"triageStatus":"\(status)",
        "memeProbability":\(p),"triageResult":\(result),"memeId":null,"error":null,
        "previewUrl":"/api/triage/\(id(n))/preview"}
        """
    }

    static func page(_ ns: [Int], next: String? = nil, status: String = "scored") -> String {
        let cursor = next.map { "\"\($0)\"" } ?? "null"
        return "{\"items\":[\(ns.map { candidate($0, status: status) }.joined(separator: ","))],\"nextCursor\":\(cursor)}"
    }

    static func decisions(_ request: URLRequest) -> [[String: Any]] {
        request.jsonBody["decisions"] as? [[String: Any]] ?? []
    }

    // MARK: API

    func testListRequestsStatusMinimumCursorAndLimit() async throws {
        let script = ScriptTransport([
            { request in
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(request.url?.path, "/api/triage")
                let query = Dictionary(uniqueKeysWithValues: request.queryItems.map { ($0.name, $0.value ?? "") })
                XCTAssertEqual(query, ["status": "accepted", "minProbability": "0.8", "cursor": "abc", "limit": "25"])
                return Fixture.reply(request, Self.page([1], next: Self.id(1), status: "accepted"))
            }
        ])
        let page = try await JesterAPI.scripted(script).triage(status: .accepted, minProbability: 0.8000000001, cursor: "abc", limit: 25)
        XCTAssertEqual(page.items.map(\.id), [Self.id(1)])
        XCTAssertEqual(page.nextCursor, Self.id(1))
        XCTAssertEqual(page.items.first?.triageStatus, .accepted)
    }

    func testListOmitsMinimumByDefault() async throws {
        let script = ScriptTransport([
            { request in
                XCTAssertEqual(request.queryItems.map(\.name).sorted(), ["limit", "status"])
                XCTAssertEqual(request.queryItems.first { $0.name == "status" }?.value, "scored")
                return Fixture.reply(request, Self.page([]))
            }
        ])
        let page = try await JesterAPI.scripted(script).triage()
        XCTAssertTrue(page.items.isEmpty)
    }

    func testCandidateDecodesFullAndSparsePayloads() async throws {
        let sparse = """
        {"id":"\(Self.id(2))","triageStatus":"pending","memeProbability":null,"triageResult":null,"previewUrl":"/api/triage/\(Self.id(2))/preview"}
        """
        let future = """
        {"id":"\(Self.id(3))","originalFileName":"x.png","triageStatus":"quarantined","triageResult":{"kind":"meme"},
        "previewUrl":"/api/triage/\(Self.id(3))/preview","newField":1}
        """
        let script = ScriptTransport([{ Fixture.reply($0, "{\"items\":[\(Self.candidate(1)),\(sparse),\(future)],\"nextCursor\":null}") }])
        let items = try await JesterAPI.scripted(script).triage().items
        let full = items[0]
        XCTAssertEqual(full.originalFileName, "IMG_1.PNG")
        XCTAssertEqual(full.percent, "90%")
        XCTAssertEqual(full.triageResult?.kindTitle, "Reaction image")
        XCTAssertEqual(full.reasonText, "Reaction image: A face")
        XCTAssertEqual(full.dimensions, "1170 × 2532")
        XCTAssertNotNil(full.fileCreatedAt)
        XCTAssertEqual(full.smartHits, ["meme"])
        XCTAssertEqual(items[1].triageStatus, .pending)
        XCTAssertNil(items[1].percent)
        XCTAssertEqual(items[1].reasonText, "Not yet triaged")
        XCTAssertNil(items[2].triageStatus, "unknown statuses still decode")
        XCTAssertNil(items[2].triageResult, "an incomplete result is dropped, not fatal")
    }

    func testDecisionsAreChunkedAtTwoHundred() async throws {
        let decisions = (0..<450).map { TriageDecisionItem(immichAssetId: Self.id($0), decision: $0.isMultiple(of: 3) ? .reject : .accept) }
        let sizes = [200, 200, 50]
        let script = ScriptTransport(sizes.enumerated().map { chunk, size -> ScriptTransport.Step in
            { request in
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.url?.path, "/api/triage/decisions")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                let body = Self.decisions(request)
                XCTAssertEqual(body.count, size)
                XCTAssertEqual(body.first?["immichAssetId"] as? String, Self.id(chunk * 200))
                XCTAssertEqual(body.first?["decision"] as? String, (chunk * 200).isMultiple(of: 3) ? "reject" : "accept")
                return Fixture.reply(request, "{\"accepted\":\(size - 1),\"rejected\":1}")
            }
        })
        let result = try await JesterAPI.scripted(script).decideTriage(decisions)
        XCTAssertEqual(result, TriageDecisionsResult(accepted: 447, rejected: 3))
        let remaining = await script.remaining
        XCTAssertEqual(remaining, 0)
    }

    func testDecisionsRejectNonUUIDsWithoutSending() async {
        let script = ScriptTransport([])
        do {
            _ = try await JesterAPI.scripted(script).decideTriage([TriageDecisionItem(immichAssetId: "../memes", decision: .accept)])
            XCTFail("Expected invalidResponse")
        } catch {
            XCTAssertEqual(error as? JesterError, .invalidResponse)
        }
        let requests = await script.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testAcceptAboveAndResetRequests() async throws {
        let script = ScriptTransport([
            { request in
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.url?.path, "/api/triage/accept-above")
                XCTAssertEqual(request.jsonBody["minProbability"] as? Double, 0.85)
                return Fixture.reply(request, #"{"accepted":7}"#)
            },
            { request in
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.url?.path, "/api/triage/\(Self.id(4))/reset")
                XCTAssertNil(request.httpBody)
                return Fixture.reply(request, Self.candidate(4))
            }
        ])
        let api = JesterAPI.scripted(script)
        let accepted = try await api.acceptTriage(above: 0.85)
        XCTAssertEqual(accepted.accepted, 7)
        let reset = try await api.resetTriage(Self.id(4))
        XCTAssertEqual(reset.id, Self.id(4))
        do {
            _ = try await api.resetTriage("not-a-uuid")
            XCTFail("Expected invalidResponse")
        } catch {
            XCTAssertEqual(error as? JesterError, .invalidResponse)
        }
        do {
            _ = try await api.acceptTriage(above: 1.5)
            XCTFail("Expected invalidResponse")
        } catch {
            XCTAssertEqual(error as? JesterError, .invalidResponse)
        }
    }

    func testProbabilityValueFormatting() {
        XCTAssertEqual(JesterAPI.probabilityValue(0.8), "0.8")
        XCTAssertEqual(JesterAPI.probabilityValue(0.7000000001), "0.7")
        XCTAssertEqual(JesterAPI.probabilityValue(0.95), "0.95")
        XCTAssertEqual(JesterAPI.probabilityValue(1), "1")
        XCTAssertEqual(JesterAPI.probabilityValue(0), "0")
    }

    // MARK: Selection

    func testSelectionToggleRangeAndRemoval() {
        var selection = TriageSelection(itemIDs: ["a", "b", "c", "d", "e"])
        XCTAssertEqual(selection.focusedID, "a")
        selection.toggle("b")
        XCTAssertEqual(selection.focusedID, "b")
        selection.selectRange(to: 3)
        XCTAssertEqual(selection.orderedSelection, ["b", "c", "d"])
        XCTAssertEqual(selection.focusedID, "d")
        selection.toggle("c")
        XCTAssertEqual(selection.orderedSelection, ["b", "d"])
        selection.selectRange(toID: "a")
        XCTAssertEqual(selection.orderedSelection, ["a", "b", "c", "d"])

        selection.focus(4)
        selection.remove(["e", "b"])
        XCTAssertEqual(selection.itemIDs, ["a", "c", "d"])
        XCTAssertEqual(selection.focusedID, "d", "focus clamps to the last item")
        XCTAssertEqual(selection.orderedSelection, ["a", "c", "d"])
        XCTAssertNil(selection.anchorIndex)

        selection.selectAll()
        XCTAssertTrue(selection.allSelected)
        selection.clear()
        XCTAssertTrue(selection.isEmpty)
    }

    func testSelectionFocusMovesWithinBoundsAndFollowsItems() {
        var selection = TriageSelection(itemIDs: ["a", "b", "c"])
        selection.focusPrevious()
        XCTAssertEqual(selection.focusedID, "a")
        selection.focusNext(); selection.focusNext(); selection.focusNext()
        XCTAssertEqual(selection.focusedID, "c")
        selection.toggle("b")
        selection.toggle("unknown")
        XCTAssertEqual(selection.orderedSelection, ["b"])

        selection.setItems(["z", "c", "a"])
        XCTAssertEqual(selection.focusedID, "c", "focus follows the focused ID")
        XCTAssertTrue(selection.isEmpty, "selections that disappear are dropped")

        selection.setItems([])
        XCTAssertNil(selection.focusedID)
        selection.focusNext()
        selection.selectRange(to: 2)
        XCTAssertEqual(selection.focusedIndex, -1)
    }

    // MARK: Store

    @MainActor
    func testStoreLoadsPagesAndStopsOnRepeatedCursor() async {
        let script = ScriptTransport([
            { Fixture.reply($0, Self.page([1, 2], next: "c1")) },
            { request in
                XCTAssertEqual(request.queryItems.first { $0.name == "cursor" }?.value, "c1")
                return Fixture.reply(request, Self.page([2, 3], next: "c1"))
            }
        ])
        let store = TriageStore(api: .scripted(script))
        await store.reload()
        XCTAssertEqual(store.visible.map(\.id), [Self.id(1), Self.id(2)])
        XCTAssertTrue(store.hasMore)
        await store.loadMoreIfNeeded(near: Self.id(2))
        XCTAssertEqual(store.visible.map(\.id), [Self.id(1), Self.id(2), Self.id(3)], "duplicates are dropped")
        XCTAssertFalse(store.hasMore, "a cursor that does not move ends paging")
        await store.loadMore()
        let remaining = await script.remaining
        XCTAssertEqual(remaining, 0)
    }

    @MainActor
    func testFilterChangeReloadsWithNewQuery() async {
        let script = ScriptTransport([
            { Fixture.reply($0, Self.page([1])) },
            { request in
                XCTAssertEqual(request.queryItems.first { $0.name == "status" }?.value, "rejected")
                return Fixture.reply(request, Self.page([5], status: "rejected"))
            },
            { request in
                XCTAssertEqual(request.queryItems.first { $0.name == "minProbability" }?.value, "0.9")
                return Fixture.reply(request, Self.page([], status: "rejected"))
            }
        ])
        let store = TriageStore(api: .scripted(script), isAdmin: true)
        await store.reload()
        XCTAssertTrue(store.canDecide)
        XCTAssertFalse(store.canReset)
        await store.setStatus(.rejected)
        XCTAssertEqual(store.visible.map(\.id), [Self.id(5)])
        XCTAssertFalse(store.canDecide)
        XCTAssertTrue(store.canReset)
        XCTAssertFalse(store.canAcceptAbove)
        await store.setMinProbability(0.9)
        XCTAssertTrue(store.visible.isEmpty)
        XCTAssertEqual(store.emptyMessage, "No candidates with the status \u{201C}Rejected\u{201D}.")
    }

    @MainActor
    func testDecisionsWaitForUndoWindowThenFlush() async {
        let script = ScriptTransport([
            { Fixture.reply($0, Self.page([1, 2, 3])) },
            { request in
                let body = Self.decisions(request)
                XCTAssertEqual(body.map { $0["immichAssetId"] as? String }, [Self.id(1), Self.id(3)])
                XCTAssertEqual(body.map { $0["decision"] as? String }, ["accept", "reject"])
                return Fixture.reply(request, #"{"accepted":1,"rejected":1}"#)
            }
        ])
        let store = TriageStore(api: .scripted(script), undoSeconds: 60)
        await store.reload()
        store.decide([Self.id(1)], .accept)
        store.decide([Self.id(3)], .reject)
        XCTAssertEqual(store.visible.map(\.id), [Self.id(2)], "decided candidates hide immediately")
        XCTAssertEqual(store.pending.count, 2)
        XCTAssertEqual(store.secondsRemaining, 60)
        var sent = await script.requests.count
        XCTAssertEqual(sent, 1, "nothing is sent during the undo window")

        await store.flush()
        XCTAssertTrue(store.pending.isEmpty)
        XCTAssertEqual(store.visible.map(\.id), [Self.id(2)])
        XCTAssertNil(store.actionError)
        sent = await script.requests.count
        XCTAssertEqual(sent, 2)
    }

    @MainActor
    func testUndoRestoresWithoutSending() async {
        let script = ScriptTransport([{ Fixture.reply($0, Self.page([1, 2])) }])
        let store = TriageStore(api: .scripted(script), undoSeconds: 60)
        await store.reload()
        store.toggle(Self.id(1))
        store.toggle(Self.id(2))
        XCTAssertTrue(store.selecting)
        store.decideSelected(.reject)
        XCTAssertTrue(store.visible.isEmpty)
        XCTAssertTrue(store.selection.isEmpty)
        store.undo()
        XCTAssertEqual(store.visible.map(\.id), [Self.id(1), Self.id(2)])
        XCTAssertTrue(store.pending.isEmpty)
        await store.flush()
        let sent = await script.requests.count
        XCTAssertEqual(sent, 1)
    }

    @MainActor
    func testCountdownFlushesAutomatically() async throws {
        let script = ScriptTransport([
            { Fixture.reply($0, Self.page([1])) },
            { Fixture.reply($0, #"{"accepted":1,"rejected":0}"#) }
        ])
        let store = TriageStore(api: .scripted(script), undoSeconds: 2, tick: .milliseconds(5))
        await store.reload()
        store.decide([Self.id(1)], .accept)
        for _ in 0..<200 where !store.pending.isEmpty || !store.inFlight.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(store.pending.isEmpty)
        XCTAssertTrue(store.visible.isEmpty)
        let sent = await script.requests.count
        XCTAssertEqual(sent, 2)
    }

    @MainActor
    func testSelectAllDecisionsAreChunked() async {
        let ids = Array(0..<250)
        let script = ScriptTransport([
            { Fixture.reply($0, Self.page(ids)) },
            { request in
                XCTAssertEqual(Self.decisions(request).count, 200)
                return Fixture.reply(request, #"{"accepted":200,"rejected":0}"#)
            },
            { request in
                XCTAssertEqual(Self.decisions(request).count, 50)
                return Fixture.reply(request, #"{"accepted":50,"rejected":0}"#)
            }
        ])
        let store = TriageStore(api: .scripted(script), pageSize: 250, undoSeconds: 60)
        await store.reload()
        store.selectAll()
        XCTAssertEqual(store.selection.count, 250)
        store.decideSelectionOrFocus(.accept)
        await store.flush()
        XCTAssertTrue(store.visible.isEmpty)
        XCTAssertNil(store.actionError)
    }

    @MainActor
    func testFailedDecisionsSurfaceErrorAndReload() async {
        let script = ScriptTransport([
            { Fixture.reply($0, Self.page([1, 2])) },
            { Fixture.reply($0, #"{"error":"feature_disabled","message":"Triage is switched off."}"#, status: 503) },
            { Fixture.reply($0, Self.page([1, 2])) }
        ])
        let store = TriageStore(api: .scripted(script), undoSeconds: 60)
        await store.reload()
        store.decide([Self.id(1)], .accept)
        await store.flush()
        XCTAssertEqual(store.actionError, "Unavailable: Triage is switched off.")
        XCTAssertEqual(store.visible.map(\.id), [Self.id(1), Self.id(2)], "the candidate returns after a failure")
    }

    @MainActor
    func testPartiallyAppliedDecisionsReload() async {
        let script = ScriptTransport([
            { Fixture.reply($0, Self.page([1, 2, 3])) },
            { Fixture.reply($0, #"{"accepted":1,"rejected":0}"#) },
            { Fixture.reply($0, Self.page([3])) }
        ])
        let store = TriageStore(api: .scripted(script), undoSeconds: 60)
        await store.reload()
        store.decide([Self.id(1), Self.id(2)], .accept)
        await store.flush()
        XCTAssertEqual(store.notice, "Accepted 1. Some candidates were already decided.")
        XCTAssertEqual(store.visible.map(\.id), [Self.id(3)])
    }

    @MainActor
    func testLoadErrorIsShownAndDecisionsIgnoredOutsideDecidableStatuses() async {
        let script = ScriptTransport([
            { Fixture.reply($0, #"{"error":"forbidden","message":"Nope."}"#, status: 403) },
            { Fixture.reply($0, Self.page([1], status: "accepted")) }
        ])
        let store = TriageStore(api: .scripted(script))
        await store.reload()
        XCTAssertEqual(store.loadError, "Nope.")
        await store.setStatus(.accepted)
        XCTAssertNil(store.loadError)
        store.decide([Self.id(1)], .reject)
        XCTAssertTrue(store.pending.isEmpty)
        XCTAssertEqual(store.visible.count, 1)
    }

    @MainActor
    func testViewerDecidesAndAdvances() async {
        let script = ScriptTransport([{ Fixture.reply($0, Self.page([1, 2, 3])) }])
        let store = TriageStore(api: .scripted(script), undoSeconds: 60)
        await store.reload()
        store.view(Self.id(2))
        XCTAssertEqual(store.viewedIndex, 1)
        store.decideViewed(.accept)
        XCTAssertEqual(store.viewedID, Self.id(3), "the next candidate is shown")
        store.decideViewed(.reject)
        XCTAssertEqual(store.viewedID, Self.id(1), "falls back to the previous one at the end")
        store.move(by: 1)
        XCTAssertEqual(store.viewedID, Self.id(1), "no candidate after the last")
        store.undo()
        XCTAssertEqual(store.viewedID, Self.id(3), "undo shows the last undone candidate")
        XCTAssertEqual(store.visible.count, 3)
        store.move(by: -1)
        XCTAssertEqual(store.viewedID, Self.id(2))
        store.view(nil)
        store.move(by: 1)
        XCTAssertEqual(store.selection.focusedID, Self.id(3), "j/k move the grid focus when the viewer is closed")
    }

    @MainActor
    func testKeyboardDecisionUsesSelectionThenFocus() async {
        let script = ScriptTransport([{ Fixture.reply($0, Self.page([1, 2, 3])) }])
        let store = TriageStore(api: .scripted(script), undoSeconds: 60)
        await store.reload()
        store.focus(Self.id(2))
        store.decideSelectionOrFocus(.reject)
        XCTAssertEqual(store.pending.map(\.candidate.id), [Self.id(2)])
        XCTAssertEqual(store.pending.first?.decision, .reject)
        store.toggle(Self.id(3))
        store.decideSelectionOrFocus(.accept)
        XCTAssertEqual(store.pending.map(\.candidate.id), [Self.id(2), Self.id(3)])
        XCTAssertEqual(store.visible.map(\.id), [Self.id(1)])
        store.decideSelected(.accept)
        XCTAssertEqual(store.pending.count, 2, "the selection bar needs an explicit selection")
    }

    // MARK: Admin

    @MainActor
    func testAcceptAboveRequiresAdminAndReloads() async {
        let script = ScriptTransport([
            { Fixture.reply($0, Self.page([1, 2])) },
            { request in
                XCTAssertEqual(request.url?.path, "/api/triage/accept-above")
                XCTAssertEqual(request.jsonBody["minProbability"] as? Double, 0.8)
                return Fixture.reply(request, #"{"accepted":2}"#)
            },
            { Fixture.reply($0, Self.page([])) }
        ])
        let store = TriageStore(api: .scripted(script), isAdmin: false)
        await store.reload()
        let refused = await store.acceptAbove(0.8)
        XCTAssertFalse(refused)
        var sent = await script.requests.count
        XCTAssertEqual(sent, 1, "non-admins never send accept-above")

        store.isAdmin = true
        let accepted = await store.acceptAbove(0.8)
        XCTAssertTrue(accepted)
        XCTAssertEqual(store.notice, "Accepted 2 candidates at or above 80%.")
        XCTAssertTrue(store.visible.isEmpty)
        sent = await script.requests.count
        XCTAssertEqual(sent, 3)
    }

    @MainActor
    func testAcceptAboveForbiddenShowsServerMessage() async {
        let script = ScriptTransport([
            { Fixture.reply($0, Self.page([1])) },
            { Fixture.reply($0, #"{"error":"forbidden","message":"Admins only."}"#, status: 403) }
        ])
        let store = TriageStore(api: .scripted(script), isAdmin: true)
        await store.reload()
        let ok = await store.acceptAbove(0.9)
        XCTAssertFalse(ok)
        XCTAssertEqual(store.actionError, "Admins only.")
        XCTAssertEqual(store.visible.count, 1)
    }

    @MainActor
    func testResetRemovesCandidateFromDecidedList() async {
        let script = ScriptTransport([
            { Fixture.reply($0, Self.page([1, 2], status: "rejected")) },
            { request in
                XCTAssertEqual(request.url?.path, "/api/triage/\(Self.id(1))/reset")
                return Fixture.reply(request, Self.candidate(1, status: "scored"))
            }
        ])
        let store = TriageStore(api: .scripted(script), isAdmin: true)
        await store.setStatus(.rejected)
        let ok = await store.reset(Self.id(1))
        XCTAssertTrue(ok)
        XCTAssertEqual(store.visible.map(\.id), [Self.id(2)])
        XCTAssertEqual(store.notice, "Returned IMG_1.PNG to review.")
    }

    @MainActor
    func testResetConflictShowsMessageAndRefreshes() async {
        let script = ScriptTransport([
            { Fixture.reply($0, Self.page([1], status: "accepted")) },
            { Fixture.reply($0, #"{"error":"conflict","message":"Asset has already been imported"}"#, status: 409) },
            { Fixture.reply($0, Self.page([], status: "accepted")) }
        ])
        let store = TriageStore(api: .scripted(script), isAdmin: true)
        await store.setStatus(.accepted)
        let ok = await store.reset(Self.id(1))
        XCTAssertFalse(ok)
        XCTAssertEqual(store.actionError, "Asset has already been imported")
        XCTAssertTrue(store.visible.isEmpty, "a conflict refreshes the list")
    }

    @MainActor
    func testResetRefusedForNonAdmins() async {
        let script = ScriptTransport([])
        let store = TriageStore(api: .scripted(script), isAdmin: false)
        let ok = await store.reset(Self.id(1))
        XCTAssertFalse(ok)
        let sent = await script.requests.count
        XCTAssertEqual(sent, 0)
    }

    // MARK: Fixtures

    @MainActor
    func testFixtureRoutesServeTheStore() async {
        let store = TriageStore(api: Fixture.workspace().api, isAdmin: true, pageSize: 20, undoSeconds: 60)
        await store.reload()
        XCTAssertEqual(store.visible.count, 20)
        XCTAssertTrue(store.hasMore)
        let first = store.visible[0]
        XCTAssertEqual(first.triageStatus, .scored)
        let image = try? await store.api.media(first.previewUrl)
        XCTAssertEqual(image, Fixture.png)

        store.decide([first.id], .accept)
        await store.flush()
        XCTAssertNil(store.actionError)
        await store.reload()
        XCTAssertFalse(store.visible.contains { $0.id == first.id })

        await store.setStatus(.accepted)
        XCTAssertTrue(store.visible.contains { $0.id == first.id })
        let reset = await store.reset(first.id)
        XCTAssertTrue(reset)
        XCTAssertFalse(store.visible.contains { $0.id == first.id })
    }
}
