import SwiftUI
import AppKit
import PDFKit
import PaperShelfCore

/// Owns the live `PDFView` for the file on screen, so selections can be turned into marks
/// and marks can be listed and jumped to.
///
/// Annotating writes to the file straight away, the way a reader does. That is outside the
/// preview-then-apply flow on purpose: a note is not a rename waiting to be approved, it
/// is a change to the document you are reading. It is recorded in the log, and ⌘Z takes
/// it back: see `undoLastMarkChange`.
@MainActor
@Observable
final class Annotator {
    private static let readers = NSHashTable<Annotator>.weakObjects()
    private(set) var marks: [Mark] = [] {
        didSet { shortIDs = pdfMarkShortIDs(on: marks.compactMap(\.annotation.page)) }
    }
    /// What the tools and a conversation call each mark, by its annotation. Missing for a
    /// kind of mark the tools do not list.
    private(set) var shortIDs: [ObjectIdentifier: String] = [:]
    /// What ⌘Z would take back, most recent last.
    ///
    /// Per document and per reader: the stack is dropped when another file is attached,
    /// because the marks are already in the file by then and a step pointing at a page of
    /// a document nobody is looking at is not an undo, it is a way to edit a file behind
    /// your back.
    private var markUndo: [MarkChange] = []
    /// How far back it goes. A reader marks a passage, sees the wrong colour and presses
    /// ⌘Z, and does that three times in a row; nobody walks back a hundred.
    private static let undoDepth = 32
    var canUndoMarkChange: Bool { !markUndo.isEmpty }

    /// One step back. Each case carries what it needs to put things as they were, and
    /// nothing else: the annotation objects themselves survive being taken off a page, so
    /// putting one back is the same object on the same page rather than a copy that would
    /// have a new identity in the file.
    private enum MarkChange {
        /// A highlight, or several: one selection crossing a page break makes one mark per
        /// page and they go back together, because one ⌘Z should take back one action.
        case added([Mark])
        /// The page as well as the mark: `PDFAnnotation.page` goes nil the moment a page
        /// lets go of it, so the annotation on its own no longer knows where it belongs.
        case removed(Mark, PDFPage)
        case recoloured(Mark, NSColor)
        case renoted(Mark, String)
    }
    private(set) var hasSelection = false
    private(set) var webArticle: WebArticle?
    var readingLiveWebsite = false
    /// The active highlighter follows each completed text selection until it is toggled off.
    private var automaticHighlightColour: NSColor?
    private var selectionClearTask: Task<Void, Never>?
    var automaticHighlighting: Bool { automaticHighlightColour != nil }
    /// Where the selection sits, in the preview's own coordinates, so the bar can be put
    /// next to it rather than parked at the bottom of the page.
    private(set) var selectionRect: CGRect?
    private(set) var lastError: String?
    /// The mark being looked at, so the rail can show it and the page can point at it.
    var selectedMark: UUID?
    /// The document's own table of contents, if it has one.
    private(set) var contents: [Chapter] = []
    /// Named return points kept in the library, separate from PDF annotations.
    private(set) var bookmarks: [Bookmark] = []
    /// The transient Find session for the document on screen. This belongs to the live
    /// PDF rather than the library index: a file can be found before a scan, and after it
    /// has changed on disk but before a later indexing pass reaches it.
    var showsFind = false
    private(set) var findFocusToken = 0
    var findQuery = ""
    private(set) var findHits: [FindHit] = []
    private(set) var selectedFindHit: Int?
    /// The sibling Markdown companion's last write, so the Notes rail can say whether
    /// the file on disk still matches this PDF.
    private(set) var notesSidecarDate: Date?
    /// The date this reader's own write left on the PDF, so a refresh can tell a rewrite
    /// by another program from the file this app has just saved.
    private(set) var writtenDate: Date?
    /// The page on screen, one-based, and how many there are. Published so the Info panel
    /// can say where you are, and written to the library so the shelf can say which books
    /// are open.
    private(set) var page = 1
    private(set) var pageCount = 0

    /// What the open document says it is called, and by whom.
    ///
    /// Read off the file on screen rather than from the plan. The plan carries these too,
    /// but only once a run has read the file, so a window opened straight onto a document
    /// was titled with its filename until somebody pressed Review names.
    private(set) var statedTitle: String?
    private(set) var statedAuthor: String?

    /// Whether there is a document to look at from the side. The rail shows the outline
    /// where there is one and the pages themselves where there is not, so what it needs
    /// is pages, not chapters -- a scan has none of the latter and is exactly the kind of
    /// document a column of thumbnails is for.
    var hasPages: Bool { pageCount > 0 }
    var hasBookmarks: Bool { !bookmarks.isEmpty }
    var bookmarkOnCurrentPage: Bookmark? {
        bookmarks.first { $0.page == page }
    }

    /// One outline entry, flattened with its depth. A table of contents is read top to
    /// bottom far more often than it is folded, and indentation carries the structure
    /// without a disclosure triangle on every line.
    struct Chapter: Identifiable {
        let id = UUID()
        let label: String
        let level: Int
        let page: Int?
        let destination: PDFDestination?
    }

    struct Mark: Identifiable {
        let id: UUID
        let page: Int
        let kind: String
        /// What the mark sits on, read off the page.
        let quoted: String
        let note: String
        /// What it was painted with, read back off the annotation.
        let colour: NSColor
        /// When this mark was last changed, read from the PDF annotation.
        let timestamp: Date
        let annotation: PDFAnnotation
        /// Who made it, as the PDF records it: the reader, an assistant, another app.
        var author: String { annotation.userName ?? "" }
        /// The number printed on the page, which PDFKit reads from the document's labels.
        var pageLabel: String { annotation.page?.label ?? "" }

        init(id: UUID = UUID(), page: Int, kind: String, quoted: String, note: String,
             colour: NSColor, timestamp: Date? = nil, annotation: PDFAnnotation) {
            self.id = id
            self.page = page
            self.kind = kind
            self.quoted = quoted
            self.note = note
            self.colour = colour
            self.timestamp = timestamp ?? annotation.modificationDate ?? Date()
            self.annotation = annotation
        }
    }

