import XCTest
@testable import PaperShelfCore

final class NoteRepliesTests: XCTestCase {
    private let noon = ISO8601DateFormatter().date(from: "2026-12-16T12:00:00Z")!

    func testRepliesAddedToANoteReadBackInOrder() {
        var note = "Shouldn't this be a definition?"
        note = appendingReply("The revised definition requires fresh IDs.", by: "Jonathan",
                              at: noon, to: note)
        note = appendingReply("  Agreed.\n\nBoth steps.\n", by: "", at: noon, to: note)
        let thread = noteThread(note)
        XCTAssertEqual(thread.note, "Shouldn't this be a definition?")
        XCTAssertEqual(thread.replies.map(\.author), ["Jonathan", ""])
        XCTAssertEqual(thread.replies.map(\.text),
                       ["The revised definition requires fresh IDs.", "Agreed.\n\nBoth steps."])
        XCTAssertTrue(thread.replies.allSatisfy { $0.date.count == 16 }, "\(thread.replies)")
        XCTAssertTrue(note.hasPrefix("Shouldn't this be a definition?\n\nReply from Jonathan on "))
    }

    func testANoteWithoutRepliesIsLeftWhole() {
        let note = "RE: admitted\nshouldn't this be a definition?\n\nJ: The revised definition."
        let thread = noteThread(note)
        XCTAssertEqual(thread.note, note)
        XCTAssertTrue(thread.replies.isEmpty)
    }

    /// A header in the middle of a paragraph is the reader's own words, not a reply.
    func testAHeaderInsideAParagraphIsNotAReply() {
        let note = "Quoting the log:\nReply from Ana on 2026-01-02 10:00:\nend"
        XCTAssertTrue(noteThread(note).replies.isEmpty)
        XCTAssertEqual(noteThread(note).note, note)
    }
}
