import XCTest
@testable import GenStationCore

/// The launch check for the output folder and the history relink that follows a re-selection.
/// History stores absolute file paths, so a moved, deleted or re-created output folder must
/// never cost the user their history: entries are kept, and re-selecting the folder points them
/// at the files found there.
final class OutputFolderRelinkTests: XCTestCase {

    // MARK: - OutputFolderStatus.evaluate

    func testAFolderThatCannotBeResolvedIsUnavailableAtItsRecordedPath() {
        XCTAssertEqual(
            OutputFolderStatus.evaluate(recordedPath: "/Users/test/Documents/Output",
                                        resolvedPath: nil, isAccessible: false),
            .unavailable(expectedPath: "/Users/test/Documents/Output"))
    }

    func testAResolvedFolderThatCannotBeOpenedIsUnavailable() {
        // The copied-back case: a folder exists at the old path, but the old bookmark's access
        // does not extend to the re-created folder.
        XCTAssertEqual(
            OutputFolderStatus.evaluate(recordedPath: "/Users/test/Documents/Output",
                                        resolvedPath: "/Users/test/Documents/Output", isAccessible: false),
            .unavailable(expectedPath: "/Users/test/Documents/Output"))
    }

    func testWithoutARecordedPathTheResolvedPathIsReported() {
        XCTAssertEqual(
            OutputFolderStatus.evaluate(recordedPath: nil,
                                        resolvedPath: "/Volumes/X/Output", isAccessible: false),
            .unavailable(expectedPath: "/Volumes/X/Output"))
        XCTAssertEqual(
            OutputFolderStatus.evaluate(recordedPath: nil, resolvedPath: nil, isAccessible: false),
            .unavailable(expectedPath: nil))
    }

    func testAFolderThatMacOSFollowedToANewPathIsMoved() {
        XCTAssertEqual(
            OutputFolderStatus.evaluate(recordedPath: "/Users/test/Documents/Output",
                                        resolvedPath: "/Users/test/Archive/Output", isAccessible: true),
            .moved(from: "/Users/test/Documents/Output", to: "/Users/test/Archive/Output"))
    }

    func testTheSameFolderIsAvailableIgnoringCaseAndTrailingSlashes() {
        XCTAssertEqual(
            OutputFolderStatus.evaluate(recordedPath: "/Users/test/Documents/output/",
                                        resolvedPath: "/Users/test/Documents/Output", isAccessible: true),
            .available)
        XCTAssertEqual(
            OutputFolderStatus.evaluate(recordedPath: nil,
                                        resolvedPath: "/Users/test/Documents/Output", isAccessible: true),
            .available)
    }

    // MARK: - HistoryRelink

    private let old = "/Users/test/Documents/Output"
    private let new = "/Volumes/X/Output"

    private func item(_ path: String?) -> HistoryItem {
        HistoryItem(prompt: "p", imagePath: path, date: Date(timeIntervalSince1970: 0))
    }

    private func paths(_ entries: [HistoryEntry]) -> [String?] {
        entries.flatMap(\.allItems).map(\.imagePath)
    }

    func testMissingFilesFoundInTheNewFolderAreRelinkedInsideHistoryFolders() {
        let entries: [HistoryEntry] = [
            .item(item("\(old)/a.png")),
            .folder(Folder(name: "Cats", children: [.item(item("\(old)/videos/b.mp4"))])),
        ]
        let onDisk: Set<String> = ["\(new)/a.png", "\(new)/videos/b.mp4"]
        let result = HistoryRelink.relink(entries, from: old, to: new, fileExists: onDisk.contains)

        XCTAssertEqual(result.relinkedCount, 2)
        XCTAssertEqual(paths(result.entries), ["\(new)/a.png", "\(new)/videos/b.mp4"])
        // Structure, ids and every other field survive.
        XCTAssertEqual(result.entries.count, 2)
        XCTAssertEqual(result.entries.map(\.id), entries.map(\.id))
        guard case .folder(let folder) = result.entries[1] else { return XCTFail("folder lost") }
        XCTAssertEqual(folder.name, "Cats")
    }

    func testFilesThatStillExistAreNeverChanged() {
        let entries: [HistoryEntry] = [.item(item("\(old)/a.png"))]
        let onDisk: Set<String> = ["\(old)/a.png", "\(new)/a.png"]
        let result = HistoryRelink.relink(entries, from: old, to: new, fileExists: onDisk.contains)
        XCTAssertEqual(result.relinkedCount, 0)
        XCTAssertEqual(result.entries, entries)
    }

    func testMissingFilesNotFoundInTheNewFolderAreKeptAsTheyAre() {
        let entries: [HistoryEntry] = [.item(item("\(old)/gone.png")), .item(item(nil))]
        let result = HistoryRelink.relink(entries, from: old, to: new, fileExists: { _ in false })
        XCTAssertEqual(result.relinkedCount, 0)
        XCTAssertEqual(result.entries, entries)
    }

    func testOnlyItemsInsideTheOldFolderAreConsidered() {
        let entries: [HistoryEntry] = [
            .item(item("/Users/test/Elsewhere/a.png")),
            .item(item("\(old)2/a.png")),  // a sibling folder that merely shares the prefix
        ]
        let result = HistoryRelink.relink(entries, from: old, to: new, fileExists: { $0.hasPrefix(self.new) })
        XCTAssertEqual(result.relinkedCount, 0)
        XCTAssertEqual(result.entries, entries)
    }

    func testTheOldFolderMatchesIgnoringCaseAndTrailingSlash() {
        let entries: [HistoryEntry] = [.item(item("/Users/test/Documents/output/a.png"))]
        let result = HistoryRelink.relink(entries, from: old + "/", to: new + "/",
                                          fileExists: { $0 == "\(self.new)/a.png" })
        XCTAssertEqual(result.relinkedCount, 1)
        XCTAssertEqual(paths(result.entries), ["\(new)/a.png"])
    }

    func testRelinkingToTheSameFolderChangesNothing() {
        let entries: [HistoryEntry] = [.item(item("\(old)/a.png"))]
        let result = HistoryRelink.relink(entries, from: old, to: old.uppercased(), fileExists: { _ in true })
        XCTAssertEqual(result.relinkedCount, 0)
        XCTAssertEqual(result.entries, entries)
    }
}