    /// One exact match in the live PDF. Keeping PDFKit's selection is what lets a list
    /// row return to the right instance of a repeated phrase, rather than merely to its
    /// page.
    struct FindHit: Identifiable {
        let id: Int
        let page: Int
        let text: String
        fileprivate let selection: PDFSelection?
        /// Set when the match is in a note rather than on the page, so choosing it turns
        /// to the mark the note is written on.
        let mark: UUID?
    }

    /// Marks in reading order: by page, then down the page, then across it.
    ///
    /// Both ways marks arrive are out of order on their own. The initial scan takes each
    /// page's annotations in the order the file stores them, which is the order they were
    /// made rather than where they sit; and a new highlight was appended, so a passage
    /// marked on page 1 landed under one from page 7. Sorting here is what makes the list
    /// beside the page agree with the page.
    /// Where the current selection starts: its page, one-based, and the top of its first
    /// line in page coordinates. A note on it is listed here once saved.
    var selectionStart: (page: Int, top: CGFloat)? {
        guard hasSelection, let view, let document = view.document,
              let selection = view.currentSelection, let page = selection.pages.first
        else { return nil }
        return (document.index(for: page) + 1, selection.bounds(for: page).maxY)
    }

    static func precedes(_ first: Mark, _ second: Mark) -> Bool {
        if first.page != second.page { return first.page < second.page }
        let top = first.annotation.bounds.maxY
        let other = second.annotation.bounds.maxY
        // PDF coordinates grow upwards, so the higher box is the earlier line. A point of
        // slack keeps two marks on the same line ordered left to right instead of by a
        // rounding difference in their heights.
        if abs(top - other) > 1 { return top > other }
        return first.annotation.bounds.minX < second.annotation.bounds.minX
    }

    weak var view: PDFView?
    private(set) var customZoomPercent: Int?

    var canPrint: Bool {
        guard !readingLiveWebsite, let document = view?.document else { return false }
        return !document.isLocked && document.allowsPrinting && document.pageCount > 0
    }

    @discardableResult
    func printPDF() -> Bool {
        guard canPrint, let view else { return false }
        view.print(with: NSPrintInfo.shared.copy() as! NSPrintInfo,
                   autoRotate: true, pageScaling: .pageScaleDownToFit)
        return true
    }

    /// Prints a file that is not on screen, scaled the way the page would be. ⌘P on a row
    /// of the list with no page beside it, or in the BibTeX view, did nothing at all.
    static func printFile(_ url: URL, passwords: [String]) -> Bool {
        guard let document = PDFDocument(url: url) else { return false }
        if document.isLocked {
            for password in passwords where document.unlock(withPassword: password) { break }
        }
        guard !document.isLocked, document.allowsPrinting, document.pageCount > 0,
              let operation = document.printOperation(for: NSPrintInfo.shared.copy() as? NSPrintInfo,
                                                      scalingMode: .pageScaleDownToFit,
                                                      autoRotate: true)
        else { return false }
        operation.run()
        return true
    }

    func setPageFit(_ mode: PageFit) {
        customZoomPercent = nil
        (view as? FitWidthPDFView)?.requestFit(mode)
    }

    @objc private func scaleChanged() {
        guard let view else { customZoomPercent = nil; return }
        customZoomPercent = (view as? FitWidthPDFView)?.usesCustomZoom == true
            ? Int((view.scaleFactor * 100).rounded()) : nil
    }
    private(set) var url: URL?
    /// Whether the file on screen is locked: none of the passwords it was offered opened it.
    private(set) var isLocked = false
    var isEncrypted: Bool { view?.document?.isEncrypted ?? false }
    private(set) var documentID: String?

    /// Bumped on every attach, so a scan still walking the file you just left stops
    /// instead of publishing its marks over the one you are looking at now.
    private var generation = 0
    private var scan: Task<Void, Never>?

    /// A save waiting out the pause after the last edit, and whether there is anything to
    /// write. Recolouring a mark or typing a note used to serialize the whole document on
    /// every keystroke; now a burst of edits costs one write.
    private var saveTask: Task<Void, Never>?
    private var writeTask: Task<Void, Never>?
    private var unsaved = false

    /// Whether the page carries marks the file does not have yet. Re-reading the file
    /// while that is true would throw them away.
    var hasUnwrittenMarks: Bool { unsaved || saveTask != nil }

    /// Whether this paper was opened to read rather than shown in passing. Only then does a
    /// paper with marks and no notes file get one as soon as its marks are read: a list
    /// arrowed through should not leave a new file beside every PDF it passed.
    var opensToRead = false {
        didSet { if opensToRead, !oldValue, scan == nil { refreshNotesFileIfStale() } }
    }

    init(opensToRead: Bool = false) {
        self.opensToRead = opensToRead
    }

    /// The last position written to the library, and the write waiting out a scroll. A
    /// page turn is cheap; a database write per scroll tick is not.
    private var positionTask: Task<Void, Never>?
    private var writtenPage: Int?
    private var bookmarksTask: Task<Void, Never>?
    private var automaticHighlightTask: Task<Void, Never>?

