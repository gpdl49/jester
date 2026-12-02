import Foundation
import XCTest
@testable import Jester

private actor Script: HTTPTransport {
    typealias Step = @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)
    private var steps: [Step]
    private(set) var requests: [URLRequest] = []

    init(_ steps: [Step]) { self.steps = steps }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        guard !steps.isEmpty else {
            XCTFail("Unexpected request")
            throw JesterError.invalidResponse
        }
        return try steps.removeFirst()(request)
    }
}

private actor Expirations {
    private(set) var count = 0
    func record() { count += 1 }
}

private struct TestTokens: AccessTokenProviding {
    func accessToken(replacing rejectedToken: String?) async throws -> String {
        if let rejectedToken { XCTAssertEqual(rejectedToken, "fixture") }
        return rejectedToken == nil ? "fixture" : "refreshed"
    }
}

@MainActor
final class JesterAPITests: XCTestCase {
    private func api(_ script: Script, expirations: Expirations = Expirations()) -> JesterAPI {
        JesterAPI(
            session: JesterSession(origin: Fixture.origin, mediaHost: "objects.example.invalid", tokens: TestTokens()),
            transport: script,
            onExpiration: { await expirations.record() }
        )
    }

    func testApprovedMemesUseOpaqueCursorAndPreserveEligibility() async throws {
        let script = Script([
            { request in
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
                XCTAssertTrue(query.contains(URLQueryItem(name: "status", value: "approved")))
                XCTAssertTrue(query.contains(URLQueryItem(name: "q", value: "cats & dogs")))
                return Fixture.reply(request, "{\"items\":[\(Fixture.meme())],\"nextCursor\":\"opaque+/=\"}")
            },
            { request in
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
                XCTAssertTrue(query.contains(URLQueryItem(name: "cursor", value: "opaque+/=")))
                XCTAssertTrue(request.url!.query!.contains("%2B"))
                return Fixture.reply(request, "{\"items\":[\(Fixture.meme(Fixture.secondMemeID, owner: Fixture.draftID))],\"nextCursor\":null}")
            }
        ])
        let client = api(script)
        let first = try await client.approvedMemes(search: " cats & dogs ")
        let second = try await client.approvedMemes(cursor: first.nextCursor, search: "cats & dogs")
        XCTAssertTrue(first.items[0].canSelect(for: nil))
        XCTAssertFalse(second.items[0].canSelect(for: nil))
        XCTAssertTrue(second.items[0].canSelect(for: Fixture.draftID))
        XCTAssertNil(second.nextCursor)
    }

    func testCreatePreservesServerCaptionAndNextSlotSendsExplicitNull() async throws {
        let script = Script([
            { request in
                XCTAssertEqual(request.httpMethod, "POST")
                let body = try Self.body(request)
                XCTAssertEqual(body["status"] as? String, "draft")
                XCTAssertEqual(body["memeIds"] as? [String], [Fixture.memeID])
                XCTAssertNil(body["caption"])
                return Fixture.reply(request, Fixture.post(), status: 201)
            },
            { Fixture.reply($0, Fixture.post()) },
            { request in
                XCTAssertEqual(request.httpMethod, "PATCH")
                let body = try Self.body(request)
                XCTAssertTrue(body["scheduledAt"] is NSNull)
                XCTAssertEqual(body["status"] as? String, "queued")
                XCTAssertEqual(body["caption"] as? String, "Edited")
                XCTAssertNil(body["memeIds"])
                return Fixture.reply(request, Fixture.post(status: .queued, caption: "Edited"))
            }
        ])
        let client = api(script)
        let draft = try await client.createDraft(memeIDs: [Fixture.memeID])
        XCTAssertEqual(draft.caption, "Weekend plans")
        var edits = DraftEdits(draft)
        edits.caption = "Edited"
        let queued = try await client.update(draft, patch: edits.patch(from: draft, schedule: .nextSlot))
        XCTAssertTrue(queued.isUnscheduled)
        XCTAssertEqual(queued.renderedCaption, "Edited · #weekend")
    }

    func testExplicitDateEncodesInstantAndCancelLeavesScheduleOut() async throws {
        let script = Script([
            { Fixture.reply($0, Fixture.post()) },
            { Fixture.reply($0, Fixture.post()) },
            { request in
                let body = try Self.body(request)
                XCTAssertEqual(body["scheduledAt"] as? String, "2030-11-03T06:30:00Z")
                XCTAssertEqual(body["status"] as? String, "queued")
                return Fixture.reply(request, Fixture.post(status: .queued, scheduledAt: "2030-11-03T06:30:00.000Z"))
            },
            { Fixture.reply($0, Fixture.post(status: .queued, scheduledAt: "2030-11-03T06:30:00.000Z")) },
            { request in
                let body = try Self.body(request)
                XCTAssertEqual(body["status"] as? String, "cancelled")
                XCTAssertNil(body["scheduledAt"])
                return Fixture.reply(request, Fixture.post(status: .cancelled, scheduledAt: "2030-11-03T06:30:00.000Z"))
            }
        ])
        let client = api(script)
        let post = try await client.post(Fixture.draftID)
        let date = ISO8601DateFormatter().date(from: "2030-11-03T01:30:00-05:00")!
        let scheduled = try await client.update(post, patch: PostPatch(schedule: .explicit(date)), now: .distantPast)
        XCTAssertEqual(scheduled.scheduledAt, date)
        XCTAssertFalse(scheduled.isUnscheduled)
        let cancelled = try await client.update(scheduled, patch: PostPatch(cancel: true))
        XCTAssertEqual(cancelled.status, .cancelled)
    }

