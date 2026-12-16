import Foundation

/// A follow-up written under a note.
///
/// Replies live in the note's own text, after a line that says who wrote them and when.
/// PDFKit can neither write nor read the reply link the PDF format defines, so a reply
/// kept anywhere else would vanish the next time the file was saved. In the text, every
/// reader shows the whole thread and the tools read it with the note.
public struct NoteReply: Equatable {
    public let author: String
    public let date: String
    public let text: String
}

/// A note as first written, and the replies added under it, oldest first.
public func noteThread(_ note: String) -> (note: String, replies: [NoteReply]) {
    let header = #/Reply(?: from (.+))? on (\d{4}-\d{2}-\d{2} \d{2}:\d{2}):/#
    let lines = note.components(separatedBy: "\n")
    var opening: [String] = []
    var replies: [(author: String, date: String, lines: [String])] = []
    for (index, line) in lines.enumerated() {
        let startsBlock = index == 0 || lines[index - 1].trimmingCharacters(in: .whitespaces).isEmpty
        if startsBlock, let match = line.wholeMatch(of: header) {
            replies.append((match.1.map(String.init) ?? "", String(match.2), []))
        } else if replies.isEmpty {
            opening.append(line)
        } else {
            replies[replies.count - 1].lines.append(line)
        }
    }
    func joined(_ lines: [String]) -> String {
        lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return (joined(opening), replies.map { NoteReply(author: $0.author, date: $0.date, text: joined($0.lines)) })
}

/// The note with one more reply at the end.
public func appendingReply(_ reply: String, by author: String, at date: Date,
                           to note: String) -> String {
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.dateFormat = "yyyy-MM-dd HH:mm"
    let name = author.trimmingCharacters(in: .whitespacesAndNewlines)
    let header = (name.isEmpty ? "Reply" : "Reply from \(name)") + " on \(format.string(from: date)):"
    let before = note.trimmingCharacters(in: .whitespacesAndNewlines)
    return (before.isEmpty ? "" : before + "\n\n") + header + "\n"
        + reply.trimmingCharacters(in: .whitespacesAndNewlines)
}