    func attach(_ view: PDFView, url: URL) {
        Self.readers.add(self)
        // Whatever the previous document still owed the disk, it owes now: the debounce
        // must never outlive the file it was waiting for.
        flush()
        NotificationCenter.default.removeObserver(self, name: .PDFViewPageChanged, object: nil)
        NotificationCenter.default.removeObserver(self, name: .PDFViewScaleChanged, object: nil)
        NotificationCenter.default.removeObserver(self, name: .PDFDocumentDidUnlock, object: nil)
        self.view = view
        self.url = url
        lastError = nil
        automaticHighlightColour = nil
        automaticHighlightTask?.cancel()
        automaticHighlightTask = nil
        documentID = nil
        generation &+= 1
        marks = []
        // A step pointing into the document being replaced is not an undo any more, it is
        // a way to edit a file nobody is looking at.
        markUndo.removeAll()
        contents = []
        bookmarksTask?.cancel()
        bookmarksTask = nil
        bookmarks = []
        closeFind()
        notesSidecarDate = sidecarDate(for: url)
        writtenDate = nil
        writtenPage = nil
        pageCount = view.document?.pageCount ?? 0
        isLocked = view.document?.isLocked ?? false
        page = 1
        let attributes = view.document?.documentAttributes
        webArticle = view.document.flatMap(WebArticle.read)
        statedTitle = stated(attributes?[PDFDocumentAttribute.titleAttribute])
        statedAuthor = stated(attributes?[PDFDocumentAttribute.authorAttribute])
        NotificationCenter.default.addObserver(
            self, selector: #selector(pageChanged), name: .PDFViewPageChanged, object: view)
        NotificationCenter.default.addObserver(
            self, selector: #selector(scaleChanged), name: .PDFViewScaleChanged, object: view)
        // A locked file asks for its password over the page, in PDFKit's own field. Its
        // marks, outline and title cannot be read until that is answered, so they are read
        // again when it is.
        if let document = view.document, document.isLocked {
            NotificationCenter.default.addObserver(
                self, selector: #selector(documentUnlocked), name: .PDFDocumentDidUnlock,
                object: document)
        }
        scaleChanged()
        restorePosition()
        // Outline and annotation walks are deferred one run-loop turn. The PDF page can
        // paint and accept keyboard input before a long book's notes have been indexed.
        let mine = generation
        Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, mine == self.generation else { return }
            self.readContents()
            self.startScanningForMarks()
        }
    }

    /// Stop observing the old page before its canvas is reused for another document.
    func detach() {
        flush()
        NotificationCenter.default.removeObserver(self, name: .PDFViewPageChanged, object: nil)
        NotificationCenter.default.removeObserver(self, name: .PDFViewScaleChanged, object: nil)
        NotificationCenter.default.removeObserver(self, name: .PDFDocumentDidUnlock, object: nil)
        generation &+= 1
        automaticHighlightTask?.cancel()
        positionTask?.cancel()
        bookmarksTask?.cancel()
        automaticHighlightColour = nil
        closeFind()
        view = nil
        customZoomPercent = nil
        url = nil
        documentID = nil
        marks = []
        contents = []
        bookmarks = []
        webArticle = nil
        pageCount = 0
        page = 1
    }

    func finishSaving() async {
        flush()
        await writeTask?.value
    }

    /// Every open paper written, for the moment the app is about to go away.
    static func finishAll() async {
        for reader in readers.allObjects { await reader.finishSaving() }
    }

    /// Locks the file on screen with `password`, or takes its password off when that is
    /// nil, once the marks still waiting have been written into it. `typed` is a password
    /// somebody gave to open it, tried before the ones already known. Nil on success, or
    /// what went wrong in a sentence; either way the file is never left half written.
    func changePassword(to password: String?, typed: String? = nil) async -> String? {
        guard let url else { return "There is no PDF open." }
        await finishSaving()
        let known = (typed.map { [$0] } ?? []) + Prefs.shared.pdfPasswords
        let name = url.lastPathComponent
        let failure = await Task.detached { () -> String? in
            do {
                try PaperShelfCore.setPassword(password, on: url, known: known)
                return nil
            } catch PasswordChange.wrongPassword {
                return "That password does not open \(name)."
            } catch {
                return "\(name) could not be rewritten. It is as it was."
            }
        }.value
        guard failure == nil else { return failure }
        if let password { SessionSecret.shared.remember(password) }
        // Re-read now rather than at the next poll: a mark made in between would write the
        // document this view still holds, unlocked, back over the file just locked.
        NotificationCenter.default.post(name: .pdfRewritten, object: url)
        return nil
    }

    func reportOpenFailure(_ url: URL) {
        lastError = "Could not open \(url.lastPathComponent)"
    }

    static func prepareToRemove(_ url: URL) async throws {
        let readers = readers.allObjects
        let target = url.resolvingSymlinksInPath()
        for reader in readers where reader.url?.resolvingSymlinksInPath() == target { reader.flush() }
        // A tab left moments ago may still be writing its final annotation.
        for reader in readers { await reader.writeTask?.value }
        if let failure = readers.first(where: { $0.url?.resolvingSymlinksInPath() == target && $0.lastError != nil })?.lastError {
            throw NSError(domain: "PaperShelf", code: 1, userInfo: [NSLocalizedDescriptionKey: failure])
        }
    }

    static func didRemove(_ url: URL) {
        for reader in readers.allObjects where reader.url?.resolvingSymlinksInPath() == url.resolvingSymlinksInPath() { reader.detach() }
        NotificationCenter.default.post(name: .readingFileRemoved, object: url)
    }

    func setDocumentID(_ id: String?) {
        documentID = id
        bookmarksTask?.cancel()
        bookmarksTask = nil
        bookmarks = []
        loadBookmarks()
    }

    private func loadBookmarks() {
        guard let documentID, let library = Library.shared else { return }
        let mine = generation
        bookmarksTask = Task { @MainActor [weak self] in
            let loaded = try? await library.bookmarks(forDocument: documentID)
            guard let self, mine == self.generation, self.documentID == documentID else { return }
            self.bookmarks = loaded ?? []
            self.bookmarksTask = nil
        }
    }

    /// Adds or removes the bookmark on the current page. The immediate Boolean lets a
    /// command report whether it had a document to act on; the database work stays off
    /// the button's synchronous path.
    @discardableResult
    func toggleBookmark() -> Bool {
        guard hasPages, let url, let library = Library.shared else { return false }
        let targetPage = page
        let mine = generation
        bookmarksTask?.cancel()
        bookmarksTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let documentID: String
            if let existing = self.documentID {
                documentID = existing
            } else {
                let file = url.resolvingSymlinksInPath()
                let input = await Task.detached { indexInput(for: file) }.value
                guard let record = (try? await library.indexDocuments([input]))?.first,
                      mine == self.generation else { return }
                documentID = record.id
                self.documentID = documentID
            }
            let existing: Bookmark?
            do {
                existing = try await library.bookmark(documentID: documentID, page: targetPage)
            } catch {
                return
            }
            if let existing {
                try? await library.removeBookmark(existing.id)
            } else {
                _ = try? await library.addBookmark(documentID: documentID, page: targetPage)
            }
            guard mine == self.generation, self.documentID == documentID else { return }
            self.bookmarks = (try? await library.bookmarks(forDocument: documentID)) ?? []
            self.bookmarksTask = nil
        }
        return true
    }

