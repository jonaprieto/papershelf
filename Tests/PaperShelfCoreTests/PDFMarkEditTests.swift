import XCTest
import AppKit
import PDFKit
@testable import PaperShelfCore

final class PDFMarkEditTests: XCTestCase {
    private var folder: URL!
    private var pdf: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("PDFMarkEditTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        pdf = folder.appendingPathComponent("paper.pdf")
        try makeTextPDF(at: pdf, text: "Linear types track resources. A value of linear "
            + "type is used exactly once, which rules out both duplication and discard. "
            + "Affine types relax this to at most once.")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// The whole life of a mark through the file: made, found again by the id it came
    /// back with, renoted, recoloured, and taken off, with every step read from disk.
    func testAMarkIsMadeChangedAndRemovedThroughTheFile() throws {
        let made = try addPDFMark(to: pdf, page: 1, text: "used   exactly\nonce",
                                  colour: .systemYellow, note: "the key rule", author: "Claude")
        var marks = pdfMarks(in: pdf)
        XCTAssertEqual(marks.count, 1)
        XCTAssertEqual(marks.first?.id, made.id)
        XCTAssertEqual(marks.first?.note, "the key rule")
        XCTAssertEqual(marks.first?.kind, "highlight")
        XCTAssertEqual(marks.first?.author, "Claude", "the author is stored in the file")
        let madeAt = try XCTUnwrap(marks.first?.modified, "a mark made here records when")
        XCTAssertLessThan(abs(madeAt.timeIntervalSinceNow), 60)
        XCTAssertTrue(marks.first?.quoted.contains("exactly once") == true, marks.first?.quoted ?? "")

        let edited = try editPDFMark(in: pdf, id: made.id, note: "exactly once, not at most",
                                     colour: NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        XCTAssertEqual(edited.id, made.id)
        marks = pdfMarks(in: pdf)
        XCTAssertEqual(marks.first?.note, "exactly once, not at most")
        XCTAssertEqual(marks.first?.colour, "#0000FF")

        try addPDFMark(to: pdf, page: 1, text: "Affine types", kind: .underline, colour: .systemRed)
        marks = pdfMarks(in: pdf)
        XCTAssertEqual(marks.count, 2)
        XCTAssertTrue(marks.contains { $0.id == made.id }, "another mark moved the first one's id")

        try removePDFMark(from: pdf, id: made.id)
        marks = pdfMarks(in: pdf)
        XCTAssertEqual(marks.map(\.kind), ["underline"])
        XCTAssertThrowsError(try removePDFMark(from: pdf, id: made.id))
    }

    func testAddingAMarkOverAnExistingMarkReturnsTheNewMark() throws {
        let first = try addPDFMark(to: pdf, page: 1, text: "used exactly once",
                                   colour: .yellow, note: "original", author: "Reader")
        let second = try addPDFMark(to: pdf, page: 1, text: "used exactly once",
                                    colour: .blue, note: "review", author: "Reviewer")
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(second.note, "review")
        XCTAssertEqual(second.author, "Reviewer")
        let third = try addPDFMark(to: pdf, page: 1, text: "used exactly once",
                                   colour: .blue, note: "review", author: "Reviewer")
        XCTAssertEqual(Set([first.id, second.id, third.id]).count, 3)

        let edited = try editPDFMark(in: pdf, id: second.id, note: "revised")
        XCTAssertEqual(edited.id, second.id)
        XCTAssertEqual(edited.note, "revised")
        XCTAssertEqual(pdfMarks(in: pdf).map(\.note), ["original", "revised", "review"])
    }

    /// The six characters shown beside a note name the same mark the tools change, read
    /// from the open document the way the app reads it.
    func testTheShortIdShownForAMarkIsOneTheToolsTake() throws {
        let made = try addPDFMark(to: pdf, page: 1, text: "used exactly once",
                                  colour: .systemYellow, note: "the key rule")
        try addPDFMark(to: pdf, page: 1, text: "Affine types", colour: .systemRed)
        let document = try XCTUnwrap(PDFDocument(url: pdf))
        let page = try XCTUnwrap(document.page(at: 0))
        let shown = pdfMarkShortIDs(on: [page, page])
        XCTAssertEqual(shown.count, 2)
        XCTAssertTrue(shown.values.allSatisfy { $0.count == 6 }, "\(shown)")
        XCTAssertEqual(Set(shown.values).count, 2)
        XCTAssertEqual(made.shortID.count, 6)
        XCTAssertEqual(pdfMarks(in: pdf).first { $0.id == made.id }?.shortID, made.shortID)
        XCTAssertTrue(shown.values.contains(made.shortID))

        let edited = try editPDFMark(in: pdf, id: "#" + made.shortID.uppercased(),
                                     note: "named by its short id")
        XCTAssertEqual(edited.id, made.id)
        XCTAssertEqual(edited.shortID, made.shortID)
        XCTAssertEqual(pdfMarks(in: pdf).first { $0.id == made.id }?.note, "named by its short id")
        try removePDFMark(from: pdf, id: made.shortID)
        XCTAssertFalse(pdfMarks(in: pdf).contains { $0.id == made.id })
    }

    /// Two marks whose six characters clash, a pair found by searching boxes on page one,
    /// each show a longer id ending in those six. The six alone are refused, naming both,
    /// rather than taken to mean either.
    func testMarksThatWouldShareAShortIdEachGetALongerOne() throws {
        let document = try XCTUnwrap(PDFDocument(url: pdf))
        let page = try XCTUnwrap(document.page(at: 0))
        for (x, y, note) in [(149.0, 613.0, "first"), (168.0, 145.0, "second")] {
            let mark = PDFAnnotation(bounds: CGRect(x: x, y: y, width: 40, height: 10),
                                     forType: .highlight, withProperties: nil)
            mark.contents = note
            page.addAnnotation(mark)
        }
        let live = pdfMarkShortIDs(on: [page])
        XCTAssertTrue(document.write(to: pdf))

        let marks = pdfMarks(in: pdf)
        XCTAssertEqual(marks.first { $0.note == "first" }?.shortID, "ko523er")
        XCTAssertEqual(marks.first { $0.note == "second" }?.shortID, "qo523er")
        XCTAssertEqual(Set(live.values), ["ko523er", "qo523er"], "the app shows what the tools take")

        XCTAssertThrowsError(try editPDFMark(in: pdf, id: "#o523er", note: "either")) { error in
            XCTAssertTrue("\(error)".contains("#ko523er, #qo523er"), "\(error)")
        }
        let edited = try editPDFMark(in: pdf, id: "#qo523er", note: "the second, renamed")
        XCTAssertEqual(edited.shortID, "qo523er")
        XCTAssertEqual(pdfMarks(in: pdf).map(\.note).sorted(), ["first", "the second, renamed"])
    }

    func testTextThatIsMissingOrRepeatedIsRefused() throws {
        XCTAssertThrowsError(try addPDFMark(to: pdf, page: 1, text: "session types", colour: .yellow))
        XCTAssertThrowsError(try addPDFMark(to: pdf, page: 1, text: "types", colour: .yellow))
        XCTAssertThrowsError(try addPDFMark(to: pdf, page: 2, text: "Affine", colour: .yellow))
        XCTAssertTrue(pdfMarks(in: pdf).isEmpty)
    }

    func testAQuoteMatchesAcrossHyphensLigaturesAndCurlyQuotes() {
        let page = "the \u{FB01}rst lin-\near value\u{2019}s use"
        let found = matches(of: "first linear value's use", in: page)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual((page as NSString).substring(with: found[0]), "\u{FB01}rst lin-\near value\u{2019}s use")
    }
}
