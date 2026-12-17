import XCTest
@testable import PaperShelfCore
@testable import PaperShelf

/// The runner walks only where the watcher saw a change. Getting that wrong does not show
/// as a slow rescan; it shows as papers silently leaving the shelf, taking the decisions
/// made about them with them. These drive a real runner over real files.
@MainActor
final class ScopedAbsorbTests: XCTestCase {

    private let fm = FileManager.default
    private var source: URL!
    private let options = Options(passwords: [], recursive: true, dryRun: true)

    override func setUpWithError() throws {
        source = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: source.appendingPathComponent("inbox"),
                               withIntermediateDirectories: true)
        try fm.createDirectory(at: source.appendingPathComponent("archive"),
                               withIntermediateDirectories: true)
        for name in ["archive/one.pdf", "archive/two.pdf", "inbox/three.pdf"] {
            try makePDF(at: source.appendingPathComponent(name), password: nil)
        }
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: source)
    }

    private func keys(_ runner: Runner) -> Set<String> { Set(runner.results.map(\.key)) }

    /// A shelf built the ordinary way, with its jobs in step with what is on it.
    private func scannedRunner() async throws -> Runner {
        let runner = Runner()
        runner.libraryPreview(roots: [source], options: options, fingerprint: "f")
        let deadline = Date().addingTimeInterval(20)
        while runner.results.count < 3, Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(runner.results.count, 3, "the shelf never finished its first scan")
        return runner
    }

    func testAPaperSavedIntoOneFolderArrivesAndTheRestStay() async throws {
        let runner = try await scannedRunner()
        let before = keys(runner)
        let arrived = source.appendingPathComponent("inbox/four.pdf")
        try makePDF(at: arrived, password: nil)
        // Written where nothing reported a change. Only a walk of the whole source would
        // find it, which is how this tells a scoped absorb from one that quietly walked
        // everything: both would pass every other assertion here.
        let unreported = source.appendingPathComponent("archive/unreported.pdf")
        try makePDF(at: unreported, password: nil)

        await runner.absorbChanges(roots: [source], options: options, fingerprint: "f",
                                   changed: [.file(arrived)])
        XCTAssertTrue(before.isSubset(of: keys(runner)), "papers outside the change left the shelf")
        XCTAssertTrue(keys(runner).contains(Item.identity(of: arrived)), "the new paper never arrived")
        XCTAssertFalse(keys(runner).contains(Item.identity(of: unreported)),
                       "the absorb walked the whole source instead of the place that changed")
        XCTAssertEqual(runner.results.count, 4)
    }

    /// A rewrite keeps the path, so it is neither a new file nor a missing one. Everything
    /// the shelf says about the paper came from the version it read first, and went on
    /// being said, across relaunches too, until the file moved.
    func testAPaperRewrittenWhereItStandsIsReadAgain() async throws {
        let runner = try await scannedRunner()
        let paper = source.appendingPathComponent("inbox/three.pdf")
        let key = Item.identity(of: paper)
        let untouched = runner.results.first { $0.key != key }
        let before = try XCTUnwrap(runner.results.first { $0.key == key })
        runner.loadExcerpt(for: before, passwords: [])
        for _ in 0..<300 where runner.excerpt(for: before) == nil {
            try await Task.sleep(for: .milliseconds(10))
        }

        try makeTextPDF(at: paper, pages: ["Rewritten", "Two", "Three", "Four"])
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(5)],
                             ofItemAtPath: paper.path)
        await runner.absorbChanges(roots: [source], options: options, fingerprint: "f",
                                   changed: [.file(paper)])

        let reread = try XCTUnwrap(runner.results.first { $0.key == key })
        XCTAssertEqual(reread.pageCount, 4, "the shelf still describes the first version")
        XCTAssertEqual(reread.modifiedDate, modificationDate(paper))
        // The walk is rooted at the file. The row belongs to the source, or it leaves the
        // folder it sits in.
        XCTAssertEqual(reread.relativePath, before.relativePath)
        for _ in 0..<300 where runner.excerpt(for: reread)?.contains("Rewritten") != true {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(runner.excerpt(for: reread)?.contains("Rewritten"), true,
                       "the panel still quotes the first version")
        XCTAssertEqual(runner.results.count, 3, "a rewrite is not a new paper")
        XCTAssertEqual(runner.results.first { $0.key == untouched?.key }?.modifiedDate,
                       untouched?.modifiedDate)
    }

    /// The walk at launch has no places to go on, and a paper rebuilt while the app was
    /// closed has to be caught by it or by nothing.
    func testARewriteIsCaughtByAWalkOfEverything() async throws {
        let runner = try await scannedRunner()
        let paper = source.appendingPathComponent("archive/one.pdf")
        try makeTextPDF(at: paper, pages: ["One", "Two", "Three", "Four"])
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(5)],
                             ofItemAtPath: paper.path)
        await runner.absorbChanges(roots: [source], options: options, fingerprint: "f",
                                   changed: nil)
        XCTAssertEqual(runner.results.first { $0.key == Item.identity(of: paper) }?.pageCount, 4)
    }

    func testAPaperDeletedIsTakenOff() async throws {
        let runner = try await scannedRunner()
        let gone = source.appendingPathComponent("archive/two.pdf")
        try fm.removeItem(at: gone)
        await runner.absorbChanges(roots: [source], options: options, fingerprint: "f",
                                   changed: [.file(gone)])
        XCTAssertEqual(runner.results.count, 2)
        XCTAssertFalse(keys(runner).contains(Item.identity(of: gone)))
    }

    /// Straight after launch a cached shelf is on screen while the walk behind it is still
    /// going, so the runner has items but no jobs. A scoped merge into no jobs would keep
    /// only what the changed place holds and drop every other paper; the runner has to see
    /// that and walk everything instead.
    func testACachedShelfIsNotEmptiedByAScopedChange() async throws {
        let scanned = try await scannedRunner()
        saveRunCache(RunCache(fingerprint: "cached", items: scanned.results))
        let runner = Runner()
        XCTAssertTrue(runner.showCached(fingerprint: "cached"))
        XCTAssertEqual(runner.results.count, 3)

        let arrived = source.appendingPathComponent("inbox/four.pdf")
        try makePDF(at: arrived, password: nil)
        await runner.absorbChanges(roots: [source], options: options, fingerprint: "cached",
                                   changed: [.file(arrived)])
        XCTAssertEqual(runner.results.count, 4,
                       "papers the scoped walk never looked at vanished from a cached shelf")
    }

    /// A link in the source to one of its papers, as a LaTeX project keeps beside its build
    /// output. A launch that put the cached shelf on screen and walked the disk behind it
    /// stopped the app, because the walk had listed the paper twice under one key.
    func testALinkToAPaperPutsItOnTheShelfOnce() async throws {
        try fm.createSymbolicLink(atPath: source.appendingPathComponent("READ-ME.pdf").path,
                                  withDestinationPath: "archive/one.pdf")
        let scanned = try await scannedRunner()
        saveRunCache(RunCache(fingerprint: "linked", items: scanned.results))
        let runner = Runner()
        XCTAssertTrue(runner.showCached(fingerprint: "linked"))
        try makePDF(at: source.appendingPathComponent("inbox/four.pdf"), password: nil)
        await runner.absorbChanges(roots: [source], options: options, fingerprint: "linked")
        XCTAssertEqual(runner.results.count, 4)

        saveRunCache(RunCache(fingerprint: "linked", items: scanned.results + [scanned.results[0]]))
        XCTAssertFalse(Runner().showCached(fingerprint: "linked"),
                       "a cache listing a paper twice reached the shelf")
    }

    /// A launch in the list puts last run's plan on screen and walks the sources behind it.
    /// When the walk finds the disk unchanged, the shelf is current: it stops saying it is
    /// cached, and the next change is walked where it happened rather than everywhere.
    func testALaunchThatFindsNothingNewSettlesTheCachedShelf() async throws {
        let scanned = try await scannedRunner()
        saveRunCache(RunCache(fingerprint: "settled", items: scanned.results))
        let runner = Runner()
        XCTAssertTrue(runner.showCached(fingerprint: "settled"))
        await runner.absorbChanges(roots: [source], options: options, fingerprint: "settled")
        XCTAssertFalse(runner.activity.showingCached, "an unchanged disk left the shelf marked as cached")

        let arrived = source.appendingPathComponent("inbox/four.pdf")
        try makePDF(at: arrived, password: nil)
        let unreported = source.appendingPathComponent("archive/unreported.pdf")
        try makePDF(at: unreported, password: nil)
        await runner.absorbChanges(roots: [source], options: options, fingerprint: "settled",
                                   changed: [.file(arrived)])
        XCTAssertTrue(keys(runner).contains(Item.identity(of: arrived)))
        XCTAssertFalse(keys(runner).contains(Item.identity(of: unreported)),
                       "the settled shelf still walked every source for one change")
    }
}