    @discardableResult
    func removeBookmark(_ bookmark: Bookmark) -> Bool {
        guard bookmark.documentID == documentID, let library = Library.shared else { return false }
        let mine = generation
        bookmarksTask?.cancel()
        bookmarksTask = Task { @MainActor [weak self] in
            try? await library.removeBookmark(bookmark.id)
            guard let self, mine == self.generation, self.documentID == bookmark.documentID else { return }
            self.bookmarks = (try? await library.bookmarks(forDocument: bookmark.documentID)) ?? []
            self.bookmarksTask = nil
        }
        return true
    }

    @discardableResult
    func renameBookmark(_ bookmark: Bookmark, label: String) -> Bool {
        guard bookmark.documentID == documentID, let library = Library.shared else { return false }
        let mine = generation
        bookmarksTask?.cancel()
        bookmarksTask = Task { @MainActor [weak self] in
            _ = try? await library.renameBookmark(bookmark.id, label: label)
            guard let self, mine == self.generation, self.documentID == bookmark.documentID else { return }
            self.bookmarks = (try? await library.bookmarks(forDocument: bookmark.documentID)) ?? []
            self.bookmarksTask = nil
        }
        return true
    }

    func jump(to bookmark: Bookmark) {
        guard bookmark.documentID == documentID else { return }
        go(toPage: bookmark.page)
    }

    /// A document attribute worth showing: a string, with something in it. PDFs written
    /// by LaTeX routinely carry an empty title, and a window titled "" is worse than one
    /// titled with the filename.
    private func stated(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Walks the pages for marks a slice at a time, giving the run loop a turn between
    /// slices.
    ///
    /// Reading one page's annotations costs a fraction of a millisecond and a thesis has
    /// two hundred pages, so doing the whole walk at once held the main thread for about a
    /// tenth of a second every time the selection moved. The pages belong to the view's
    /// own document, which is the main thread's, so this cannot be moved off it: it is
    /// broken up instead, and abandoned the moment another file is attached.
    private func startScanningForMarks() {
        scan?.cancel()
        let mine = generation
        scan = Task { @MainActor [weak self] in
            guard let self, let document = self.view?.document else { return }
            await Task.yield()
            var found: [Mark] = []
            for index in 0..<document.pageCount {
                if index % 4 == 3 { await Task.yield() }
                guard !Task.isCancelled, mine == self.generation else { return }
                guard let page = document.page(at: index) else { continue }
                found.append(contentsOf: self.marks(on: page, page: index + 1))
            }
            guard !Task.isCancelled, mine == self.generation else { return }
            self.marks = found.sorted(by: Annotator.precedes)
            self.scan = nil
            self.refreshNotesFileIfStale()
        }
    }

    /// Brings the notes file up to the marks just read when the PDF is newer than it.
    ///
    /// Marks made in Preview or Acrobat, and a PDF another program rewrote, reached the
    /// file only once something was marked here or Sync was pressed, so a paper could sit
    /// with its highlights and a notes file that said nothing of them. A file that already
    /// exists is kept current wherever the paper is shown; a new one is written only for
    /// a paper opened to read, and never for one with no marks.
    private func refreshNotesFileIfStale() {
        guard let url, Prefs.shared.syncNotesSidecar, !notesSidecarIsCurrent,
              !hasUnwrittenMarks else { return }
        let manager = FileManager.default
        let exists = manager.fileExists(atPath: notesSidecarURL(for: url).path)
            || manager.fileExists(atPath: legacyNotesSidecarURL(for: url).path)
        guard exists || (opensToRead && !marks.isEmpty) else { return }
        syncNotesSidecar()
    }

    private func rescanIfNeeded() {
        guard scan != nil else { return }
        startScanningForMarks()
    }

    /// One page's marks. Keeping this as the single annotation projection means the
    /// initial scan and any future rescan cannot disagree about what a mark is.
    /// What counts as a mark: something a reader put on the page.
    ///
    /// Not every annotation is one. A paper built by LaTeX carries a Link annotation for
    /// every citation and cross-reference, and a form carries a Widget for every field;
    /// listing those in the notes rail buried four real highlights under forty
    /// hyperlinks. Popup is the tail of a text note rather than a mark of its own.
    private static let markTypes: Set<String> = [
        "Highlight", "Underline", "StrikeOut", "Squiggly", "Text", "FreeText", "Ink",
    ]

    private func marks(on page: PDFPage, page number: Int) -> [Mark] {
        page.annotations.compactMap { annotation in
            let type = annotation.type ?? "Note"
            guard Annotator.markTypes.contains(type) else { return nil }
            let id = marks.first { $0.annotation === annotation }?.id ?? UUID()
            // A sticky note quotes nothing: the words under its icon are not what it is
            // about, and the library's own reading of marks already says so.
            return Mark(id: id, page: number, kind: type,
                        quoted: type == "Text" ? "" : quotedText(of: annotation, on: page),
                        note: annotation.contents ?? "", colour: annotation.color,
                        annotation: annotation)
        }
    }

    /// The page turned to, remembered.
    ///
    /// Debounced: scrolling a long document walks through pages several a second, and a
    /// write for each of them is a database transaction per scroll tick. What is
    /// published moves immediately; only the trip to the library waits.
    @objc private func documentUnlocked() {
        guard let view, let url else { return }
        attach(view, url: url)
    }

    @objc private func pageChanged() {
        guard let view, let document = view.document, let current = view.currentPage else { return }
        page = document.index(for: current) + 1
        pageCount = document.pageCount
        positionTask?.cancel()
        let mine = generation
        positionTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            await self?.writePosition(generation: mine)
        }
    }

    private func writePosition(generation mine: Int) async {
        guard mine == generation, let url, page != writtenPage,
              let library = Library.shared else { return }
        let path = url.resolvingSymlinksInPath().path
        let here = page
        let total = pageCount > 0 ? pageCount : nil
        writtenPage = here
        guard let record = try? await library.document(atPath: path) else { return }
        try? await library.rememberReadingPosition(documentID: record.id, page: here,
                                                   pageCount: total)
    }

