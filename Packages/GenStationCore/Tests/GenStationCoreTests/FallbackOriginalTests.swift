import XCTest
@testable import GenStationCore

final class FallbackOriginalTests: XCTestCase {
    private let roots = FallbackRoots(
        temporary: ["/Users/test/Library/Containers/art.genstation.app/Data/tmp"],
        downloads: ["/Users/test/Library/Containers/art.genstation.app/Data/Downloads", "/Users/test/Downloads/"])

    // MARK: Coding

    func testFlagEncodesOnlyWhenPresent() throws {
        let plain = HistoryItem(prompt: "p", date: Date(timeIntervalSinceReferenceDate: 0))
        let encoded = try XCTUnwrap(String(data: JSONEncoder().encode(plain), encoding: .utf8))
        XCTAssertFalse(encoded.contains("originalFallback"))

        var flagged = plain
        flagged.originalFallback = .temporary
        let data = try JSONEncoder().encode(flagged)
        XCTAssertTrue(try XCTUnwrap(String(data: data, encoding: .utf8)).contains("\"originalFallback\":\"temporary\""))
        XCTAssertEqual(try JSONDecoder().decode(HistoryItem.self, from: data).originalFallback, .temporary)
    }

    func testUnknownFlagValueDecodesAsNilWithoutDroppingTheRecord() throws {
        let json = #"{"id":"11111111-1111-1111-1111-111111111111","prompt":"p","responseText":"","date":0,"originalFallback":"icloud"}"#
        let item = try JSONDecoder().decode(HistoryItem.self, from: Data(json.utf8))
        XCTAssertNil(item.originalFallback)
        XCTAssertEqual(item.prompt, "p")
    }

    // MARK: Classification

    func testTemporaryIsAlwaysAFallback() {
        let path = "/Users/test/Library/Containers/art.genstation.app/Data/tmp/generated_media_1763400000.5.mp4"
        XCTAssertEqual(roots.location(ofSavedPath: path, outputFolderConfigured: false), .temporary)
        XCTAssertEqual(roots.location(ofSavedPath: path, outputFolderConfigured: true), .temporary)
    }

    func testDownloadsIsAFallbackOnlyWhenAnOutputFolderIsConfigured() {
        for path in ["/Users/test/Downloads/generated_media_3.mp4",
                     "/Users/test/Library/Containers/art.genstation.app/Data/Downloads/generated_media_3.mp4"] {
            XCTAssertEqual(roots.location(ofSavedPath: path, outputFolderConfigured: true), .downloads, path)
            XCTAssertNil(roots.location(ofSavedPath: path, outputFolderConfigured: false), path)
        }
    }

    func testPrefixMatchRespectsPathComponents() {
        XCTAssertNil(roots.location(ofSavedPath: "/Users/test/Downloads-old/a.png", outputFolderConfigured: true))
        XCTAssertNil(roots.location(ofSavedPath: "/Users/test/Library/Containers/art.genstation.app/Data/tmpfile.png", outputFolderConfigured: true))
        XCTAssertNil(roots.location(ofSavedPath: "/Users/test/Documents/Output/a.png", outputFolderConfigured: true))
    }

    func testLegacyRecordsInferOnlyTheTemporaryDirectory() {
        var item = HistoryItem(prompt: "p", date: Date())
        item.imagePath = "/Users/test/Library/Containers/art.genstation.app/Data/tmp/generated_media_1.mp4"
        XCTAssertEqual(item.originalFallback(roots: roots), .temporary)
        // Downloads without a flag is ambiguous: it was the normal destination with no folder configured.
        item.imagePath = "/Users/test/Downloads/generated_media_1.mp4"
        XCTAssertNil(item.originalFallback(roots: roots))
        item.originalFallback = .downloads
        XCTAssertEqual(item.originalFallback(roots: roots), .downloads)
    }

    func testOriginalInsideTheOutputFolderIsNotAFallback() {
        var item = HistoryItem(prompt: "p", date: Date())
        item.imagePath = "/Users/test/Downloads/generated_media_1.mp4"
        item.originalFallback = .downloads
        // The user picked Downloads itself as the output folder (or the file was relinked there).
        XCTAssertNil(item.originalFallback(roots: roots, outputDirectory: "/Users/test/Downloads"))
        XCTAssertEqual(item.originalFallback(roots: roots, outputDirectory: "/Users/test/Documents/Output"), .downloads)
    }

