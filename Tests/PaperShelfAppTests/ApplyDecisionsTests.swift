import XCTest
import PDFKit
@testable import PaperShelf
@testable import PaperShelfCore

@MainActor
final class ApplyDecisionsTests: XCTestCase {
    override class func setUp() {
        if getenv("PAPERSHELF_LIBRARY_PATH") == nil {
            let path = FileManager.default.temporaryDirectory.appendingPathComponent("apply-tests-\(UUID().uuidString).sqlite")
            setenv("PAPERSHELF_LIBRARY_PATH", path.path, 1)
        }
    }

    func testApplyLeavesUndecidedAndSkippedFilesAlone() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(scratchName("apply"))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let confirmed = root.appendingPathComponent("First Paper.pdf")
        let undecided = root.appendingPathComponent("Second Paper.pdf")
        let locked = root.appendingPathComponent("Third Paper.pdf")
        let skipped = root.appendingPathComponent("Fourth Paper.pdf")
        try makeTextPDF(at: confirmed, text: "Confirmed")
        try makeTextPDF(at: undecided, text: "Undecided")
        try makeTextPDF(at: locked, text: "Undecided and locked", password: "secret")
        try makeTextPDF(at: skipped, text: "Skipped")
        let untouched = [undecided, locked, skipped]
        let bytes = try untouched.map { try Data(contentsOf: $0) }

        let runner = Runner()
        for url in [confirmed, undecided, locked, skipped] { runner.includeReadingFile(url) }
        let shelf = runner.results.map(\.key)
        XCTAssertEqual(shelf.count, 4)
        runner.confirm(try XCTUnwrap(runner.item(Item.identity(of: confirmed))), as: "chosen.pdf")
        runner.skip(try XCTUnwrap(runner.item(Item.identity(of: skipped))))
        XCTAssertEqual(runner.actionable, 1)

        await runner.apply(options: Options(passwords: ["secret"], recursive: false, dryRun: false,
                                            backup: BackupSettings(enabled: false)))
        let deadline = Date().addingTimeInterval(10)
        while runner.busy, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }

        XCTAssertFalse(runner.busy)
        XCTAssertFalse(FileManager.default.fileExists(atPath: confirmed.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("chosen.pdf").path))
        for (url, before) in zip(untouched, bytes) {
            XCTAssertEqual(try? Data(contentsOf: url), before, url.lastPathComponent)
        }
        XCTAssertEqual(runner.results.map(\.key), shelf)
        XCTAssertEqual(runner.item(Item.identity(of: confirmed))?.currentFilename, "chosen.pdf")
        XCTAssertEqual(runner.lastApplyCount, 1)
    }
}