    /// Opens a book where it was left, which is what makes remembering the page worth
    /// anything. A document the library has never seen simply opens at the top.
    private func restorePosition() {
        guard let url, let library = Library.shared else { return }
        let path = url.resolvingSymlinksInPath().path
        let mine = generation
        Task { [weak self] in
            guard let record = try? await library.document(atPath: path),
                  let position = try? await library.readingPosition(forDocument: record.id),
                  position.isInProgress
            else { return }
            await MainActor.run {
                guard let self, mine == self.generation, let view = self.view,
                      let document = view.document,
                      let page = document.page(at: min(position.page, document.pageCount) - 1)
                else { return }
                view.go(to: PDFDestination(page: page, at: CGPoint(x: 0, y: page.bounds(for: .mediaBox).maxY)))
                self.page = position.page
                self.writtenPage = position.page
            }
        }
    }

    private func readContents() {
        guard let document = view?.document, let root = document.outlineRoot else {
            contents = []
            return
        }
        var found: [Chapter] = []
        func walk(_ node: PDFOutline, level: Int) {
            for index in 0..<node.numberOfChildren {
                guard let child = node.child(at: index) else { continue }
                let page = child.destination?.page.map { document.index(for: $0) + 1 }
                found.append(Chapter(label: child.label ?? "Untitled", level: level,
                                     page: page, destination: child.destination))
                walk(child, level: level + 1)
            }
        }
        walk(root, level: 0)
        contents = found
    }

    /// Turns to a page, one-based, clamped to the document. The palette's `:` and the
    /// jump that follows a full-text hit both come through here. The page turns without
    /// moving sideways: on a zoomed page, x 0 sent every arrow press to the left edge.
    func go(toPage number: Int) {
        guard let view, let document = view.document, document.pageCount > 0,
              let page = document.page(at: min(max(number, 1), document.pageCount) - 1)
        else { return }
        view.go(to: PDFDestination(page: page, at: CGPoint(x: kPDFDestinationUnspecifiedValue,
                                                           y: page.bounds(for: .mediaBox).maxY)))
    }

    func openFind() {
        guard hasPages else { return }
        findFocusToken &+= 1
        showsFind = true
        updateFindHits()
    }

    func closeFind() {
        showsFind = false
        findQuery = ""
        findHits = []
        selectedFindHit = nil
    }

    /// Replaces the visible hit list for the current query. PDFKit owns this document on
    /// the main actor, so the lookup stays here with the view rather than racing it from
    /// a background task.
    func updateFindHits() {
        let query = findQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let document = view?.document, !query.isEmpty else {
            findHits = []
            selectedFindHit = nil
            return
        }
        let onPage = document.findString(query, withOptions: [.caseInsensitive])
            .compactMap { selection -> FindHit? in
                guard let page = selection.pages.first else { return nil }
                return FindHit(id: 0, page: document.index(for: page) + 1,
                               text: Self.findLabel(selection.string ?? query),
                               selection: selection, mark: nil)
            }
        // A note is not text on the page, so PDFKit cannot find it; the highlighted
        // passage is, and is already found above.
        let inNotes = marks.filter { $0.note.localizedStandardContains(query) }.map {
            FindHit(id: 0, page: $0.page, text: Self.findLabel($0.note), selection: nil, mark: $0.id)
        }
        // A stable sort keeps each page's own matches in page order, its notes after them.
        let merged = (onPage + inNotes).enumerated()
            .sorted { ($0.element.page, $0.offset) < ($1.element.page, $1.offset) }
        findHits = merged.enumerated().map { index, entry in
            let hit = entry.element
            return FindHit(id: index, page: hit.page, text: hit.text,
                           selection: hit.selection, mark: hit.mark)
        }
        selectedFindHit = findHits.isEmpty ? nil : 0
    }

    func selectFindHit(at index: Int, jumping: Bool = true) {
        guard findHits.indices.contains(index) else { return }
        selectedFindHit = index
        guard jumping, let view else { return }
        let hit = findHits[index]
        if let selection = hit.selection {
            view.go(to: selection)
            view.setCurrentSelection(selection, animate: true)
        } else if let mark = marks.first(where: { $0.id == hit.mark }) {
            jump(to: mark)
        }
    }

    func stepFind(by delta: Int, jumping: Bool = true) {
        guard !findHits.isEmpty else { return }
        let current = selectedFindHit ?? (delta > 0 ? -1 : 0)
        selectFindHit(at: (current + delta + findHits.count) % findHits.count, jumping: jumping)
    }

    func jumpToSelectedFindHit() {
        guard let selectedFindHit else { return }
        selectFindHit(at: selectedFindHit)
    }

    private static func findLabel(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .joined(separator: " ")
    }

    /// What the open document says about a phrase: the page, the line it sits on, and a
    /// way back to it. The palette's `/` is this, and nothing else in the app could
    /// answer it -- the library's index knows the text of every document except the one
    /// being read, which may have been edited since it was indexed.
    func find(_ text: String, limit: Int = 8) -> [(page: Int, line: String, jump: () -> Void)] {
        guard let view, let document = view.document, text.count > 1 else { return [] }
        let matches = document.findString(text, withOptions: [.caseInsensitive])
        return matches.prefix(limit).compactMap { selection in
            guard let page = selection.pages.first else { return nil }
            let number = document.index(for: page) + 1
            let line = selection.string ?? text
            return (page: number, line: line, jump: { [weak view] in
                view?.go(to: selection)
                view?.setCurrentSelection(selection, animate: true)
            })
        }
    }

    /// The palette's passages from this document, each turning to where it was found.
    func pageHits(_ text: String) -> [PageHit] {
        find(text).map { hit in
            PageHit(id: "doc-\(hit.page)-\(hit.line.prefix(24))", page: hit.page,
                    line: hit.line, go: hit.jump)
        }
    }

    /// Moves to the next mark in the document and scrolls the page to it, since a
    /// highlight on a page you are not looking at is invisible by definition.
    func stepMark(by delta: Int) {
        guard !marks.isEmpty else { return }
        let current = marks.firstIndex { $0.id == selectedMark }
        let next = ((current ?? (delta > 0 ? -1 : 0)) + delta + marks.count) % marks.count
        jump(to: marks[next])
    }