    func testReplacingImagesPreservesAltTextByMemeID() async throws {
        let client = api(Script([
            { Fixture.reply($0, Fixture.post()) },
            { Fixture.reply($0, "{\"items\":[\(Fixture.meme(Fixture.secondMemeID))],\"nextCursor\":null}") }
        ]))
        let post = try await client.post(Fixture.draftID)
        let additions = try await client.approvedMemes()
        var edits = DraftEdits(post)
        edits.memes.insert(additions.items[0], at: 0)
        let patch = edits.patch(from: post)
        XCTAssertEqual(patch.memeIds, [Fixture.secondMemeID, Fixture.memeID])
        XCTAssertEqual(patch.altTexts, [nil, "An animal meme"])
    }

    func testChangedPostBlocksPatchAndServerConflictIsPreserved() async throws {
        let script = Script([
            { Fixture.reply($0, Fixture.post()) },
            { Fixture.reply($0, Fixture.post(caption: "Changed elsewhere", date: "2030-03-10T07:00:00.124Z")) },
            { Fixture.reply($0, Fixture.post()) },
            { Fixture.reply($0, "{\"error\":\"conflict\",\"message\":\"Meme already used\"}", status: 409) }
        ])
        let client = api(script)
        let draft = try await client.post(Fixture.draftID)
        do {
            _ = try await client.update(draft, patch: PostPatch(caption: "New"))
            XCTFail("Expected stale post rejection")
        } catch { XCTAssertEqual(error as? JesterError, .postChanged) }
        do {
            _ = try await client.update(draft, patch: PostPatch(caption: "New"))
            XCTFail("Expected conflict response")
        } catch {
            XCTAssertEqual(error as? JesterError, .rejected(status: 409, code: "conflict", message: "Meme already used"))
        }
        let methods = await script.requests.compactMap(\.httpMethod)
        XCTAssertEqual(methods, ["GET", "GET", "GET", "PATCH"])
    }

    func testReorderPaginatesAndSendsOnlyCompleteUnscheduledOrder() async throws {
        let explicit = "00000000-0000-4000-8000-000000000019"
        let first = Fixture.post(Fixture.queuedID, status: .queued, detail: false)
        let second = Fixture.post(Fixture.draftID, status: .queued, detail: false)
        let scheduled = Fixture.post(explicit, status: .queued, scheduledAt: "2030-03-10T07:00:00Z", detail: false)
        let script = Script([
            { Fixture.reply($0, "{\"items\":[\(first)],\"nextCursor\":\"\(Fixture.draftID)\"}") },
            { request in
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
                XCTAssertTrue(query.contains(URLQueryItem(name: "cursor", value: Fixture.queuedID)))
                return Fixture.reply(request, "{\"items\":[\(second),\(scheduled)],\"nextCursor\":null}")
            },
            { request in
                XCTAssertEqual(request.url?.path, "/api/posts/reorder")
                let body = try Self.body(request)
                XCTAssertEqual(body["ids"] as? [String], [Fixture.draftID, Fixture.queuedID])
                return Fixture.reply(request, status: 204)
            },
            { Fixture.reply($0, "{\"items\":[\(scheduled)],\"nextCursor\":null}") }
        ])
        let client = api(script)
        let original = [Fixture.queuedID, Fixture.draftID]
        let proposed = Array(original.reversed())
        try await client.reorder(from: original, to: proposed)
        do {
            try await client.reorder(from: original, to: proposed)
            XCTFail("Expected stale queue rejection")
        } catch { XCTAssertEqual(error as? JesterError, .queueChanged) }
        let count = await script.requests.count
        XCTAssertEqual(count, 4)
    }

    func testCalendarDecodesServerSlotsAcrossDST() async throws {
        let client = api(Script([{ request in
            XCTAssertEqual(request.url?.query, "days=14")
            return Fixture.reply(request, """
            [{"at":"2030-03-10T01:30:00-05:00","postId":null},
             {"at":"2030-03-10T03:30:00-04:00","postId":"\(Fixture.queuedID)"}]
            """)
        }]))
        let slots = try await client.preview()
        XCTAssertEqual(slots[1].at.timeIntervalSince(slots[0].at), 3600)
        XCTAssertNil(slots[0].postId)
        XCTAssertEqual(slots[1].postId, Fixture.queuedID)
    }

