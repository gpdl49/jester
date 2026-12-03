import Foundation
import XCTest
@testable import Jester

private let slideshowExtra = #","kind":"reel","hardSet":true,"slideshow":{"secondsPerPanel":4,"finishInInstagram":false}"#
private let manualExtra = #","kind":"reel","hardSet":true,"slideshow":{"secondsPerPanel":4,"finishInInstagram":true}"#
private let failedExtra = #","error":"Instagram rejected the image","attempts":3"#

@MainActor
final class PostsTests: XCTestCase {

    private func load(_ json: String) async throws -> Post {
        try await JesterAPI.scripted(ScriptTransport([{ Fixture.reply($0, json) }])).post(Fixture.draftID)
    }

    // MARK: Publish now

    func testPublishNowComparesLatestVersionThenPostsOnce() async throws {
        let draft = try await load(Fixture.post())
        let script = ScriptTransport([
            { request in
                XCTAssertEqual(request.httpMethod, "GET")
                return Fixture.reply(request, Fixture.post())
            },
            { request in
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.url?.path, "/api/posts/\(Fixture.draftID)/publish-now")
                XCTAssertNil(request.httpBody)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
                return Fixture.reply(request, Fixture.post(status: .queued, scheduledAt: "2030-03-10T07:00:01.000Z"), status: 202)
            }
        ])
        let published = try await JesterAPI.scripted(script).publishNow(draft)
        XCTAssertEqual(published.status, .queued)
        XCTAssertNotNil(published.scheduledAt)
        XCTAssertTrue(published.isPublishingSoon(now: .distantFuture))
        let remaining = await script.remaining
        XCTAssertEqual(remaining, 0)
    }

    func testPublishNowStopsWhenThePostChanged() async throws {
        let draft = try await load(Fixture.post())
        let script = ScriptTransport([
            { Fixture.reply($0, Fixture.post(date: "2030-03-10T07:00:09.000Z")) }
        ])
        do {
            _ = try await JesterAPI.scripted(script).publishNow(draft)
            XCTFail("Expected stale post rejection")
        } catch { XCTAssertEqual(error as? JesterError, .postChanged) }
        let methods = await script.requests.compactMap(\.httpMethod)
        XCTAssertEqual(methods, ["GET"])
    }

    func testPublishNowIsNotOfferedForReelsFinishedInInstagram() async throws {
        let manual = try await load(Fixture.post(Fixture.slideshowID, extra: manualExtra))
        XCTAssertTrue(manual.finishesInInstagram)
        XCTAssertFalse(manual.canPublishNow)
        XCTAssertTrue(manual.canCancel)
        let script = ScriptTransport([])
        do {
            _ = try await JesterAPI.scripted(script).publishNow(manual)
            XCTFail("Expected rejection")
        } catch { XCTAssertEqual(error as? JesterError, .postChanged) }
        let count = await script.requests.count
        XCTAssertEqual(count, 0)

        let reel = try await load(Fixture.post(Fixture.slideshowID, extra: slideshowExtra))
        XCTAssertTrue(reel.canPublishNow)
        XCTAssertEqual(reel.kindLabel, "Slideshow Reel")
        XCTAssertEqual(reel.slideshow?.secondsPerPanel, 4)
    }

    func testPublishNowConflictIsSurfacedAndNotRetried() async throws {
        let queued = try await load(Fixture.post(Fixture.queuedID, status: .queued))
        let script = ScriptTransport([
            { Fixture.reply($0, Fixture.post(Fixture.queuedID, status: .queued)) },
            { Fixture.reply($0, #"{"error":"conflict","message":"Post is already being published"}"#, status: 409) }
        ])
        do {
            _ = try await JesterAPI.scripted(script).publishNow(queued)
            XCTFail("Expected conflict")
        } catch {
            XCTAssertEqual(error as? JesterError,
                           .rejected(status: 409, code: "conflict", message: "Post is already being published"))
            XCTAssertTrue((error as? JesterError)?.requiresRefresh == true)
        }
        let methods = await script.requests.compactMap(\.httpMethod)
        XCTAssertEqual(methods, ["GET", "POST"])
    }

    // MARK: Failed posts and cancel

    func testReturnToQueueSendsQueuedStatusOnly() async throws {
        let failed = try await load(Fixture.post(Fixture.failedID, status: .failed, extra: failedExtra))
        XCTAssertEqual(failed.error, "Instagram rejected the image")
        XCTAssertEqual(failed.attempts, 3)
        XCTAssertFalse(failed.canEdit)
        XCTAssertFalse(failed.canPublishNow)
        let script = ScriptTransport([
            { Fixture.reply($0, Fixture.post(Fixture.failedID, status: .failed, extra: failedExtra)) },
            { request in
                XCTAssertEqual(request.httpMethod, "PATCH")
                XCTAssertEqual(request.url?.path, "/api/posts/\(Fixture.failedID)")
                XCTAssertEqual(request.jsonBody as NSDictionary, ["status": "queued"] as NSDictionary)
                return Fixture.reply(request, Fixture.post(Fixture.failedID, status: .queued, extra: #","attempts":0"#))
            }
        ])
        let queued = try await JesterAPI.scripted(script).returnToQueue(failed)
        XCTAssertEqual(queued.status, .queued)
        XCTAssertEqual(queued.attempts, 0)
        XCTAssertTrue(queued.isUnscheduled)
    }

    func testReturnToQueueRequiresTheFailedVersion() async throws {
        let failed = try await load(Fixture.post(Fixture.failedID, status: .failed, extra: failedExtra))
        let script = ScriptTransport([{ Fixture.reply($0, Fixture.post(Fixture.failedID, status: .queued)) }])
        do {
            _ = try await JesterAPI.scripted(script).returnToQueue(failed)
            XCTFail("Expected stale post rejection")
        } catch { XCTAssertEqual(error as? JesterError, .postChanged) }
        let draft = try await load(Fixture.post())
        do {
            _ = try await JesterAPI.scripted(ScriptTransport([])).returnToQueue(draft)
            XCTFail("Only failed posts return to the queue")
        } catch { XCTAssertEqual(error as? JesterError, .postChanged) }
    }

    func testCancelAcceptsFailedPostsAndRejectsPublished() async throws {
        let failed = try await load(Fixture.post(Fixture.failedID, status: .failed, extra: failedExtra))
        let script = ScriptTransport([
            { Fixture.reply($0, Fixture.post(Fixture.failedID, status: .failed, extra: failedExtra)) },
            { request in
                XCTAssertEqual(request.jsonBody as NSDictionary, ["status": "cancelled"] as NSDictionary)
                return Fixture.reply(request, Fixture.post(Fixture.failedID, status: .cancelled))
            }
        ])
        let cancelled = try await JesterAPI.scripted(script).cancel(failed)
        XCTAssertEqual(cancelled.status, .cancelled)

        let published = try await load(Fixture.post(Fixture.publishedID, status: .published, extra: """
        ,"publishedAt":"2030-03-08T07:00:04Z","permalink":"https://www.instagram.com/p/abc/"
        """))
        XCTAssertFalse(published.canCancel)
        XCTAssertEqual(published.instagramURL?.absoluteString, "https://www.instagram.com/p/abc/")
        XCTAssertNotNil(published.publishedAt)
        do {
            _ = try await JesterAPI.scripted(ScriptTransport([])).cancel(published)
            XCTFail("Published posts cannot be cancelled")
        } catch { XCTAssertEqual(error as? JesterError, .postChanged) }
    }

    func testPermalinkOnlyOpensInstagram() async throws {
        for (link, allowed) in [("https://instagram.com/p/a", true), ("http://www.instagram.com/p/a", false),
                                ("https://instagram.com.attacker.invalid/p", false), ("javascript:alert(1)", false)] {
            let post = try await load(Fixture.post(Fixture.publishedID, status: .published, extra: #","permalink":"\#(link)""#))
            XCTAssertEqual(post.instagramURL != nil, allowed, link)
        }
    }

    // MARK: Create

    func testCreateDraftSendsSlideshowAndAccount() async throws {
        let script = ScriptTransport([
            { request in
                XCTAssertEqual(request.url?.path, "/api/posts")
                let body = request.jsonBody
                XCTAssertEqual(body["status"] as? String, "draft")
                XCTAssertEqual(body["memeIds"] as? [String], [Fixture.thirdMemeID])
                XCTAssertEqual(body["accountId"] as? String, Fixture.secondAccountID)
                let slideshow = body["slideshow"] as? [String: Any]
                XCTAssertEqual(slideshow?["secondsPerPanel"] as? Int, 6)
                XCTAssertEqual(slideshow?["finishInInstagram"] as? Bool, true)
                XCTAssertNil(body["caption"])
                return Fixture.reply(request, Fixture.post(Fixture.slideshowID, extra: manualExtra), status: 201)
            },
            { request in
                let body = request.jsonBody
                XCTAssertNil(body["accountId"])
                XCTAssertNil(body["slideshow"])
                return Fixture.reply(request, Fixture.post(), status: 201)
            }
        ])
        let api = JesterAPI.scripted(script)
        let reel = try await api.createDraft(memeIDs: [Fixture.thirdMemeID], accountID: Fixture.secondAccountID,
                                             slideshow: DraftFormat.finishInInstagram.slideshow(secondsPerPanel: 6))
        XCTAssertTrue(reel.finishesInInstagram)
        _ = try await api.createDraft(memeIDs: [Fixture.memeID], accountID: nil, slideshow: nil)
        do {
            _ = try await api.createDraft(memeIDs: [Fixture.memeID], accountID: "../limit", slideshow: nil)
            XCTFail("Expected invalid account rejection")
        } catch { XCTAssertEqual(error as? JesterError, .invalidResponse) }
    }

    func testDraftFormatsFollowHardSetLimits() {
        func meme(set count: Int?) -> Meme {
            Meme(hardSet: count.map { .init(count: $0) }, id: UUID().uuidString, status: "approved", description: nil,
                 template: nil, postId: nil, postStatus: nil, renditionsReady: true, thumbUrl: "")
        }
        XCTAssertEqual(DraftFormat.available(for: [meme(set: nil), meme(set: nil)]), [.carousel])
        XCTAssertEqual(DraftFormat.available(for: [meme(set: 4)]), [.carousel, .reel, .finishInInstagram])
        XCTAssertEqual(DraftFormat.available(for: [meme(set: 14)]), [.reel, .finishInInstagram])
        XCTAssertEqual(DraftFormat.available(for: [meme(set: 21)]), [])
        XCTAssertEqual(DraftOptions(memes: [meme(set: 14)]).format, .reel)
        XCTAssertNil(DraftOptions(memes: [meme(set: 4)]).slideshow)
        XCTAssertTrue(DraftOptions.needed(for: [meme(set: 4)], accounts: []))
        XCTAssertFalse(DraftOptions.needed(for: [meme(set: nil)], accounts: [Fixture.accounts[0]]))
        XCTAssertTrue(DraftOptions.needed(for: [meme(set: nil)], accounts: Fixture.accounts))
        XCTAssertEqual(SlideshowOptions(secondsPerPanel: 30).secondsPerPanel, 10)
        XCTAssertEqual(SlideshowOptions(secondsPerPanel: 0).secondsPerPanel, 2)
    }

    // MARK: Caption

    func testLiveCaptionKeepsServerTemplateAndCounts() {
        let rendered = "Weekend plans\n\n📸 Ada\n\n#cats #weekend"
        let unchanged = CaptionPreview(saved: "Weekend plans", rendered: rendered, edited: "Weekend plans")
        XCTAssertEqual(unchanged.text, rendered)
        XCTAssertEqual(unchanged.hashtagCount, 2)
        // "📸" is two UTF-16 units, as Instagram and the server count it.
        XCTAssertEqual(unchanged.characterCount, rendered.utf16.count)
        XCTAssertEqual(unchanged.characterCount, 37)

        let edited = CaptionPreview(saved: "Weekend plans", rendered: rendered, edited: "New plans #Cats #fun")
        XCTAssertEqual(edited.text, "New plans #Cats #fun\n\n📸 Ada\n\n#cats #weekend")
        XCTAssertEqual(edited.hashtagCount, 3)

        let cleared = CaptionPreview(saved: "Weekend plans", rendered: rendered, edited: "")
        XCTAssertEqual(cleared.text, "📸 Ada\n\n#cats #weekend")

        let fromEmpty = CaptionPreview(saved: "", rendered: "📸 Ada\n\n#cats", edited: "Hello")
        XCTAssertEqual(fromEmpty.text, "Hello\n\n📸 Ada\n\n#cats")
        XCTAssertTrue(fromEmpty.warnings.isEmpty)
    }

    func testCaptionLimitsWarn() {
        let tags = (1...31).map { "#tag\($0)" }.joined(separator: " ")
        let long = String(repeating: "a", count: 2201)
        let preview = CaptionPreview(saved: "x", rendered: "x", edited: "\(long) \(tags)")
        XCTAssertTrue(preview.exceedsCharacters)
        XCTAssertTrue(preview.exceedsHashtags)
        XCTAssertEqual(preview.hashtagCount, 31)
        XCTAssertEqual(preview.warnings.count, 2)
        let atLimit = CaptionPreview(saved: "x", rendered: "x", edited: String(repeating: "b", count: 2200))
        XCTAssertFalse(atLimit.exceedsCharacters)
        XCTAssertEqual(CaptionPreview.hashtags(in: "#a #A #b\n#c_1 # #"), ["#a", "#b", "#c_1"])
    }

    // MARK: Slideshow

    func testRenderPollsStatusUntilReady() async throws {
        let path = "/api/posts/\(Fixture.slideshowID)/slideshow"
        let status: (Bool) -> ScriptTransport.Step = { ready in
            { request in
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(request.url?.path, path)
                XCTAssertEqual(request.queryItems, [URLQueryItem(name: "status", value: "1")])
                return Fixture.reply(request, #"{"ready":\#(ready)}"#)
            }
        }
        let script = ScriptTransport([
            status(false),
            { request in
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.url?.path, path)
                return Fixture.reply(request, #"{"accepted":true}"#, status: 202)
            },
            status(false),
            status(false),
            status(true)
        ])
        let sleeps = Counter()
        let renderer = SlideshowRenderer(api: .scripted(script), postID: Fixture.slideshowID,
                                         sleep: { _ in await sleeps.increment() })
        await renderer.check()
        XCTAssertEqual(renderer.phase, .notRendered)
        await renderer.render()
        XCTAssertEqual(renderer.phase, .ready)
        XCTAssertNil(renderer.message)
        let count = await sleeps.value
        XCTAssertEqual(count, 2)
        let remaining = await script.remaining
        XCTAssertEqual(remaining, 0)
    }

    func testRenderStopsAfterTimeoutAndFailedRequestIsNotRetried() async throws {
        let script = ScriptTransport([
            { Fixture.reply($0, #"{"accepted":true}"#, status: 202) },
            { Fixture.reply($0, #"{"ready":false}"#) },
            { Fixture.reply($0, #"{"ready":false}"#) },
            { Fixture.reply($0, #"{"error":"budget_exceeded","message":"Rendering is paused"}"#, status: 429) }
        ])
        let renderer = SlideshowRenderer(api: .scripted(script), postID: Fixture.slideshowID,
                                         interval: .seconds(3), timeout: .seconds(6), sleep: { _ in })
        await renderer.render()
        XCTAssertEqual(renderer.phase, .notRendered)
        XCTAssertEqual(renderer.message, "The video is taking longer than expected. Check again or render it again.")
        await renderer.render()
        XCTAssertEqual(renderer.phase, .notRendered)
        XCTAssertEqual(renderer.message, "Rendering is paused")
        let methods = await script.requests.compactMap(\.httpMethod)
        XCTAssertEqual(methods, ["POST", "GET", "GET", "POST"])
    }

    func testDownloadFollowsOnlySignedMediaURLWithoutCredentials() async throws {
        let video = Data("mp4".utf8)
        let script = ScriptTransport([
            { request in
                XCTAssertEqual(request.url?.host, "jester.example.invalid")
                XCTAssertEqual(request.queryItems, [URLQueryItem(name: "download", value: "1")])
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
                return Fixture.reply(request, status: 302, headers: [
                    "Location": "https://objects.example.invalid/ig/slideshow.mp4?X-Amz-Signature=old"])
            },
            { request in
                XCTAssertEqual(request.url?.host, "objects.example.invalid")
                XCTAssertTrue(request.allHTTPHeaderFields?.isEmpty ?? true)
                return Fixture.reply(request, status: 403)
            },
            { Fixture.reply($0, status: 302, headers: ["Location": "https://objects.example.invalid/ig/slideshow.mp4?X-Amz-Signature=new"]) },
            { request in
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                XCTAssertFalse(request.httpShouldHandleCookies)
                return (video, Fixture.reply(request, headers: ["Content-Type": "video/mp4"]).1)
            }
        ])
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let renderer = SlideshowRenderer(api: .scripted(script), postID: Fixture.slideshowID, directory: directory)
        // Download only once the video is known to exist.
        await renderer.download()
        XCTAssertNil(renderer.videoURL)
        let ready = ScriptTransport([{ Fixture.reply($0, #"{"ready":true}"#) }])
        let checker = SlideshowRenderer(api: .scripted(ready), postID: Fixture.slideshowID)
        await checker.check()
        XCTAssertTrue(checker.isReady)

        let data = try await JesterAPI.scripted(script).slideshowVideo(Fixture.slideshowID)
        XCTAssertEqual(data, video)
    }

    func testDownloadRejectsOtherHostsAndUnrenderedVideos() async throws {
        let script = ScriptTransport([
            { Fixture.reply($0, status: 302, headers: ["Location": "https://objects.example.invalid.attacker.invalid/a.mp4"]) },
            { Fixture.reply($0, status: 302, headers: ["Location": "http://objects.example.invalid/a.mp4"]) },
            { Fixture.reply($0, status: 302, headers: ["Location": "https://objects.example.invalid:8443/a.mp4"]) },
            { Fixture.reply($0, #"{"error":"not_ready","message":"Render the slideshow first"}"#, status: 409) },
            { Fixture.reply($0, status: 302, headers: ["Location": "https://objects.example.invalid/a.mp4"]) },
            { Fixture.reply($0, "<html>", headers: ["Content-Type": "text/html"]) }
        ])
        let api = JesterAPI.scripted(script)
        for _ in 0..<3 {
            do {
                _ = try await api.slideshowVideo(Fixture.slideshowID)
                XCTFail("Expected rejected location")
            } catch { XCTAssertEqual(error as? JesterError, .mediaUnavailable) }
        }
        do {
            _ = try await api.slideshowVideo(Fixture.slideshowID)
            XCTFail("Expected not ready")
        } catch {
            XCTAssertEqual(error as? JesterError, .rejected(status: 409, code: "not_ready", message: "Render the slideshow first"))
        }
        do {
            _ = try await api.slideshowVideo(Fixture.slideshowID)
            XCTFail("Expected rejected content type")
        } catch { XCTAssertEqual(error as? JesterError, .mediaUnavailable) }
        let hosts = await script.requests.compactMap(\.url?.host)
        XCTAssertEqual(hosts, Array(repeating: "jester.example.invalid", count: 5) + ["objects.example.invalid"])
        do {
            _ = try await api.slideshowReady("not-a-uuid")
            XCTFail("Expected invalid ID")
        } catch { XCTAssertEqual(error as? JesterError, .invalidResponse) }
    }

    func testRendererDownloadWritesTemporaryFile() async throws {
        let script = ScriptTransport([
            { Fixture.reply($0, #"{"ready":true}"#) },
            { Fixture.reply($0, status: 302, headers: ["Location": "https://objects.example.invalid/a.mp4"]) },
            { (Data("video".utf8), Fixture.reply($0, headers: ["Content-Type": "video/mp4"]).1) }
        ])
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let renderer = SlideshowRenderer(api: .scripted(script), postID: Fixture.slideshowID, directory: directory)
        await renderer.check()
        await renderer.download()
        let url = try XCTUnwrap(renderer.videoURL)
        XCTAssertEqual(url.lastPathComponent, "jester-slideshow-\(Fixture.slideshowID).mp4")
        XCTAssertEqual(try Data(contentsOf: url), Data("video".utf8))
        XCTAssertFalse(renderer.downloading)
    }

    // MARK: Instagram accounts

    func testAccountsDecodeAndLimitUsesValidatedID() async throws {
        let script = ScriptTransport([
            { request in
                XCTAssertEqual(request.url?.path, "/api/instagram/accounts")
                return Fixture.reply(request, """
                [{"id":"\(Fixture.accountID)","igUserId":"1784","username":"jester.memes","tokenExpiresAt":null,
                  "needsReconnect":false,"isDefault":true,"createdAt":"2030-01-01T00:00:00.000Z"},
                 {"id":"\(Fixture.secondAccountID)","igUserId":"1785","username":"backup",
                  "tokenExpiresAt":"2030-06-01T00:00:00Z","needsReconnect":true,"isDefault":false,"createdAt":"2030-02-01T00:00:00Z"}]
                """)
            },
            { request in
                XCTAssertEqual(request.url?.path, "/api/instagram/accounts/\(Fixture.accountID)/limit")
                return Fixture.reply(request, #"{"used":96,"total":100}"#)
            }
        ])
        let api = JesterAPI.scripted(script)
        let accounts = try await api.instagramAccounts()
        XCTAssertEqual(accounts.map(\.handle), ["@jester.memes", "@backup"])
        XCTAssertNil(accounts[0].tokenExpiresAt)
        XCTAssertNotNil(accounts[1].tokenExpiresAt)
        XCTAssertTrue(accounts[1].needsReconnect)
        let limit = try await api.publishingLimit(accountID: Fixture.accountID)
        XCTAssertEqual(limit.remaining, 4)
        XCTAssertTrue(limit.isNearlyExhausted)
        XCTAssertEqual(limit.label, "96 of 100 used in the last 24 hours")
        do {
            _ = try await api.publishingLimit(accountID: "../../me")
            XCTFail("Expected invalid ID")
        } catch { XCTAssertEqual(error as? JesterError, .invalidResponse) }
        let count = await script.requests.count
        XCTAssertEqual(count, 2)
    }

    func testWorkspaceResolvesAccountsAndHandlesDisabledInstagram() async throws {
        let script = ScriptTransport([
            { Fixture.reply($0, #"{"error":"feature_disabled","message":"Instagram is disabled"}"#, status: 503) },
            { Fixture.reply($0, """
              [{"id":"\(Fixture.accountID)","username":"main","needsReconnect":false,"isDefault":true},
               {"id":"\(Fixture.secondAccountID)","username":"other","needsReconnect":false,"isDefault":false}]
              """) },
            { Fixture.reply($0, #"{"error":"internal","message":"Try later"}"#, status: 500) }
        ])
        let workspace = Workspace(api: .scripted(script))
        await workspace.refreshAccounts()
        XCTAssertTrue(workspace.loadedAccounts)
        XCTAssertEqual(workspace.accountsError, "Instagram publishing is turned off.")
        XCTAssertTrue(workspace.accounts.isEmpty)

        await workspace.refreshAccounts()
        XCTAssertNil(workspace.accountsError)
        let draft = try await load(Fixture.post())
        XCTAssertEqual(workspace.account(for: draft)?.username, "main")
        let targeted = try await load(Fixture.post(extra: #","accountId":"\#(Fixture.secondAccountID)""#))
        XCTAssertEqual(workspace.account(for: targeted)?.username, "other")

        await workspace.refreshAccounts()
        XCTAssertEqual(workspace.accountsError, "Try later")
        XCTAssertEqual(workspace.accounts.count, 2, "A failed reload keeps the last accounts")
    }

    // MARK: Queue and history

    func testRecentPostsLoadsOnePage() async throws {
        let script = ScriptTransport([{ request in
            XCTAssertEqual(request.queryItems, [URLQueryItem(name: "status", value: "published"),
                                                URLQueryItem(name: "limit", value: "20")])
            let post = Fixture.post(Fixture.publishedID, status: .published, detail: false)
            return Fixture.reply(request, #"{"items":[\#(post)],"nextCursor":"\#(Fixture.queuedID)"}"#)
        }])
        let posts = try await JesterAPI.scripted(script).recentPosts(status: .published)
        XCTAssertEqual(posts.map(\.id), [Fixture.publishedID])
    }

    func testFixtureWorkspaceShowsFailedAndHistoryAndPublishesNow() async throws {
        let workspace = Fixture.workspace()
        await workspace.refreshQueue()
        XCTAssertEqual(workspace.failed.map(\.id), [Fixture.failedID])
        XCTAssertTrue(workspace.publishing.isEmpty)
        XCTAssertEqual(workspace.drafts.map(\.id), [Fixture.draftID])
        await workspace.refreshHistory()
        XCTAssertEqual(workspace.published.map(\.id), [Fixture.publishedID])
        XCTAssertEqual(workspace.cancelled.map(\.id), [Fixture.cancelledID])
        await workspace.refreshAccounts()
        XCTAssertEqual(workspace.defaultAccount?.id, Fixture.accountID)

        let failed = try await workspace.api.post(Fixture.failedID)
        let requeued = try await workspace.api.returnToQueue(failed)
        XCTAssertNil(requeued.error)
        await workspace.refreshAfterPostChange()
        XCTAssertTrue(workspace.failed.isEmpty)
        XCTAssertEqual(workspace.unscheduled.map(\.id), [Fixture.queuedID, Fixture.failedID])

        let draft = try await workspace.api.post(Fixture.draftID)
        let publishing = try await workspace.api.publishNow(draft)
        XCTAssertEqual(publishing.status, .queued)
        let published = try await workspace.api.post(Fixture.draftID)
        XCTAssertEqual(published.status, .published)
        XCTAssertNotNil(published.instagramURL)
    }

    func testFixtureSlideshowRendersAndDownloads() async throws {
        let workspace = Fixture.workspace(showcase: true)
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let renderer = SlideshowRenderer(api: workspace.api, postID: Fixture.slideshowID, storage: workspace.videoTransport,
                                         directory: directory, sleep: { _ in })
        await renderer.check()
        XCTAssertEqual(renderer.phase, .notRendered)
        await renderer.render()
        XCTAssertEqual(renderer.phase, .ready)
        await renderer.download()
        XCTAssertNotNil(renderer.videoURL)
        let post = try await workspace.api.post(Fixture.slideshowID)
        XCTAssertTrue(post.finishesInInstagram)
        XCTAssertFalse(post.canPublishNow)
    }
}

private actor Counter {
    private(set) var value = 0
    func increment() { value += 1 }
}