    // MARK: Planning

    private func plan(original: Bool = true, ready: Bool = true, job: String? = "job-1",
                      endpoint: String? = "https://api.aimlapi.com/v2/video/generations?generation_id=",
                      asset: String? = nil, canPoll: Bool = true, busy: Bool = false,
                      location: OriginalFallbackLocation? = .temporary) -> FallbackOriginalRecovery.Plan {
        FallbackOriginalRecovery.plan(location: location, originalExists: original, outputFolderReady: ready,
                                      jobID: job, pollingEndpoint: endpoint, assetURL: asset, canPoll: canPoll, busy: busy)
    }

    func testPlanMovesAnExistingOriginal() {
        XCTAssertEqual(plan(), .move)
    }

    func testPlanNeverActsWithoutAnAccessibleOutputFolder() {
        XCTAssertEqual(plan(ready: false), .chooseOutputFolder)
        XCTAssertEqual(plan(original: false, ready: false), .chooseOutputFolder)
    }

    func testPlanRedownloadsByPollingTheRecordedJobBeforeAStoredURL() {
        XCTAssertEqual(plan(original: false, asset: "https://cdn.example/v.mp4"), .redownloadByPolling)
        XCTAssertEqual(plan(original: false, job: nil, asset: "https://cdn.example/v.mp4"), .redownloadFromURL)
        XCTAssertEqual(plan(original: false, asset: "https://cdn.example/v.mp4", canPoll: false), .redownloadFromURL)
    }

    func testPlanRejectsNonHTTPSPollingEndpoints() {
        XCTAssertEqual(plan(original: false, endpoint: "http://api.aimlapi.com/x?id="), .unavailable)
        XCTAssertEqual(plan(original: false, endpoint: ""), .unavailable)
    }

    func testPlanIsUnavailableWhenNothingCanBeFetchedAgain() {
        XCTAssertEqual(plan(original: false, job: nil), .unavailable)
    }

    func testPlanDoesNothingOutsideAFallbackOrWhileAJobIsActive() {
        XCTAssertEqual(plan(location: nil), .none)
        XCTAssertEqual(plan(busy: true), .none)
    }

    // MARK: Naming and moving

    func testDestinationNameContinuesTheOutputFolderNumbering() {
        let existing = ["generated_media_4.mp4", "generated_media_9.mov", "generated_image_12.png", "notes.txt"]
        XCTAssertEqual(FallbackOriginalRecovery.destinationName(forSource: "generated_media_1763400000.5.mp4", existing: existing),
                       "generated_media_5.mp4")
        // Images number across png and jpg, as the app's own saver does.
        XCTAssertEqual(FallbackOriginalRecovery.destinationName(forSource: "generated_image_3.jpg",
                                                               existing: existing + ["generated_image_2.jpg"]),
                       "generated_image_13.jpg")
        XCTAssertEqual(FallbackOriginalRecovery.destinationName(forSource: "clip.mp4", existing: []), "clip.mp4")
        XCTAssertEqual(FallbackOriginalRecovery.destinationName(forSource: "clip.mp4", existing: ["clip.mp4", "clip-2.mp4"]),
                       "clip-3.mp4")
    }

    func testMoveRelocatesWithoutOverwriting() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fallback = root.appendingPathComponent("tmp"), output = root.appendingPathComponent("Output")
        try FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let existing = output.appendingPathComponent("generated_media_1.mp4")
        try Data("keep".utf8).write(to: existing)
        let source = fallback.appendingPathComponent("generated_media_1.mp4")
        try Data("video".utf8).write(to: source)

        let moved = try FallbackOriginalRecovery.move(source, into: output)

        XCTAssertEqual(moved.lastPathComponent, "generated_media_2.mp4")
        XCTAssertEqual(try Data(contentsOf: moved), Data("video".utf8))
        XCTAssertEqual(try Data(contentsOf: existing), Data("keep".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
    }

    func testMoveRejectsSymlinksAndDirectories() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let output = root.appendingPathComponent("Output")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("secret.mp4")
        try Data("x".utf8).write(to: target)
        let link = root.appendingPathComponent("link.mp4")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        XCTAssertThrowsError(try FallbackOriginalRecovery.move(link, into: output))
        XCTAssertThrowsError(try FallbackOriginalRecovery.move(output, into: root))
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
    }
}