    func go(to chapter: Chapter) {
        guard let view, let destination = chapter.destination else { return }
        view.go(to: destination)
    }

    func selectionChanged() {
        guard let view, let selection = view.currentSelection,
              !(selection.string?.isEmpty ?? true), let page = selection.pages.first else {
            scheduleSelectionClear()
            return
        }
        selectionClearTask?.cancel()
        selectionClearTask = nil
        hasSelection = true

        if automaticHighlightColour != nil {
            scheduleAutomaticHighlight()
            return
        }

        // Union of the lines on the first page the selection touches.
        let lines = selection.selectionsByLine()
            .filter { $0.pages.contains(page) }
            .map { view.convert($0.bounds(for: page), from: page) }
        guard let first = lines.first else {
            selectionRect = nil
            return
        }
        let box = lines.dropFirst().reduce(first) { $0.union($1) }
        // AppKit measures from the bottom, SwiftUI from the top.
        selectionRect = CGRect(x: box.minX, y: view.bounds.height - box.maxY,
                               width: box.width, height: box.height)
    }

    /// PDFKit briefly clears the live selection while it recomputes a drag. Do not tear
    /// down the selection bar until that transient has had a chance to settle.
    private func scheduleSelectionClear() {
        selectionClearTask?.cancel()
        selectionClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard let self, !Task.isCancelled else { return }
            if self.view?.currentSelection?.string?.isEmpty != false {
                self.hasSelection = false
                self.selectionRect = nil
            }
            self.selectionClearTask = nil
        }
    }

    /// Arms the current colour for text selections, or returns the reader to ordinary
    /// selection when it is already armed.
    func toggleAutomaticHighlight(colour: NSColor) {
        if automaticHighlightColour == nil {
            automaticHighlightColour = colour
        } else {
            automaticHighlightColour = nil
            automaticHighlightTask?.cancel()
            automaticHighlightTask = nil
        }
    }

    /// Changing colour while the highlighter is armed changes the active tool too.
    func setAutomaticHighlightColour(_ colour: NSColor) {
        guard automaticHighlightColour != nil else { return }
        automaticHighlightColour = colour
    }

    /// PDFKit announces each drag update. Waiting briefly leaves one mark for the final
    /// selection instead of a mark for every word passed while dragging.
    private func scheduleAutomaticHighlight() {
        automaticHighlightTask?.cancel()
        automaticHighlightTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, !Task.isCancelled, self.hasSelection,
                  let colour = self.automaticHighlightColour else { return }
            _ = self.highlightSelection(colour: colour)
        }
    }

    /// What a live selection would hand to ChatGPT: the passage, the page it sits on, and
    /// a title for context. A selection is not a mark yet, so there is no stored page
    /// number or note the way `Mark` has them; both are read straight off the current
    /// selection and the file on screen, the same way `highlightSelection` reads the
    /// selection fresh rather than from a cached property.
    /// The selection as a message to a reading assistant, saying where it came from.
    func selectionPrompt() -> String? {
        selectionForHandoff().map {
            ChatGPTHandoff.prompt(quoted: $0.quoted, note: "", page: $0.page, title: $0.title)
        }
    }

    func selectionForHandoff() -> (quoted: String, page: Int, title: String)? {
        guard let view, let selection = view.currentSelection,
              let quoted = selection.string, !quoted.isEmpty,
              let page = selection.pages.first, let document = view.document else { return nil }
        let title = url?.deletingPathExtension().lastPathComponent ?? "Untitled"
        return (quoted: quoted, page: document.index(for: page) + 1, title: title)
    }

    /// The text a mark covers, from PaperShelfCore, which is also what the MCP server
    /// reads so that both see the same thing.
    private func quotedText(of annotation: PDFAnnotation, on page: PDFPage) -> String {
        PaperShelfCore.quotedText(of: annotation, on: page)
    }

    /// The selection is the only exact source for a mark just being made. Its union box
    /// also covers the ragged space before wrapped lines, which is why reading that box
    /// put words the reader did not highlight into the Notes rail.
    private func selectedText(in selection: PDFSelection, on page: PDFPage) -> String {
        selection.selectionsByLine()
            .filter { $0.pages.contains(page) }
            .compactMap(\.string)
            .joined(separator: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    /// Highlights whatever is selected.
    ///
    /// One annotation per page, not one per line. A highlight has to follow the line
    /// boxes to look right, but that is what `quadrilateralPoints` is for: several quads
    /// on one annotation. Making one annotation per line drew the same thing and then
    /// reported a two-line highlight as two separate marks, which is not what was made.
    ///
    /// A selection crossing a page break still yields one mark per page, because an
    /// annotation belongs to a page and cannot span two.
    @discardableResult
    func highlightSelection(colour: NSColor, note: String = "", kind: PDFAnnotationSubtype = .highlight) -> Int {
        guard let view, let document = view.document, let selection = view.currentSelection else { return 0 }
        var madeMarks: [Mark] = []

        for mark in addPDFHighlights(for: selection, colour: colour, note: note,
                                     kind: kind, author: Prefs.shared.signature) {
            guard let page = mark.page else { continue }
            madeMarks.append(Mark(page: document.index(for: page) + 1, kind: mark.type ?? "Note",
                                  quoted: selectedText(in: selection, on: page),
                                  note: mark.contents ?? "", colour: colour,
                                  annotation: mark))
        }

        guard !madeMarks.isEmpty else { return 0 }
        record(.added(madeMarks))
        let wasScanning = scan != nil
        scan?.cancel()
        marks.append(contentsOf: madeMarks)
        marks.sort(by: Annotator.precedes)
        if wasScanning { startScanningForMarks() }
        save()
        view.clearSelection()
        hasSelection = false
        // Adding an annotation does not require PDFView to lay out every page again.
        view.setNeedsDisplay(view.bounds)
        selectedMark = madeMarks.last?.id
        return madeMarks.count
    }

    /// Repaints an existing mark.
    func setColour(_ colour: NSColor, on mark: Mark) {
        record(.recoloured(mark, mark.annotation.color))
        mark.annotation.color = colour
        mark.annotation.modificationDate = Date()
        save()
        replace(mark, colour: colour, timestamp: mark.annotation.modificationDate)
        rescanIfNeeded()
        if let view { view.setNeedsDisplay(view.bounds) }
    }

    func remove(_ mark: Mark) {
        if let page = mark.annotation.page { record(.removed(mark, page)) }
        mark.annotation.page?.removeAnnotation(mark.annotation)
        if selectedMark == mark.id { selectedMark = nil }
        marks.removeAll { $0.id == mark.id }
        save()
        rescanIfNeeded()
        if let view { view.setNeedsDisplay(view.bounds) }
    }

    /// Clears every mark from the document. Destructive and not undoable, so the caller
    /// asks first.
    func removeAll() {
        guard let document = view?.document else { return }
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            for annotation in page.annotations
            where Annotator.markTypes.contains(annotation.type ?? "Note") {
                page.removeAnnotation(annotation)
            }
        }
        selectedMark = nil
        scan?.cancel()
        scan = nil
        marks.removeAll()
        // The steps in the stack point at annotations that are no longer on any page, so
        // there is nothing left for them to put back. This action asks first instead.
        markUndo.removeAll()
        save()
        if let view { view.setNeedsDisplay(view.bounds) }
    }

    /// Rewrites the note on an existing mark.
    func setNote(_ text: String, on mark: Mark) {
        record(.renoted(mark, mark.annotation.contents ?? ""))
        mark.annotation.contents = text
        mark.annotation.modificationDate = Date()
        save()
        replace(mark, note: text, timestamp: mark.annotation.modificationDate)
        rescanIfNeeded()
    }

    private func record(_ change: MarkChange) {
        markUndo.append(change)
        if markUndo.count > Annotator.undoDepth { markUndo.removeFirst() }
    }

    /// Takes back the last thing done to this document's marks.
    ///
    /// ⌘Z, which is what every reader expects of it. Marking a passage writes into the
    /// file immediately, so this writes into it again rather than cancelling something
    /// pending; the file is the document, and putting a highlight back the way it was is
    /// as much an edit as making it.
    ///
    /// The annotation objects are reused rather than rebuilt. PDFKit keeps an annotation
    /// alive after its page lets go of it, so an undone deletion puts the same annotation
    /// back on the same page: same bounds, same colour, same contents, and the same thing
    /// in the file as before it was removed.
    @discardableResult
    func undoLastMarkChange() -> Bool {
        guard let change = markUndo.popLast() else { return false }
        switch change {
        case .added(let made):
            let ids = Set(made.map(\.id))
            for mark in made { mark.annotation.page?.removeAnnotation(mark.annotation) }
            if let selected = selectedMark, ids.contains(selected) { selectedMark = nil }
            marks.removeAll { ids.contains($0.id) }
        case .removed(let mark, let page):
            page.addAnnotation(mark.annotation)
            marks.append(mark)
            marks.sort(by: Annotator.precedes)
            selectedMark = mark.id
        case .recoloured(let mark, let colour):
            mark.annotation.color = colour
            replace(mark, colour: colour)
        case .renoted(let mark, let note):
            mark.annotation.contents = note
            replace(mark, note: note)
        }
        save()
        rescanIfNeeded()
        if let view { view.setNeedsDisplay(view.bounds) }
        return true
    }

    /// The mark under a point in the preview, if there is one.
    ///
    /// The point arrives from SwiftUI, which measures from the top, and `PDFView` is an
    /// ordinary AppKit view measuring from the bottom -- the same flip `selectionChanged`
    /// makes in the other direction.
    func mark(atViewPoint point: CGPoint) -> Mark? {
        guard let view else { return nil }
        let inView = CGPoint(x: point.x, y: view.bounds.height - point.y)
        guard let page = view.page(for: inView, nearest: false) else { return nil }
        let onPage = view.convert(inView, to: page)
        // Last rather than first: marks overlap where a passage was marked twice, and the
        // one drawn on top is the one being pointed at.
        return marks.last { $0.annotation.page === page && $0.annotation.bounds.contains(onPage) }
    }

    /// Where a mark sits in the preview, in the same top-down space as `selectionRect`,
    /// so a bar can be put against it the way one is put against a selection.
    func rect(of mark: Mark) -> CGRect? {
        guard let view, let page = mark.annotation.page else { return nil }
        let box = view.convert(mark.annotation.bounds, from: page)
        return CGRect(x: box.minX, y: view.bounds.height - box.maxY,
                      width: box.width, height: box.height)
    }

    /// Scrolls to a mark, which is what makes it findable: a highlight on a page you are
    /// not looking at is invisible by definition.
    ///
    /// It used to select the text under the mark as well. That selection was built from
    /// the mark's box, which can take in words the mark never covered; it swapped the
    /// mark's bar for the bar that makes a new highlight; and with the highlighter armed
    /// it was a selection like any other, there to be painted over. The mark is drawn on
    /// the page and its row is lit in the list, which is enough to find it by.
    func jump(to mark: Mark) {
        guard let view, let page = mark.annotation.page else { return }
        selectedMark = mark.id
        view.clearSelection()
        view.go(to: PDFDestination(page: page, at: CGPoint(x: 0, y: mark.annotation.bounds.maxY)))
    }

    /// Marks the document dirty and waits out a short pause before writing.
    ///
    /// The mark itself is already on the page, so the reader sees it immediately; what is
    /// deferred is only the trip to disk. Dragging through a paragraph, recolouring it and
    /// typing a note is one write instead of a dozen.
    private func save() {
        unsaved = true
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.persist()
            // Held until the write lands, because that is the moment the file's date stops
            // being this reader's news. Never cleared at all, one mark stopped the page
            // following the file for as long as the paper stayed open.
            await self?.writeTask?.value
            guard !Task.isCancelled else { return }
            self?.saveTask = nil
        }
    }

    /// Writes right now, whatever the pause was waiting for. Called before another
    /// document is attached and when the reader goes away, so nothing is ever lost to the
    /// delay — and so a save can never land on the file that replaced the one it was for.
    func flush() {
        saveTask?.cancel()
        saveTask = nil
        persist()
    }

    /// Serializes on the main actor — the document belongs to the view, and PDFKit will
    /// not have it read from two threads at once — then hands the finished bytes to a
    /// detached task for the part that actually waits on hardware.
    ///
    /// Both the document and its URL are read here, synchronously, rather than inside the
    /// task: by the time a task runs, `attach` may already have pointed this object at a
    /// different file.
    private func persist() {
        guard unsaved, let document = view?.document, let url else { return }
        guard let data = document.dataRepresentation() else {
            lastError = "Could not write the note"
            return
        }
        let sidecar = notesSidecarText(for: url)
        unsaved = false
        let previous = writeTask
        writeTask = Task { [weak self] in
            _ = await previous?.value
            let write = await Annotator.persist(data, to: url, sidecar: sidecar)
            guard let self else { return }
            self.lastError = write.failure
            // Still owed to the disk, so the next mark, a switch of papers or quitting
            // tries again rather than dropping what the failed write was carrying.
            if write.failure != nil { self.unsaved = true }
            if write.failure == nil {
                self.notesSidecarDate = self.sidecarDate(for: url)
                self.writtenDate = write.written
            }
        }
    }

    var notesSidecarIsCurrent: Bool {
        guard Prefs.shared.syncNotesSidecar, let url, let notesSidecarDate else { return false }
        let pdfDate = modificationDate(url) ?? .distantFuture
        return notesSidecarDate >= pdfDate
    }

    /// Refreshes the Markdown companion without rewriting the PDF. A file can become stale
    /// when another app changes the PDF, and waiting for a new annotation gave that state no
    /// way out.
    func syncNotesSidecar() {
        guard let url, let sidecar = notesSidecarText(for: url) else { return }
        let previous = writeTask
        writeTask = Task { [weak self] in
            _ = await previous?.value
            let failure = await Annotator.persistNotesSidecar(sidecar, for: url)
            guard let self else { return }
            self.lastError = failure
            if failure == nil { self.notesSidecarDate = self.sidecarDate(for: url) }
        }
    }

    private func sidecarDate(for url: URL) -> Date? {
        try? notesSidecarURL(for: url).resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate
    }

    private func notesSidecarText(for url: URL) -> String? {
        guard Prefs.shared.syncNotesSidecar else { return nil }
        let title = statedTitle?.isEmpty == false
            ? statedTitle! : url.deletingPathExtension().lastPathComponent
        let scope = HighlightMeaningScope.forDocument(url, id: documentID)
        let exports = marks.map {
            MarkExport(page: $0.page, quoted: $0.quoted, note: $0.note,
                       meaning: Palette.shared.meaning(for: $0.colour, scope: scope),
                       colour: colourHex($0.colour), timestamp: $0.timestamp,
                       author: $0.author, pageLabel: $0.pageLabel)
        }
        return markdownNotes(title: title, source: url.path, marks: exports,
                             details: Prefs.shared.notesDetails, me: Prefs.shared.myNames)
    }

    private func colourHex(_ colour: NSColor) -> String {
        guard let rgb = colour.usingColorSpace(.sRGB) else { return "" }
        return String(format: "#%02X%02X%02X",
                      Int((max(0, min(1, rgb.redComponent)) * 255).rounded()),
                      Int((max(0, min(1, rgb.greenComponent)) * 255).rounded()),
                      Int((max(0, min(1, rgb.blueComponent)) * 255).rounded()))
    }

    private func replace(_ mark: Mark, colour: NSColor? = nil, note: String? = nil,
                         timestamp: Date? = nil) {
        guard let index = marks.firstIndex(where: { $0.id == mark.id }) else { return }
        let current = marks[index]
        marks[index] = Mark(id: current.id, page: current.page, kind: current.kind,
                            quoted: current.quoted, note: note ?? current.note,
                            colour: colour ?? current.colour,
                            timestamp: timestamp ?? current.timestamp,
                            annotation: current.annotation)
    }

    /// Writing through a temporary file means an interrupted save cannot leave a
    /// half-written document where the original was.
    ///
    /// The date the finished file carries comes back with the result, read where the write
    /// happened: a refresh compares it against the file to tell this reader's own save from
    /// another program rewriting the paper underneath it.
    private nonisolated static func persist(
        _ data: Data, to url: URL, sidecar: String?
    ) async -> (failure: String?, written: Date?) {
        await Task.detached(priority: .utility) { () -> (String?, Date?) in
            let temporary = url.deletingLastPathComponent()
                .appendingPathComponent(".papershelf-notes-\(UUID().uuidString).pdf")
            var temporarySidecar: URL?
            func replaceOrMove(_ temporary: URL, at destination: URL) throws {
                if FileManager.default.fileExists(atPath: destination.path) {
                    _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
                } else {
                    try FileManager.default.moveItem(at: temporary, to: destination)
                }
            }
            do {
                try data.write(to: temporary, options: .atomic)
                _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
                if let sidecar {
                    adoptLegacyNotesSidecar(for: url)
                    let destination = notesSidecarURL(for: url)
                    let sidecarFile = destination.deletingLastPathComponent()
                        .appendingPathComponent(".papershelf-notes-\(UUID().uuidString).md")
                    temporarySidecar = sidecarFile
                    try sidecar.write(to: sidecarFile, atomically: true, encoding: .utf8)
                    try replaceOrMove(sidecarFile, at: destination)
                    temporarySidecar = nil
                }
                return (nil, modificationDate(url))
            } catch {
                try? FileManager.default.removeItem(at: temporary)
                if let temporarySidecar { try? FileManager.default.removeItem(at: temporarySidecar) }
                return (error.localizedDescription, nil)
            }
        }.value
    }

    private nonisolated static func persistNotesSidecar(_ text: String, for url: URL) async -> String? {
        await Task.detached(priority: .utility) { () -> String? in
            do {
                adoptLegacyNotesSidecar(for: url)
                try text.write(to: notesSidecarURL(for: url), atomically: true, encoding: .utf8)
                return nil
            } catch {
                return error.localizedDescription
            }
        }.value
    }
}

extension Notification.Name {
    /// This app rewrote a PDF in place, outside the annotator's own saves; the URL is the
    /// object. A view showing it reads it again straight away.
    static let pdfRewritten = Notification.Name("PaperShelf.pdfRewritten")
}
