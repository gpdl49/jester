import CoreGraphics
import UniformTypeIdentifiers
import XCTest
@testable import Jester

/// Scripted server steps for the upload queue: create, PUT, complete, poll.
private enum Steps {
    static let host = "objects.example.invalid"

    static func uploadJSON(_ id: String, status: String, memeID: String? = nil, error: String? = nil) -> [String: Any] {
        ["id": id, "contentType": "image/png", "size": 1, "status": status, "memeId": memeID ?? NSNull(),
         "error": error ?? NSNull(), "createdAt": "2030-03-10T07:00:00.000Z"]
    }

    static func reply(_ request: URLRequest, _ object: Any, status: Int = 200) -> (Data, HTTPURLResponse) {
        Fixture.reply(request, String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self),
                      status: status)
    }

    /// `POST /api/uploads`, echoing any hard-set slot.
    static func create(_ id: String, check: @escaping @Sendable (URLRequest) -> Void = { _ in }) -> ScriptTransport.Step {
        { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/uploads")
            check(request)
            return reply(request, [
                "upload": uploadJSON(id, status: "pending"),
                "uploadUrl": "https://\(host)/uploads/\(id)?X-Amz-Signature=fixture",
                "uploadHeaders": ["Content-Type": request.jsonBody["contentType"] as? String ?? ""],
                "hardSet": request.jsonBody["hardSet"] ?? NSNull()
            ], status: 201)
        }
    }

    static func put(_ id: String) -> ScriptTransport.Step {
        { request in
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.url?.host, host)
            XCTAssertEqual(request.url?.path, "/uploads/\(id)")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            return Fixture.reply(request, status: 200, headers: [:])
        }
    }

    static func complete(_ id: String, status: String = "complete", memeID: String? = nil) -> ScriptTransport.Step {
        { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/uploads/\(id)/complete")
            return reply(request, uploadJSON(id, status: status, memeID: memeID))
        }
    }

    static func poll(_ id: String, status: String, memeID: String? = nil, error: String? = nil) -> ScriptTransport.Step {
        { request in
            XCTAssertEqual(request.httpMethod ?? "GET", "GET")
            XCTAssertEqual(request.url?.path, "/api/uploads/\(id)")
            return reply(request, uploadJSON(id, status: status, memeID: memeID, error: error))
        }
    }

    static func uploaded(_ id: String, status: String = "complete", memeID: String? = nil) -> [ScriptTransport.Step] {
        [create(id), put(id), complete(id, status: status, memeID: memeID)]
    }

    static func rejected(_ status: Int, _ code: String, _ message: String) -> ScriptTransport.Step {
        { reply($0, ["error": code, "message": message], status: status) }
    }

    static func id(_ n: Int) -> String { String(format: "00000000-0000-4000-8000-0000000001%02d", n) }
}

/// Holds every PUT until the task is cancelled.
private actor StallingTransport: HTTPTransport {
    let script: ScriptTransport
    init(_ script: ScriptTransport) { self.script = script }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if request.httpMethod == "PUT" { try await Task.sleep(for: .seconds(60)) }
        return try await script.send(request)
    }
}