    func testMediaRetriesExpiredSignatureWithoutSharingSessionHeaders() async throws {
        let redirect: @Sendable (URLRequest) -> (Data, HTTPURLResponse) = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
            return Fixture.reply(request, status: 302, headers: [
                "Location": "https://objects.example.invalid/meme?signature=fixture",
                "Cache-Control": "private, max-age=300"
            ])
        }
        let script = Script([
            redirect,
            { request in
                XCTAssertEqual(request.url?.host, "objects.example.invalid")
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
                return Fixture.reply(request, status: 403)
            },
            redirect,
            { request in
                XCTAssertTrue(request.allHTTPHeaderFields?.isEmpty ?? true)
                return (Fixture.png, Fixture.reply(request, headers: ["Content-Type": "image/png"]).1)
            }
        ])
        let expirations = Expirations()
        let data = try await api(script, expirations: expirations).media("/api/memes/\(Fixture.memeID)/media/thumb")
        let count = await expirations.count
        XCTAssertEqual(data, Fixture.png)
        XCTAssertEqual(count, 0)
    }

    func testOnlyExactStorageHostIsAllowedAndJSONRedirectsAreRejected() async throws {
        let script = Script([
            { Fixture.reply($0, status: 302, headers: ["Location": "https://objects.example.invalid.attacker.invalid/meme"]) },
            { Fixture.reply($0, status: 302, headers: ["Location": "https://login.example.invalid/"]) }
        ])
        let expirations = Expirations()
        let client = api(script, expirations: expirations)
        do {
            _ = try await client.media("/api/memes/\(Fixture.memeID)/media/thumb")
            XCTFail("Expected rejected storage host")
        } catch { XCTAssertEqual(error as? JesterError, .mediaUnavailable) }
        do {
            _ = try await client.preview()
            XCTFail("Expected rejected JSON redirect")
        } catch { XCTAssertEqual(error as? JesterError, .invalidResponse) }
        let count = await expirations.count
        let requests = await script.requests
        XCTAssertEqual(count, 0)
        XCTAssertEqual(requests.count, 2)
        XCTAssertTrue(requests.allSatisfy { $0.url?.host == "jester.example.invalid" })
    }

    func testUnauthorizedRefreshesOnceAndForbiddenDoesNot() async throws {
        let unauthorized: Script.Step = { request in
            Fixture.reply(request, "{\"error\":\"unauthorized\",\"message\":\"Not signed in\"}", status: 401)
        }
        let script = Script([
            unauthorized,
            { request in
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer refreshed")
                return Fixture.reply(request, """
                {"id":"viewer","sub":"subject","email":null,"username":"jester","groups":["jester"],"isAdmin":false}
                """)
            },
            unauthorized,
            unauthorized,
            { Fixture.reply($0, "{\"error\":\"forbidden\",\"message\":\"Requires group\"}", status: 403) }
        ])
        let expirations = Expirations()
        let client = api(script, expirations: expirations)
        let viewer = try await client.me()
        XCTAssertEqual(viewer.sub, "subject")
        do {
            _ = try await client.approvedMemes()
            XCTFail("Expected expired session")
        } catch { XCTAssertEqual(error as? JesterError, .signedOut) }
        do {
            _ = try await client.preview()
            XCTFail("Expected forbidden response")
        } catch {
            XCTAssertEqual(error as? JesterError, .rejected(status: 403, code: "forbidden", message: "Requires group"))
        }
        let count = await expirations.count
        let requests = await script.requests
        XCTAssertEqual(count, 1)
        XCTAssertEqual(requests.count, 5)
        XCTAssertTrue(requests.allSatisfy { $0.url?.host == "jester.example.invalid" })
        XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "Cookie") == nil })
    }

    func testDebugWorkspaceFixtureSupportsSchedulingFlow() async throws {
        let workspace = Fixture.workspace()
        await workspace.refreshAll()
        XCTAssertEqual(workspace.drafts.map(\.id), [Fixture.draftID])
        XCTAssertEqual(workspace.unscheduled.map(\.id), [Fixture.queuedID])

        let approved = try await workspace.api.approvedMemes()
        let free = approved.items.filter { $0.canSelect(for: nil) }
        XCTAssertEqual(free.map(\.id), [Fixture.thirdMemeID])

        let draft = try await workspace.api.createDraft(memeIDs: free.map(\.id))
        var edits = DraftEdits(draft)
        edits.caption = "Scheduled from fixtures"
        let queued = try await workspace.api.update(draft, patch: edits.patch(from: draft, schedule: .nextSlot))
        await workspace.refreshAll()
        XCTAssertEqual(workspace.unscheduled.map(\.id), [Fixture.queuedID, queued.id])

        await workspace.move(queued.id, by: -1)
        XCTAssertEqual(workspace.unscheduled.first?.id, queued.id)
        XCTAssertEqual(workspace.slots.first?.postId, queued.id)

        let cancelled = try await workspace.api.update(queued, patch: PostPatch(cancel: true))
        XCTAssertEqual(cancelled.status, .cancelled)
        await workspace.refreshAll()
        XCTAssertEqual(workspace.unscheduled.map(\.id), [Fixture.queuedID])
    }

    nonisolated private static func body(_ request: URLRequest) throws -> [String: Any] {
        let data = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