@MainActor
final class UploadQueueTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func queue(_ transport: some HTTPTransport, maxItems: Int = 20, polls: Bool = false,
                       pollAttempts: Int = 5) -> UploadQueue {
        let api = JesterAPI.scripted(transport)
        let poller: UploadQueue.ImportPoller = { try await api.uploadStatus($0) }
        let analyze: UploadQueue.Analyzer = { try SharedImageAnalysis.analyze($0, detectText: nil) }
        return UploadQueue(maxItems: maxItems, directory: directory.appendingPathComponent("queue"), api: api,
                           analyze: analyze, pollImport: polls ? poller : nil,
                           pollInterval: .zero, pollAttempts: pollAttempts)
    }

    /// A plain PNG file (no crop proposal) with distinct bytes per index.
    private func imageFile(_ index: Int) throws -> URL {
        let shade = CGFloat(index % 10) / 10
        let data = Canvas.encoded(Canvas.image(width: 40 + index, height: 60, background: Canvas.gray(shade)), as: .png)
        let file = directory.appendingPathComponent("source-\(index).png")
        try data.write(to: file)
        return file
    }

    private func sources(_ count: Int) throws -> [(name: String?, load: UploadQueue.Loader)] {
        try (0..<count).map { index in
            let file = try imageFile(index)
            return (name: "image-\(index).png", load: { directory in try SharedImageLoader.copy(file, into: directory) })
        }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out")
    }

    // MARK: Loading

    func testAddingCopiesOriginalsBuildsPreviewsAndRespectsCapacity() async throws {
        let queue = queue(ScriptTransport([]), maxItems: 2)
        var loaders = try sources(3)
        loaders.insert((name: "notes.txt", load: { directory in
            let file = directory.appendingPathComponent("notes.txt")
            try Data("not an image".utf8).write(to: file)
            return try SharedImageLoader.copy(file, into: directory)
        }), at: 1)
        let skipped = await queue.add(loaders)
        XCTAssertEqual(skipped, 2)
        XCTAssertEqual(queue.items.map(\.name), ["image-0.png", "notes.txt"])
        XCTAssertEqual(queue.items[0].status, .pending)
        XCTAssertNotNil(queue.items[0].preview)
        XCTAssertNil(queue.items[0].crop)
        let copy = try XCTUnwrap(queue.items[0].file)
        XCTAssertTrue(copy.path.hasPrefix(queue.directory.path))
        XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: imageFile(0)))
        XCTAssertEqual(queue.items[1].status, .unsupported(ImageUploadError.unreadable.localizedDescription))
        XCTAssertFalse(queue.canAdd)
        // An unreadable item prevents a hard set until it is removed.
        XCTAssertFalse(queue.canGroup)
        queue.remove(queue.items[1].id)
        XCTAssertEqual(queue.items.count, 1)
        XCTAssertFalse(queue.canGroup, "A hard set needs at least two panels")
    }

    // MARK: Uploading

    func testUploadsOneAtATimeInOrderAndWaitsForImports() async throws {
        let script = ScriptTransport(Steps.uploaded(Steps.id(1)) + Steps.uploaded(Steps.id(2), status: "imported",
                                                                                memeID: Fixture.secondMemeID) + [
            Steps.poll(Steps.id(1), status: "complete"),
            Steps.poll(Steps.id(1), status: "imported", memeID: Fixture.memeID)
        ])
        let queue = queue(script, polls: true)
        await queue.add(try sources(2))
        let sent = try queue.items.map { try Data(contentsOf: XCTUnwrap($0.file)) }
        queue.upload()
        await queue.waitForUpload()

        XCTAssertEqual(queue.items.map(\.status), [.imported(memeID: Fixture.memeID), .imported(memeID: Fixture.secondMemeID)])
        XCTAssertEqual(queue.importedMemeIDs, [Fixture.memeID, Fixture.secondMemeID])
        XCTAssertTrue(queue.isFinished)
        XCTAssertFalse(queue.isUploading)
        let requests = await script.requests
        XCTAssertEqual(requests.map { "\($0.httpMethod ?? "GET") \($0.url?.path ?? "")" }, [
            "POST /api/uploads", "PUT /uploads/\(Steps.id(1))", "POST /api/uploads/\(Steps.id(1))/complete",
            "POST /api/uploads", "PUT /uploads/\(Steps.id(2))", "POST /api/uploads/\(Steps.id(2))/complete",
            "GET /api/uploads/\(Steps.id(1))", "GET /api/uploads/\(Steps.id(1))"
        ])
        // Uncropped PNGs upload their original bytes, without a hard set.
        XCTAssertEqual([requests[1].httpBody, requests[4].httpBody], sent)
        XCTAssertNil(requests[0].jsonBody["hardSet"])
        XCTAssertEqual(requests[0].jsonBody["contentType"] as? String, "image/png")
        XCTAssertEqual(requests[0].jsonBody["size"] as? Int, sent[0].count)
    }

    func testImportsStillRunningAfterPollingStayImporting() async throws {
        let script = ScriptTransport(Steps.uploaded(Steps.id(1)) + [
            Steps.poll(Steps.id(1), status: "complete"),
            { _ in throw URLError(.timedOut) }
        ])
        let queue = queue(script, polls: true, pollAttempts: 2)
        await queue.add(try sources(1))
        queue.upload()
        await queue.waitForUpload()
        XCTAssertEqual(queue.items[0].status, .importing)
        XCTAssertTrue(queue.isFinished)
        XCTAssertFalse(queue.canUpload, "An upload that reached Jester is never sent again")
    }

    func testFailedImportIsReported() async throws {
        let script = ScriptTransport(Steps.uploaded(Steps.id(1)) + [
            Steps.poll(Steps.id(1), status: "failed", error: "Duplicate of an existing meme")
        ])
        let queue = queue(script, polls: true)
        await queue.add(try sources(1))
        queue.upload()
        await queue.waitForUpload()
        XCTAssertEqual(queue.items[0].status, .failed("Duplicate of an existing meme"))
    }

    func testRejectionsAreShownAndOnlyRetriedOnRequest() async throws {
        let script = ScriptTransport(Steps.uploaded(Steps.id(1)) + [
            Steps.rejected(422, "unsupported_format", "Unsupported image format"),
        ] + Steps.uploaded(Steps.id(3)) + [
            // The first retry: a conflict on completion.
            Steps.create(Steps.id(2)), Steps.put(Steps.id(2)),
            Steps.rejected(409, "conflict", "Uploaded file does not match declared size or was not uploaded")
        ] + Steps.uploaded(Steps.id(2)))
        let queue = queue(script)
        await queue.add(try sources(3))
        queue.upload()
        await queue.waitForUpload()

        XCTAssertEqual(queue.items.map(\.status), [.importing, .failed("Unsupported image format"), .importing])
        XCTAssertEqual(queue.failedCount, 1)
        XCTAssertTrue(queue.canUpload)
        XCTAssertFalse(queue.isFinished)
        var remaining = await script.remaining
        XCTAssertEqual(remaining, 6, "Nothing is retried automatically")

        // A conflict on completion is surfaced with the server's message.
        queue.retry(queue.items[1].id)
        await queue.waitForUpload()
        XCTAssertEqual(queue.items[1].status, .failed("Uploaded file does not match declared size or was not uploaded"))

        queue.retry(queue.items[1].id)
        await queue.waitForUpload()
        XCTAssertEqual(queue.items.map(\.status), [.importing, .importing, .importing])
        remaining = await script.remaining
        XCTAssertEqual(remaining, 0)
        let count = await script.requests.count
        XCTAssertEqual(count, 13, "Only the failed item was uploaded again")
    }

    func testSessionEndStopsTheRun() async throws {
        let unauthorized: ScriptTransport.Step = { Fixture.reply($0, #"{"error":"unauthorized","message":"No"}"#, status: 401) }
        let script = ScriptTransport([unauthorized, unauthorized])
        let queue = queue(script)
        await queue.add(try sources(2))
        queue.upload()
        await queue.waitForUpload()
        XCTAssertTrue(queue.sessionEnded)
        XCTAssertEqual(queue.items.map(\.status), [.failed(JesterError.signedOut.localizedDescription), .pending])
        let count = await script.requests.count
        XCTAssertEqual(count, 2, "One replay after refreshing the token, then stop")
    }

    func testCancelReturnsTheCurrentItemToPendingAndStops() async throws {
        let script = ScriptTransport([Steps.create(Steps.id(1))])
        let queue = queue(StallingTransport(script))
        await queue.add(try sources(2))
        queue.upload()
        try await waitUntil { queue.items[0].status == .uploading }
        XCTAssertTrue(queue.isLocked)
        queue.cancel()
        await queue.waitForUpload()
        XCTAssertFalse(queue.isUploading)
        XCTAssertEqual(queue.items.map(\.status), [.pending, .pending])
        let count = await script.requests.count
        XCTAssertEqual(count, 1, "Nothing is sent after cancelling")
    }

    // MARK: Hard sets

    func testHardSetUsesTheShownOrderAndKeepsItsSlotsForRetry() async throws {
        let slots = SlotLog()
        let record: @Sendable (URLRequest) -> Void = { request in
            slots.append(request.jsonBody["hardSet"] as? [String: Any])
        }
        let script = ScriptTransport([
            Steps.create(Steps.id(1), check: record), Steps.put(Steps.id(1)),
            Steps.complete(Steps.id(1), status: "imported", memeID: Fixture.memeID),
            { request in record(request); return Steps.reply(request, ["error": "too_large", "message": "File exceeds 25 MiB limit"], status: 422) },
            Steps.create(Steps.id(3), check: record), Steps.put(Steps.id(3)),
            Steps.complete(Steps.id(3), status: "imported", memeID: Fixture.thirdMemeID),
            // The retry of panel 2.
            Steps.create(Steps.id(2), check: record), Steps.put(Steps.id(2)),
            Steps.complete(Steps.id(2), status: "imported", memeID: Fixture.secondMemeID)
        ])
        let queue = queue(script)
        await queue.add(try sources(3))
        let names = queue.items.map(\.name)
        XCTAssertTrue(queue.canGroup)
        queue.keepTogether = true
        XCTAssertTrue(queue.canReorder)
        queue.move(fromOffsets: [2], toOffset: 0)
        queue.move(queue.items[2].id, by: -1)
        let order = [names[2], names[1], names[0]]
        XCTAssertEqual(queue.items.map(\.name), order)

        queue.upload()
        await queue.waitForUpload()
        let setID = try XCTUnwrap(queue.hardSetID)
        XCTAssertEqual(queue.items.map(\.status), [.imported(memeID: Fixture.memeID), .failed("File exceeds 25 MiB limit"),
                                                  .imported(memeID: Fixture.thirdMemeID)])
        // Locked: no reordering, removal or regrouping once the set started.
        XCTAssertTrue(queue.isLocked)
        XCTAssertFalse(queue.canReorder)
        queue.keepTogether = false
        XCTAssertTrue(queue.isGrouped)
        queue.remove(queue.items[1].id)
        XCTAssertEqual(queue.items.count, 3)
        XCTAssertFalse(queue.canAdd)

        queue.retry(queue.items[1].id)
        await queue.waitForUpload()
        XCTAssertTrue(queue.isFinished)
        XCTAssertEqual(queue.hardSetCoverID, Fixture.memeID)

        let sent = slots.values.map { slot in
            [slot?["id"] as? String ?? "", "\(slot?["count"] as? Int ?? -1)", "\(slot?["position"] as? Int ?? -1)"]
        }
        XCTAssertEqual(sent, [
            [setID.uuidString, "3", "0"], [setID.uuidString, "3", "1"], [setID.uuidString, "3", "2"],
            [setID.uuidString, "3", "1"]
        ])

        queue.clearUploaded()
        XCTAssertTrue(queue.items.isEmpty)
        XCTAssertNil(queue.hardSetID)
        XCTAssertFalse(queue.keepTogether)
    }

    func testGroupingIsUnavailableOutsideTwoToTwentyOrAfterUploading() async throws {
        let queue = queue(ScriptTransport(Steps.uploaded(Steps.id(1))), maxItems: 30)
        await queue.add(try sources(21))
        XCTAssertFalse(queue.canGroup)
        queue.keepTogether = true
        XCTAssertFalse(queue.isGrouped)
        for item in queue.items.dropFirst(2) { queue.remove(item.id) }
        XCTAssertTrue(queue.canGroup)
        XCTAssertTrue(queue.isGrouped)

        queue.keepTogether = false
        queue.upload(only: [queue.items[0].id])
        await queue.waitForUpload()
        XCTAssertEqual(queue.items[0].status, .importing)
        queue.keepTogether = true
        XCTAssertFalse(queue.keepTogether, "An image already uploaded on its own cannot join a set")
    }

    func testKeepOriginalChoosesTheUploadCrop() async throws {
        let crops = CropLog()
        let api = JesterAPI.scripted(ScriptTransport(Steps.uploaded(Steps.id(1)) + Steps.uploaded(Steps.id(2))))
        let queue = UploadQueue(maxItems: 5, directory: directory.appendingPathComponent("crop"), api: api,
                                analyze: { file in
                                    let analysis = try SharedImageAnalysis.analyze(file, detectText: nil)
                                    return SharedImageAnalysis(preview: analysis.preview,
                                                               crop: CGRect(x: 0, y: 0, width: 1, height: 0.5),
                                                               animated: false)
                                },
                                encode: { file, crop in
                                    crops.append(crop)
                                    return try UploadEncoder.prepare(contentsOf: file, crop: crop)
                                })
        await queue.add(try sources(2))
        XCTAssertNotNil(queue.items[0].cropped)
        queue.setKeepOriginal(queue.items[1].id, true)
        XCTAssertEqual(queue.items[1].preview, queue.items[1].original)
        queue.upload()
        await queue.waitForUpload()
        XCTAssertEqual(crops.values, [CGRect(x: 0, y: 0, width: 1, height: 0.5), nil])
        // Uploaded items can no longer change.
        queue.setKeepOriginal(queue.items[0].id, true)
        XCTAssertFalse(queue.items[0].keepOriginal)
    }

    func testResetForgetsItemsAndFiles() async throws {
        let queue = queue(ScriptTransport([]))
        await queue.add(try sources(2))
        XCTAssertTrue(FileManager.default.fileExists(atPath: queue.directory.path))
        queue.reset()
        XCTAssertTrue(queue.items.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: queue.directory.path))
    }

    // MARK: API and fixtures

    func testUploadStatusValidatesTheID() async throws {
        let script = ScriptTransport([Steps.poll(Steps.id(1), status: "imported", memeID: Fixture.memeID)])
        let api = JesterAPI.scripted(script)
        let upload = try await api.uploadStatus(Steps.id(1))
        XCTAssertEqual(upload.memeId, Fixture.memeID)
        do {
            _ = try await api.uploadStatus("../memes")
            XCTFail("Accepted a path")
        } catch { XCTAssertEqual(error as? JesterError, .invalidResponse) }
        let count = await script.requests.count
        XCTAssertEqual(count, 1)
    }

    func testFixtureWorkspaceUploadsEndToEnd() async throws {
        let api = Fixture.workspace().api
        let single = UploadQueue(maxItems: 5, directory: directory.appendingPathComponent("fixture"), api: api,
                                 analyze: { try SharedImageAnalysis.analyze($0, detectText: nil) },
                                 pollImport: { try await api.uploadStatus($0) }, pollInterval: .zero)
        await single.add(try sources(1))
        single.upload()
        await single.waitForUpload()
        XCTAssertEqual(single.items[0].status, .imported(memeID: Fixture.memeID))

        let set = UploadQueue(maxItems: 5, directory: directory.appendingPathComponent("fixture-set"), api: api,
                              analyze: { try SharedImageAnalysis.analyze($0, detectText: nil) },
                              pollImport: { try await api.uploadStatus($0) }, pollInterval: .zero)
        await set.add(try sources(2))
        set.keepTogether = true
        set.upload()
        await set.waitForUpload()
        XCTAssertTrue(set.isFinished)
        XCTAssertEqual(set.hardSetCoverID, Fixture.memeID)
    }
}

private final class SlotLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [[String: Any]?] = []
    func append(_ slot: [String: Any]?) { lock.withLock { storage.append(slot) } }
    var values: [[String: Any]?] { lock.withLock { storage } }
}

private final class CropLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [CGRect?] = []
    func append(_ crop: CGRect?) { lock.withLock { storage.append(crop) } }
    var values: [CGRect?] { lock.withLock { storage } }
}
