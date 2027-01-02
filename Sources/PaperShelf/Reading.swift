import SwiftUI
import AppKit
import PDFKit
import UniformTypeIdentifiers
import PaperShelfCore

extension Notification.Name {
    static let noteEditorFocus = Notification.Name("PaperShelf.noteEditorFocus")
    /// A palette command for the notes list in one window: export or copy its notes.
    static let notesCommand = Notification.Name("PaperShelf.notesCommand")
}

/// One highlight or note, in the rail beside the page.
struct MarkRow: View {
    let mark: Annotator.Mark
    /// What a conversation calls it, unique in its document. Nil for a kind of mark the
    /// tools do not list.
    let shortID: String?
    /// Where it stands among the marks listed, as "10/23".
    let position: String
    let isSelected: Bool
    let jump: () -> Void
    let remove: () -> Void
    let save: (String) -> Void
    let recolour: (NSColor) -> Void
    let styles: [HighlightStyle]
    let meaning: String
    let styleMeaning: (HighlightStyle) -> String
    /// Named in the handoff so an answer is about the right document.
    var documentTitle: String = ""
    let dictation: NoteDictation

    /// Owned by the rail, so E there can open the editor on whichever row is selected.
    @Binding var editing: Bool
    @State private var hovering = false
    /// The editor is open on a reply rather than on the note itself.
    @State private var replying = false
    @FocusState private var editorFocused: Bool
    /// Hovered, selected, or being written on: any of the three means the row is the one
    /// being worked on.
    private var showsActions: Bool { hovering || editing || isSelected }
    @State private var text = ""
    private let prefs = Prefs.shared

    /// The page, whose mark it is when someone else's (the reader's own do not repeat
    /// it), and when it was last changed.
    private var footer: String {
        var parts = ["p. \(mark.page)"]
        if !mark.author.isEmpty, !Prefs.shared.myNames.contains(mark.author) {
            parts.append(mark.author)
        }
        // The year only when it is not this one, which is most of the width it took.
        let thisYear = Calendar.current.isDate(mark.timestamp, equalTo: Date(), toGranularity: .year)
        let day = Date.FormatStyle.dateTime.day().month(.abbreviated)
        parts.append(mark.timestamp.formatted(thisYear ? day.hour().minute()
                                              : day.year().hour().minute()))
        return parts.joined(separator: " \u{00B7} ")
    }

    /// The colour it was actually painted with, whatever palette that came from.
    private var colour: Color { Color(nsColor: mark.colour) }

    private var handoffPrompt: String {
        ChatGPTHandoff.prompt(quoted: mark.quoted, note: mark.note, page: mark.page,
                              title: documentTitle)
    }

    var body: some View {
        // Three lines, in the order a person reads them: what this mark means, what the
        // page says, and what you thought about it. The old row led with the quotation
        // and put the meaning underneath in small grey type, which made a column of marks
        // read as a column of unattributed quotations.
        VStack(alignment: .leading, spacing: Space.step) {
            HStack(spacing: Space.step) {
                Menu {
                    ForEach(styles) { style in
                        Button { recolour(style.nsColor) } label: {
                            // See the toolbar's picker: a symbol in a menu item is
                            // repainted, so every choice came out the same colour.
                            Label {
                                Text(styleMeaning(style))
                            } icon: {
                                swatchImage(style.nsColor, size: 12)
                            }
                        }
                    }
                } label: {
                    // A drawn swatch: see `swatchImage`. A shape here is not drawn and a
                    // symbol here is repainted, so a column of marks came out colourless.
                    swatchImage(mark.colour, size: 13)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .tip("What this colour means. Pick another to repaint the mark.")

                Text(meaning)
                    .font(Face.headline)
                    // A mark no highlighter names, from another app usually, reads as a
                    // note in purple rather than passing for one of the reader's own.
                    .foregroundStyle(meaning == unlabelledMarkMeaning ? Color.purple : .primary)
                    .lineLimit(1)

                Text("(\(position))")
                    .font(Face.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()

                Spacer(minLength: Space.snug)

                if let shortID {
                    Text("#\(shortID)")
                        .font(Face.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .tip("Name this mark in a conversation by its id")
                        .accessibilityLabel("Mark id \(shortID)")
                }
            }

            if !mark.quoted.isEmpty {
                // Set as the page sets it, in quotation marks, on its own highlight. A
                // passage lifted out of a document should still look like the document.
                Text("\u{201C}\(mark.quoted)\u{201D}")
                    .font(Face.page)
                    .lineLimit(8)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Space.step)
                    .padding(.vertical, Space.step)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(colour.opacity(0.42), in: RoundedRectangle(cornerRadius: Metric.card))
            }

            if !mark.note.isEmpty && (!editing || replying) {
                let thread = noteThread(mark.note)
                if !thread.note.isEmpty {
                    Text(thread.note)
                        .font(Face.body)
                        .foregroundStyle(.primary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(thread.replies.enumerated()), id: \.offset) { _, reply in
                    VStack(alignment: .leading, spacing: Space.hair) {
                        Text(reply.author.isEmpty ? reply.date : "\(reply.author) \u{00B7} \(reply.date)")
                            .font(Face.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(reply.text)
                            .font(Face.body)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, Space.step)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(Color.secondary.opacity(0.35)).frame(width: 2)
                    }
                }
            }

            // Where and when, on one quiet line under the note. Stacked at the top right
            // they made the heading three lines tall, wrapped the date, and sat under the
            // row's buttons, which covered the author and the page whenever they showed.
            // The row's buttons end this line rather than float over the heading, where
            // they covered the mark's place in the list whenever they showed. They take
            // room only on the row being worked on: held on every row, they cut every
            // date short to make space for buttons nobody could see.
            HStack(spacing: Space.step) {
                Text(footer)
                    .font(Face.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                if showsActions {
                    HStack(spacing: Space.hair) { rowActions }.fixedSize()
                }
            }

            if editing {
                if replying {
                    Text("Reply").font(Face.caption).foregroundStyle(.secondary)
                }
                // A TextEditor sized by a hidden copy of the note, not a vertical TextField:
                // in a List row the field stayed one line tall, so a note longer than a line
                // was cut off at the right edge while it was being edited.
                ZStack(alignment: .topLeading) {
                    Text(text + "\n")
                        .font(Face.body)
                        .lineSpacing(3)
                        .padding(.horizontal, Space.tight + 1)
                        .padding(.vertical, Space.tight)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                    TextEditor(text: $text)
                        .font(Face.body)
                        .lineSpacing(3)
                        .scrollContentBackground(.hidden)
                        .padding(.vertical, Space.tight)
                        .focused($editorFocused)
                        // Return keeps the note; with Shift it is a new line in it.
                        .onKeyPress(.return, phases: .down) { press in
                            guard !press.modifiers.contains(.shift), !dictationBusy else { return .ignored }
                            commit()
                            return .handled
                        }
                }
                .frame(minHeight: 44, maxHeight: 260)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: Metric.card))
                .overlay(RoundedRectangle(cornerRadius: Metric.card).stroke(Color(nsColor: .separatorColor)))
                HStack {
                    Button(replying ? "Reply" : "Save", action: commit)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(dictationBusy)
                        .tip(replying ? "Add this reply under the note (\u{21A9}). \u{21E7}\u{21A9} starts a new line."
                             : "Keep this note (\u{21A9}). \u{21E7}\u{21A9} starts a new line.")
                    Button("Cancel") { editing = false }.controlSize(.small)
                    DictationButton(dictation: dictation, text: $text) { editorFocused = true }
                        .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, Space.roomy)
        .padding(.vertical, Space.step)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Edge to edge rather than a rounded card inset from the panel: the marks are a
        // list, and a selected row in a list is a band, not a floating tile.
        .background(isSelected ? Color.accentColor.opacity(0.09) : .clear)
        .contentShape(Rectangle())
        .accessibilityAction(named: mark.note.isEmpty ? "Add a note" : "Edit the note") {
            editing = true
        }
        .accessibilityAction(named: "Reply to the note", startReply)
        .accessibilityAction(named: "Delete the mark", remove)
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { editing = true }
        .onTapGesture(perform: jump)
        .contextMenu { contextActions }
        // Opened from the pencil or from E in the rail, the editor starts on the note as
        // it stands and takes the keys, so typing begins without a click.
        .onChange(of: editing, initial: true) { _, isEditing in
            guard isEditing else {
                replying = false
                dictation.cancel()
                return
            }
            text = replying ? "" : mark.note
            DispatchQueue.main.async { editorFocused = true }
        }
    }

    private var dictationBusy: Bool { dictation.isRecording || dictation.isTranscribing }

    private func commit() {
        if replying {
            let reply = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !reply.isEmpty {
                save(appendingReply(reply, by: prefs.signature, at: Date(), to: mark.note))
            }
        } else {
            save(text)
        }
        editing = false
    }

    private func startReply() {
        replying = true
        if editing { text = "" } else { editing = true }
    }

    @ViewBuilder
    private var contextActions: some View {
        if !mark.note.isEmpty {
            Button("Copy note") { copyToPasteboard(mark.note) }
        }
        if !mark.quoted.isEmpty {
            Button("Copy passage") { copyToPasteboard(mark.quoted) }
        }
        if let shortID {
            Button("Copy id #\(shortID)") { copyToPasteboard("#" + shortID) }
        }
        Divider()
        Button(mark.note.isEmpty ? "Add a note" : "Edit note") { editing = true }
        if !mark.note.isEmpty {
            Button("Reply", action: startReply)
        }
        if ChatGPTHandoff.isInstalled, !mark.quoted.isEmpty || !mark.note.isEmpty {
            if prefs.offerChatGPT {
                Button("Open in ChatGPT") { ChatGPTHandoff.open(handoffPrompt) }
            }
            if prefs.offerChatGPTCopy {
                Button("Copy for ChatGPT") { ChatGPTHandoff.copy(handoffPrompt) }
            }
        }
        Divider()
        Button("Delete mark", role: .destructive, action: remove)
    }

    /// Edit, delete and the handoff, on the row being worked on only. Three icons on every
    /// mark turned a column of quotations into a column of buttons, and none of them needs
    /// to be seen until you are looking at the mark they belong to. VoiceOver reaches edit
    /// and delete on every row through the row's own actions.
    ///
    /// Shown while the row is selected as well as while it is hovered. Clicking a mark
    /// selects it and jumps the page to it, which is exactly the moment somebody wants to
    /// recolour it or write on it, and until now that took moving the pointer back to a
    /// row they had already chosen.
    @ViewBuilder
    private var rowActions: some View {
        AskReadingAssistant { handoffPrompt }
            .buttonStyle(.borderless)
        if ChatGPTHandoff.isInstalled, prefs.offerChatGPT || prefs.offerChatGPTCopy,
           !mark.quoted.isEmpty || !mark.note.isEmpty {
            Menu {
                if prefs.offerChatGPT {
                    Button("Open in ChatGPT") { ChatGPTHandoff.open(handoffPrompt) }
                }
                if prefs.offerChatGPTCopy {
                    Button("Copy for ChatGPT") { ChatGPTHandoff.copy(handoffPrompt) }
                }
            } label: {
                Image(systemName: "bubble.left.and.text.bubble.right")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Send the mark on page \(mark.page) to ChatGPT")
            .tip("Send this passage to ChatGPT. Open starts a new conversation; "
                 + "copy is for one you already have going.")
        }
        if !mark.note.isEmpty {
            Button(action: startReply) {
                Image(systemName: "arrowshape.turn.up.left")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .tip("Reply to this note")
            .accessibilityLabel("Reply to the note on page \(mark.page)")
        }
        Button {
            editing.toggle()
        } label: {
            Image(systemName: "square.and.pencil")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .tip(mark.note.isEmpty ? "Add a note here" : "Edit this note")
        .accessibilityLabel(mark.note.isEmpty
                             ? "Add a note to the mark on page \(mark.page)"
                             : "Edit the note on the mark on page \(mark.page)")
        Button(action: remove) { Image(systemName: "trash") }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .tip("Remove this mark from the file")
            .accessibilityLabel("Delete the mark on page \(mark.page)")
    }
}

/// The marks beside the page. A window-level pane like the sidebar, not part of the
/// inspector: nesting it inside a column that is already width-constrained made the two
/// of them overflow the frame and draw over the browser.
struct NotesRail: View {
    var annotator: Annotator
    var palette: Palette
    private let prefs = Prefs.shared
    @Binding var addingNote: Bool
    @Binding var noteText: String
    let lastColour: NSColor
    let title: String
    let source: String
    let close: () -> Void
    var isWritingNote: Binding<Bool>? = nil
    /// Opening this document at a page, for a mark on a document the reader does not have
    /// open. Nil where there is nothing to open onto.
    var openAtPage: ((Int) -> Void)?
    /// Its own bar, with the count, the export menu and the way out. Off when it sits in
    /// the inspector, which already has one of those and does not need two.
    var showsHeader: Bool = true
    /// Projects are optional because the standalone reader is not attached to the shelf.
    var projectScopes: [HighlightMeaningScope] = []
    /// The library identity keeps a paper override attached when its filename changes.
    var documentID: String? = nil
    /// Only memberships of this paper participate in automatic project precedence. The
    /// separate `projectScopes` list remains available for the explicit scope picker.
    var effectiveProjectScopes: [HighlightMeaningScope] = []

    /// Whether the document this panel is about is the one the reader has open.
    ///
    /// Marks are read off the live `PDFView`, and the annotator holds whichever document
    /// was opened last. The panel never checked that it was the same one, so selecting a
    /// paper on the shelf left the previous paper's highlights listed underneath it --
    /// nine passages about linearisability shown as though they had been marked on a
    /// document that has never been opened. Wrong is worse than empty.
    private var documentIsOpen: Bool {
        guard let open = annotator.url, !source.isEmpty else { return false }
        return open.resolvingSymlinksInPath().path
            == URL(fileURLWithPath: source).resolvingSymlinksInPath().path
    }

    /// The marks to show, from whichever annotator holds this document.
    private var marks: [Annotator.Mark] { live.marks }

    private var notesSidecar: URL? {
        guard !source.isEmpty else { return nil }
        return notesSidecarURL(for: URL(fileURLWithPath: source))
    }

    /// The document that is selected but not open, read into an annotator of its own.
    ///
    /// Not a second kind of mark with a second kind of row. Highlights live in the PDF, so
    /// the panel needs the file loaded either way; loading it into an `Annotator` bound to
    /// a `PDFView` nothing shows means the rows, the colour menu, the note editor, the
    /// delete and the handoff are the same component here as they are beside the page.
    @State private var shadow = Annotator()
    @State private var shadowView = PDFView()
    @State private var readingFile = false
    /// Export or Copy asked for before this paper's marks were in, carried out once they are.
    @State private var pendingNotesCommand: Command?

    /// Whichever annotator holds the document the panel is about: the reader's when it has
    /// this document open, the shadow one when the shelf merely has it selected.
    private var live: Annotator { documentIsOpen ? annotator : shadow }

    /// What is on this document, counted the two ways a reader counts it: passages picked
    /// out, and passages written about.
    private var tally: String {
        if !documentIsOpen && readingFile { return "Reading the file" }
        let highlights = marks.count
        guard highlights > 0 else {
            return documentIsOpen ? "No marks yet" : "No marks in this document"
        }
        let counted = count(highlights, marks.filter { !$0.note.isEmpty }.count)
        return documentIsOpen ? counted : counted + " · read from the file"
    }

    private func count(_ highlights: Int, _ notes: Int) -> String {
        "\(counted(highlights, "highlight")) · "
            + counted(notes, "note")
    }

    /// Loads the selected document into the shadow annotator, so its marks are the same
    /// marks the reader would show, in the same rows, with the same things you can do to
    /// them.
    ///
    /// The file is parsed off the main thread, which is where a two hundred page thesis
    /// costs a tenth of a second, and handed to a `PDFView` that is never added to a
    /// window: `Annotator` works through a view, and a view with no superview is a cheaper
    /// thing to give it than a second implementation of everything it does.
    private func loadSelectedDocument() async {
        guard !documentIsOpen, !source.isEmpty else { return }
        let url = URL(fileURLWithPath: source)
        guard shadow.url?.resolvingSymlinksInPath() != url.resolvingSymlinksInPath() else { return }
        readingFile = true
        defer { readingFile = false }
        let passwords = Prefs.shared.pdfPasswords
        let document = await Task.detached { () -> PDFDocument? in
            guard let document = PDFDocument(url: url) else { return nil }
            if document.isLocked {
                for password in passwords where document.unlock(withPassword: password) { break }
                guard !document.isLocked else { return nil }
            }
            return document
        }.value
        guard !Task.isCancelled, let document else { return }
        shadowView.document = document
        shadow.attach(shadowView, url: url)
        if let documentID { shadow.setDocumentID(documentID) }
    }

    /// The meanings actually on this document, so the filter offers what is there rather
    /// than the whole palette.
    private var meaningsPresent: [String] {
        var seen: [String] = []
        // Worked out once: the scopes resolve the paper's path, and asked per mark that
        // was a trip to the filesystem for every mark on every pass.
        let scopes = effectiveMeaningScopes
        for mark in marks {
            let meaning = palette.meaning(for: mark.colour, scopes: scopes)
            if !seen.contains(meaning) { seen.append(meaning) }
        }
        return seen
    }

    /// Narrowed by meaning and by the search text, which looks in the quoted passage and
    /// the note alike, ignoring case and accents the way Finder does.
    private var shownMarks: [Annotator.Mark] {
        let query = search.trimmingCharacters(in: .whitespaces)
        let scopes = filter == nil ? [] : effectiveMeaningScopes
        return marks.filter {
            (filter == nil
             || palette.meaning(for: $0.colour, scopes: scopes) == filter)
            && (query.isEmpty
                || $0.quoted.localizedStandardContains(query)
                || $0.note.localizedStandardContains(query))
        }
    }

    private var defaultMeaningScope: HighlightMeaningScope? {
        guard !source.isEmpty else { return nil }
        return .forDocument(URL(fileURLWithPath: source), id: documentID)
    }

    private var folderMeaningScope: HighlightMeaningScope? {
        guard !source.isEmpty else { return nil }
        return .forFolder(URL(fileURLWithPath: source).deletingLastPathComponent())
    }

    private var currentMeaningScope: HighlightMeaningScope? {
        activeMeaningScope ?? defaultMeaningScope
    }

    private var effectiveMeaningScopes: [HighlightMeaningScope] {
        if let activeMeaningScope { return [activeMeaningScope] }
        return ([defaultMeaningScope, folderMeaningScope].compactMap { $0 }
                + effectiveProjectScopes + [.library])
    }

    private var availableMeaningScopes: [HighlightMeaningScope] {
        var scopes: [HighlightMeaningScope] = []
        if let defaultMeaningScope { scopes.append(defaultMeaningScope) }
        if let folderMeaningScope { scopes.append(folderMeaningScope) }
        scopes.append(contentsOf: projectScopes)
        scopes.append(.library)
        return scopes
    }

    var body: some View {
        panel
            .task(id: source) { await loadSelectedDocument() }
            .task(id: documentIsOpen) { await loadSelectedDocument() }
            // Whatever the shadow document still owes the disk it owes now, rather than
            // whenever the panel happens to be torn down.
            .onDisappear { shadow.flush(); dictation.cancel(); grammarTask?.cancel() }
            .onChange(of: source) { _, _ in
                activeMeaningScope = nil
                search = ""
                grammarTask?.cancel()
                grammarStatus = nil
            }
            .sheet(item: $editingMeaningScope) { scope in
                HighlightMeaningEditor(palette: palette, scope: scope)
            }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsHeader {
                HStack {
                    Text("Notes").font(Face.headline)
                    Spacer()
                    Button(action: close) { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .tip("Hide the notes", command: .toggleNotes)
                }
                .paneBar()
            }

            summaryBar
            if !marks.isEmpty {
                TextField("Search notes and highlights", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .onKeyPress(.escape) {
                        guard !search.isEmpty else { return .ignored }
                        search = ""
                        return .handled
                    }
                    .padding(.horizontal, Space.roomy)
                    .padding(.bottom, Space.step)
            }
            Divider()

            // A `List`, not a `ScrollView` of a `LazyVStack`: a scroll proxy cannot reach
            // a lazy row that has not been built yet, so asking it to follow the page did
            // nothing for every mark below the fold -- which is all the ones worth
            // scrolling to.
            ScrollViewReader { notes in
                List {
                    if !marks.isEmpty && shownMarks.isEmpty && !addingNote {
                        Text("No marks match.")
                            .font(Face.body)
                            .foregroundStyle(.secondary)
                            .padding(Space.roomy)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                    if marks.isEmpty && !addingNote {
                        Text(documentIsOpen
                             ? "Select text on the page to highlight it or attach a note."
                             : (readingFile ? "Reading the file."
                                : "Nothing is marked in this document yet."))
                            .font(Face.body)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(Space.roomy)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }

                    // The note being written sits where its passage is listed, under the
                    // mark it is about or where the new highlight will land, so it opens
                    // beside the marks the list is showing rather than above all of them.
                    // Filtered once rather than once per row: each row says where it stands
                    // in the list, and asking the filter for that per row was quadratic.
                    let shown = Array(shownMarks.enumerated())
                    ForEach(shown.prefix(composerSlot), id: \.element.id) { index, mark in
                        row(for: mark, position: "\(index + 1)/\(shown.count)")
                    }
                    if addingNote { noteComposer.id(Self.composerID) }
                    ForEach(shown.dropFirst(composerSlot), id: \.element.id) { index, mark in
                        row(for: mark, position: "\(index + 1)/\(shown.count)")
                    }

                    if let problem = live.lastError {
                        Label(problem, systemImage: "exclamationmark.triangle.fill")
                            .font(Face.caption)
                            .foregroundStyle(Ink.red)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(Space.roomy)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .focused($listFocused)
                // The list follows the page. Marks are in page order, so the one to bring
                // up is the first that is not behind you; past the last mark the list
                // stays at the end rather than springing back to the top.
                //
                // Once the page settles, not on every page it passes: scrolling a long
                // paper started an animation per page, each cutting the last one off, and
                // the list stuttered behind the page. And not away from a mark somebody
                // chose while it is still in view: a jump lands its mark low on a page
                // often enough for the next page to count as current, and the list used
                // to follow that page off the row that had just been clicked.
                .task(id: annotator.page) {
                    try? await Task.sleep(for: .milliseconds(200))
                    guard !Task.isCancelled, !addingNote else { return }
                    let page = annotator.page
                    if let chosen = shownMarks.first(where: { $0.id == annotator.selectedMark }),
                       abs(chosen.page - page) <= 1 { return }
                    let target = shownMarks.first { $0.page >= page } ?? shownMarks.last
                    guard let target else { return }
                    withAnimation(.easeOut(duration: 0.18)) {
                        notes.scrollTo(target.id, anchor: .top)
                    }
                }
                // Jumping to a mark from anywhere else -- the page, the palette -- brings
                // it up here too, so the list and the page never disagree about which
                // mark is being looked at. Initially as well: clicking a highlight with
                // the notes shut opens them on that click, and the list has to start on
                // the mark rather than at the top. A turn later, so its rows exist.
                .onChange(of: addingNote, initial: true) { _, isAdding in
                    guard isAdding else { return }
                    placeComposer()
                    DispatchQueue.main.async {
                        withAnimation(.easeOut(duration: 0.18)) {
                            notes.scrollTo(Self.composerID, anchor: .center)
                        }
                    }
                }
                .onChange(of: live.selectedMark, initial: true) { _, mark in
                    guard let mark, !addingNote else { return }
                    DispatchQueue.main.async {
                        withAnimation(.easeOut(duration: 0.18)) {
                            notes.scrollTo(mark, anchor: .center)
                        }
                    }
                }
            }

            if !marks.isEmpty {
                Divider()
                exportBar
            }
        }
        .background(.background.secondary)
        .background { WindowReader { railWindow.window = $0 }.frame(width: 0, height: 0) }
        .onReceive(NotificationCenter.default.publisher(for: .notesCommand)) { note in
            guard let window = railWindow.window, note.object as? NSWindow === window,
                  let paper = note.userInfo?["paper"] as? String, isAbout(paper),
                  let command = (note.userInfo?["command"] as? String).flatMap(Command.init(rawValue:))
            else { return }
            if command == .deleteMark {
                if let id = live.selectedMark, let mark = marks.first(where: { $0.id == id }) {
                    live.remove(mark)
                }
                return
            }
            pendingNotesCommand = command
            runPendingNotesCommand()
        }
        // A paper selected but not open is still being read when the request arrives.
        .onChange(of: marks.count) { _, _ in runPendingNotesCommand() }
        .onChange(of: readingFile) { _, _ in runPendingNotesCommand() }
        .onChange(of: source) { _, _ in pendingNotesCommand = nil }
        .onAppear {
            palette.reloadSharedProfile()
            focusNoteInputIfNeeded()
            keyMonitor.handle = handleRailKey
            keyMonitor.install()
        }
        // The handler is this view as it stands, so it is replaced whenever the paper
        // changes. Kept from the first appearance, D in the library's inspector acted on
        // the marks of whichever paper had been selected first.
        .onChange(of: source) { _, _ in keyMonitor.handle = handleRailKey }
        .onChange(of: documentIsOpen) { _, _ in keyMonitor.handle = handleRailKey }
        .onChange(of: addingNote) { _, isAdding in
            noteInputFocused = false
            if isAdding { focusNoteInputIfNeeded() }
            else { publishKeyOwnership() }
        }
        .onChange(of: listFocused) { _, _ in publishKeyOwnership() }
        .onChange(of: editingMark) { _, editing in
            publishKeyOwnership()
            // Back to the list once the note is kept or dropped, so J and K carry on.
            if editing == nil { listFocused = true }
        }
        .onDisappear {
            keyMonitor.remove()
            publishNoteEditorFocus(false)
        }
        .confirmationDialog("Remove every mark from this document?",
                            isPresented: $clearing) {
            Button("Remove \(marks.count) marks", role: .destructive) {
                annotator.removeAll()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This writes the document without them. It cannot be undone.")
        }
    }

    private static let composerID = "note-composer"

    /// How many listed marks come before the note being written: those above the passage
    /// it is about. Fixed when the editor opens, so a click that clears the selection
    /// does not throw the half-written note back to the top of the list.
    @State private var composerSlot = 0

    private func placeComposer() {
        composerSlot = Self.composerSlot(in: shownMarks, selection: annotator.selectionStart,
                                         selectedMark: annotator.selectedMark)
    }

    /// A selection goes before the first mark below its first line, which is where its
    /// highlight is filed; a note on a mark goes under that mark. Saving prefers the
    /// selection, so placing does too.
    static func composerSlot(in marks: [Annotator.Mark], selection: (page: Int, top: CGFloat)?,
                             selectedMark: UUID?) -> Int {
        if let selection {
            return marks.firstIndex {
                $0.page > selection.page
                    || ($0.page == selection.page && $0.annotation.bounds.maxY < selection.top - 1)
            } ?? marks.count
        }
        if let selectedMark, let index = marks.firstIndex(where: { $0.id == selectedMark }) {
            return index + 1
        }
        return 0
    }

    private func row(for mark: Annotator.Mark, position: String) -> some View {
        let scopes = effectiveMeaningScopes
        return MarkRow(
            mark: mark,
            shortID: live.shortIDs[ObjectIdentifier(mark.annotation)],
            position: position,
            isSelected: live.selectedMark == mark.id,
            jump: {
                // A click on a mark hands the list the keys, the way a click on the page
                // hands them to the page.
                listFocused = true
                if documentIsOpen { annotator.jump(to: mark) }
                else { openAtPage?(mark.page) }
            },
            remove: { live.remove(mark) },
            save: { live.setNote($0, on: mark) },
            recolour: { live.setColour($0, on: mark) },
            styles: palette.styles(for: scopes),
            meaning: palette.meaning(for: mark.colour, scopes: scopes),
            styleMeaning: { palette.meaning(for: $0, scopes: scopes) },
            documentTitle: title,
            dictation: dictation,
            editing: Binding(get: { editingMark == mark.id },
                             set: { editingMark = $0 ? mark.id : nil })
        )
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
    }

    private var noteComposer: some View {
        VStack(alignment: .leading, spacing: Space.snug) {
            Text("Note on the selection")
                .font(Face.caption).foregroundStyle(.secondary)
            TextField("What is worth remembering", text: $noteText, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...5)
                .focused($noteInputFocused)
                .onChange(of: noteInputFocused) { _, _ in publishKeyOwnership() }
                // Return keeps the note, as it does in a note being edited.
                .onKeyPress(.return, phases: .down) { press in
                    guard !press.modifiers.contains(.shift) else { return .ignored }
                    saveComposedNote()
                    return .handled
                }
            HStack {
                DictationButton(dictation: dictation, text: $noteText) { noteInputFocused = true }
            }
            HStack {
                Button("Save", action: saveComposedNote)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSaveComposedNote)
                    .tip("Keep this note (\u{21A9})")
                Button("Cancel") { dictation.cancel(); noteText = ""; addingNote = false }
            }
        }
        .padding(Space.roomy)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
    }

    private var canSaveComposedNote: Bool {
        !noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !dictation.isRecording && !dictation.isTranscribing
    }

    private func saveComposedNote() {
        guard canSaveComposedNote else { return }
        if annotator.hasSelection {
            annotator.highlightSelection(colour: lastColour, note: noteText)
        } else if let id = annotator.selectedMark,
                  let mark = marks.first(where: { $0.id == id }) {
            annotator.setNote(noteText, on: mark)
        }
        noteText = ""
        addingNote = false
    }

    private func focusNoteInputIfNeeded() {
        guard addingNote else { return }
        DispatchQueue.main.async { noteInputFocused = true }
    }

    /// The window's own keys stand back while anything here has them: the note being
    /// written, a note being edited, or the list itself. Otherwise D in the list would
    /// reach the library, where D moves the PDF to the Trash.
    private func publishKeyOwnership() {
        publishNoteEditorFocus(noteInputFocused || listFocused || editingMark != nil)
    }

    /// The list's own keys, the way H, J, K and L move the page: J and K step through the
    /// marks listed, H and L to the previous and next page that has one, E opens the note,
    /// D removes the mark and R repaints it with the next highlighter.
    private func handleRailKey(_ event: NSEvent) -> Bool {
        guard listFocused, editingMark == nil, !addingNote,
              let window = railWindow.window, event.window === window,
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
              let key = event.charactersIgnoringModifiers?.lowercased(),
              let move = RailMove(rawValue: key) else { return false }
        let shown = shownMarks
        let index = shown.firstIndex { $0.id == live.selectedMark }
        switch move {
        case .down, .up, .previousPage, .nextPage:
            if let target = Self.railTarget(pages: shown.map(\.page), selected: index,
                                            currentPage: live.page, move: move) {
                live.jump(to: shown[target])
            }
        case .edit:
            if let index { editingMark = shown[index].id }
        case .delete:
            guard let index else { break }
            // The one below takes its place, or the one above at the end of the list, so
            // D pressed again keeps clearing without a trip back to the mouse.
            let next = shown.indices.contains(index + 1) ? shown[index + 1]
                : (index > 0 ? shown[index - 1] : nil)
            live.remove(shown[index])
            if let next, let still = live.marks.first(where: { $0.id == next.id }) {
                live.jump(to: still)
            }
        case .recolour:
            guard let index else { break }
            let styles = palette.styles(for: effectiveMeaningScopes)
            guard !styles.isEmpty else { break }
            let current = palette.nearest(to: shown[index].colour)
            let at = styles.firstIndex { $0.id == current?.id }
            live.setColour(styles[((at ?? -1) + 1) % styles.count].nsColor, on: shown[index])
        }
        return true
    }

    /// Which listed mark a step lands on. With nothing selected, J and K start from the
    /// page being read rather than from the top of the list. Nil leaves the selection
    /// where it is: the list does not wrap.
    static func railTarget(pages: [Int], selected: Int?, currentPage: Int,
                           move: RailMove) -> Int? {
        guard !pages.isEmpty else { return nil }
        let page = selected.map { pages[$0] } ?? currentPage
        switch move {
        case .down:
            if let selected { return selected + 1 < pages.count ? selected + 1 : nil }
            return pages.firstIndex { $0 >= page } ?? pages.count - 1
        case .up:
            if let selected { return selected > 0 ? selected - 1 : nil }
            return pages.lastIndex { $0 <= page } ?? 0
        case .nextPage:
            return pages.firstIndex { $0 > page }
        case .previousPage:
            guard let earlier = pages.last(where: { $0 < page }) else { return nil }
            return pages.firstIndex(of: earlier)
        default:
            return nil
        }
    }

    private func publishNoteEditorFocus(_ focused: Bool) {
        isWritingNote?.wrappedValue = focused
        NotificationCenter.default.post(name: .noteEditorFocus, object: source,
                                        userInfo: ["focused": focused])
    }

    /// What the document holds, and the one control that changes what is listed.
    private var summaryBar: some View {
        HStack(spacing: Space.step) {
            Text(grammarStatus ?? filter ?? tally)
                .font(Face.control)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: Space.tight)
            if prefs.aiEnabled, grammarTask != nil || marks.contains(where: { !$0.note.isEmpty }) {
                Button {
                    if let grammarTask {
                        grammarTask.cancel()
                    } else {
                        confirmingGrammar = true
                    }
                } label: {
                    Image(systemName: grammarTask == nil ? "text.badge.checkmark" : "stop.circle")
                }
                .buttonStyle(.borderless)
                .fixedSize()
                .accessibilityLabel(grammarTask == nil ? "Fix the grammar of every note" : "Stop fixing grammar")
                .tip(grammarTask == nil ? "Fix the spelling and grammar of every note in this document"
                     : "Stop. Notes already corrected stay corrected.")
                .confirmationDialog("Fix the grammar of every note in this document?",
                                    isPresented: $confirmingGrammar) {
                    Button("Fix \(counted(marks.filter { !$0.note.isEmpty }.count, "note"))", action: fixGrammar)
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Each note is sent to \(prefs.aiModel) at \(prefs.aiBaseURL) and the corrected "
                         + "text is written into the PDF. Undo takes the corrections back one note at a time.")
                }
            }
            Menu {
                Button("All marks") { filter = nil }
                if !meaningsPresent.isEmpty { Divider() }
                ForEach(meaningsPresent, id: \.self) { meaning in
                    Button(meaning) { filter = meaning }
                }
            } label: {
                Image(systemName: filter == nil
                      ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .foregroundStyle(filter == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.accentColor))
            .tip("Show only one kind of mark")

            Menu {
                ForEach(availableMeaningScopes) { scope in
                    Button {
                        activeMeaningScope = scope == defaultMeaningScope ? nil : scope
                    } label: {
                        HStack {
                            if scope == currentMeaningScope {
                                Image(systemName: "checkmark")
                            }
                            Text(scope.label)
                        }
                    }
                }
            } label: {
                Image(systemName: "textformat")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .tip("Choose the highlight meanings for this view")

            Button { editingMeaningScope = currentMeaningScope ?? .library } label: {
                Image(systemName: "pencil")
            }
            .buttonStyle(.borderless)
            .fixedSize()
            .tip("Customize the highlight meanings for this scope")
        }
        .padding(.horizontal, Space.roomy)
        .padding(.vertical, Space.step)
        .frame(maxWidth: .infinity)
    }

    /// What leaves the app with these notes, and in what shape. The format is stated
    /// rather than chosen: there is one, and a menu of one is a menu that lies.
    private var exportBar: some View {
        VStack(alignment: .leading, spacing: Space.step) {
            HStack(spacing: Space.step) {
                AskReadingAssistant { chatGPTNotesPrompt }
                    .disabled(marks.isEmpty)
                    .fixedSize()
                Menu {
                    Button("Export as Markdown", systemImage: "square.and.arrow.up", action: exportNotes)
                    Button("Copy all notes", systemImage: "doc.on.doc", action: copyNotes)
                    if ChatGPTHandoff.isInstalled, prefs.offerChatGPT || prefs.offerChatGPTCopy {
                        Divider()
                        if prefs.offerChatGPT {
                            Button("Open all notes in ChatGPT") { ChatGPTHandoff.open(chatGPTNotesPrompt) }
                        }
                        if prefs.offerChatGPTCopy {
                            Button("Copy all notes for ChatGPT") { ChatGPTHandoff.copy(chatGPTNotesPrompt) }
                        }
                    }
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .fixedSize()
                .help("Export or share this document's highlights and notes")
                Spacer(minLength: 0)
                Menu {
                    Button("Open notes file") {
                        if let notesSidecar { NSWorkspace.shared.open(notesSidecar) }
                    }
                    .disabled(notesSidecar.map { FileManager.default.fileExists(atPath: $0.path) } != true)
                    if prefs.syncNotesSidecar {
                        Button("Sync notes file") { live.syncNotesSidecar() }
                    }
                    if documentIsOpen {
                        Divider()
                        Button("Remove all marks…", role: .destructive) { clearing = true }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").frame(width: 24, height: 24)
                }
                .menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel("More notes actions")
                .help("Notes file and mark management")
            }

            HStack(spacing: Space.step) {
                Label(prefs.syncNotesSidecar
                      ? (live.notesSidecarIsCurrent ? "Notes file synced"
                         : "Notes file out of date")
                      : "Notes file sync off",
                      systemImage: prefs.syncNotesSidecar && live.notesSidecarIsCurrent
                      ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath")
                    .foregroundStyle(prefs.syncNotesSidecar && live.notesSidecarIsCurrent
                                     ? Color.green : .secondary)
                    .font(Face.caption).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if prefs.syncNotesSidecar, !live.notesSidecarIsCurrent {
                    Button("Sync") { live.syncNotesSidecar() }
                        .fixedSize()
                        .tip("Write the current highlights and notes beside this PDF")
                }
            }
        }
        .controlSize(.small)
        .padding(.horizontal, Space.roomy)
        .padding(.vertical, Space.step)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    @State private var clearing = false
    @State private var confirmingGrammar = false
    @State private var grammarTask: Task<Void, Never>?
    /// How the correction is going or how it ended, shown where the tally is.
    @State private var grammarStatus: String?

    /// Sends each note to the configured provider and keeps what comes back, one note at a
    /// time so a failure or a stop leaves the rest exactly as written.
    private func fixGrammar() {
        let target = live
        let notes = target.marks.filter { !$0.note.isEmpty }.map { (id: $0.id, note: $0.note) }
        let client = AIClient(baseURL: prefs.aiBaseURL, model: prefs.aiModel,
                              apiKey: resolvedKey(useEnvironment: prefs.aiUseEnvironment))
        grammarTask = Task {
            var changed = 0
            var failure: String?
            for (index, entry) in notes.enumerated() {
                grammarStatus = "Checking grammar \(index + 1)/\(notes.count)"
                do {
                    let reply = try await client.ask(system: noteGrammarInstruction, user: entry.note,
                                                     feature: .readingAssistant)
                    guard !Task.isCancelled else { break }
                    // The note as it stands now: one edited while its correction was on the
                    // way keeps what the reader wrote.
                    if let mark = target.marks.first(where: { $0.id == entry.id }), mark.note == entry.note,
                       let corrected = acceptedCorrection(of: entry.note, corrected: reply) {
                        target.setNote(corrected, on: mark)
                        changed += 1
                    }
                } catch {
                    if !Task.isCancelled { failure = error.localizedDescription }
                    break
                }
            }
            let outcome = changed == 0 ? "No notes changed" : "\(counted(changed, "note")) corrected"
            grammarStatus = failure.map { "\(outcome). Stopped: \($0)" } ?? outcome
            grammarTask = nil
        }
    }
    /// Which meaning the list is narrowed to, or nil for all of them.
    @State private var filter: String?
    /// Text the listed marks must contain, in the passage or the note.
    @State private var search = ""
    @FocusState private var noteInputFocused: Bool
    @State private var activeMeaningScope: HighlightMeaningScope?
    @State private var editingMeaningScope: HighlightMeaningScope?
    @State private var dictation = NoteDictation()
    /// Whether the list of marks has the keys: H, J, K, L, E, D and R act on it then.
    @FocusState private var listFocused: Bool
    /// The mark whose note is open for editing, if any.
    @State private var editingMark: UUID?
    @State private var railWindow = PaneWindow()
    @State private var keyMonitor = RailKeyMonitor()

    /// Reading notes as Markdown: the quotations, what was written about them, and where
    /// they are, which is the shape those notes take anywhere else they are pasted.
    private var notesMarkdown: String {
        let exported = marks.map {
            MarkExport(page: $0.page, quoted: $0.quoted, note: $0.note,
                       meaning: palette.meaning(for: $0.colour, scopes: effectiveMeaningScopes),
                       timestamp: $0.timestamp, author: $0.author, pageLabel: $0.pageLabel)
        }
        return markdownNotes(title: (title as NSString).deletingPathExtension,
                             source: source, marks: exported, details: prefs.notesDetails,
                             me: prefs.myNames)
    }

    /// Straight to a save panel, and the file is written here rather than by a document
    /// type the presentation would have had to carry.
    private func exportNotes() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = (title as NSString).deletingPathExtension + "-notes.md"
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        panel.message = "Where these notes go"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? notesMarkdown.write(to: url, atomically: true, encoding: .utf8)
    }

    private func copyNotes() {
        copyToPasteboard(notesMarkdown)
    }

    private func isAbout(_ paper: String) -> Bool {
        !source.isEmpty && URL(fileURLWithPath: paper).resolvingSymlinksInPath().path
            == URL(fileURLWithPath: source).resolvingSymlinksInPath().path
    }

    /// Whether the marks listed are this paper's, read in full, rather than the previous
    /// paper's or none yet.
    private var marksAreIn: Bool {
        documentIsOpen || (!readingFile && shadow.url.map { isAbout($0.path) } == true)
    }

    private func runPendingNotesCommand() {
        guard let command = pendingNotesCommand, marksAreIn, !marks.isEmpty else { return }
        pendingNotesCommand = nil
        switch command {
        case .exportNotes: exportNotes()
        case .copyNotes: copyNotes()
        default: break
        }
    }

    private var chatGPTNotesPrompt: String {
        ChatGPTHandoff.notesPrompt(
            title: (title as NSString).deletingPathExtension,
            markdown: notesMarkdown)
    }
}

// MARK: - Page bar

/// Where you are in the document, and how big it is drawn.
///
/// It floats over the page rather than sitting in a bar of its own: the two facts it
/// carries are about the page under it, and a strip along the bottom of the window would
/// cost every document a line of height to say so.
struct PageBar: View {
    var annotator: Annotator
    @Binding var fit: PageFit
    var openFind: (() -> Void)? = nil
    var presentation = false
    var togglePresentation: (() -> Void)? = nil

    private var total: Int { max(annotator.pageCount, 0) }

    var body: some View {
        if total > 0 {
            HStack(spacing: Space.step) {
                step(-1, "chevron.left", "Previous page")
                Text("\(annotator.page) / \(total)")
                    .font(Face.control.monospacedDigit())
                    .fixedSize()
                step(1, "chevron.right", "Next page")

                Divider().frame(height: Metric.barDivider)

                Menu {
                    ForEach(PageFit.allCases) { mode in
                        Toggle(mode.label, isOn: Binding(
                            get: { fit == mode && annotator.customZoomPercent == nil },
                            set: { _ in _ = mode.command.performPageAction(on: annotator, fit: $fit) }
                        ))
                        .commandShortcut(mode.command)
                    }
                } label: {
                    Text(annotator.customZoomPercent.map { "\($0)%" } ?? fit.label).font(Face.control)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .tip("How big the page is drawn")

                pageColourMenu

                Divider().frame(height: Metric.barDivider)

                if let openFind {
                    Button(action: openFind) {
                        Image(systemName: "magnifyingglass")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Find in PDF")
                    .accessibilityIdentifier("reader.find")
                    .tip("Find in this PDF", command: .findInDocument)

                    Divider().frame(height: Metric.barDivider)
                }

                Button {
                    if let togglePresentation { togglePresentation() }
                    else { NSApp.keyWindow?.toggleFullScreen(nil) }
                } label: {
                    Image(systemName: presentation
                          ? "arrow.down.right.and.arrow.up.left"
                          : "arrow.up.left.and.arrow.down.right")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .accessibilityLabel(presentation ? "Leave presentation mode" : "Presentation mode")
                .tip(presentation ? "Leave presentation mode" : "Open presentation mode")
            }
            .padding(.horizontal, Space.roomy)
            .padding(.vertical, Space.step)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.separator.opacity(0.6)))
            .shadow(color: .black.opacity(0.16), radius: 8, y: 2)
            .fixedSize()
        }
    }

    /// Beside the size because it is the same sort of thing, how the page is drawn. It was
    /// only in the toolbar's Display menu, which folds away on a narrow window and asks a
    /// reader to look away from the page to change the page.
    private var pageColourMenu: some View {
        let prefs = Prefs.shared
        return Menu {
            ForEach(PDFReadingAppearance.allCases) { mode in
                Toggle(mode.label, isOn: Binding(
                    get: { prefs.readingAppearance == mode },
                    set: { _ in prefs.readingAppearance = mode }
                ))
            }
        } label: {
            Image(systemName: "paintpalette")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .foregroundStyle(.secondary)
        .accessibilityLabel("Page colour")
        .accessibilityValue(prefs.readingAppearance.label)
        .accessibilityIdentifier("reader.pageColour")
        .tip("Page colour: \(prefs.readingAppearance.label)")
    }

    private func step(_ delta: Int, _ icon: String, _ what: String) -> some View {
        Button { annotator.go(toPage: annotator.page + delta) } label: {
            Image(systemName: icon)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .disabled(delta < 0 ? annotator.page <= 1 : annotator.page >= total)
        .accessibilityLabel(what)
        .tip(what)
    }
}

/// The standard Find controls, shared by the shelf reader and a PDF opened from Finder.
/// The results themselves stay in `Annotator`, which owns the PDFKit selections needed to
/// move to an exact repeated phrase.
struct PDFSearchBar: View {
    @Bindable var annotator: Annotator
    var inContentsRail = false
    private enum Focus: Hashable { case query, navigation }

    @FocusState private var focus: Focus?
    @State private var submittedQuery = ""

    private var count: String {
        guard let selected = annotator.selectedFindHit else {
            return annotator.findQuery.isEmpty ? "" : "No matches"
        }
        return "\(selected + 1) of \(annotator.findHits.count)"
    }

    var body: some View {
        Group {
            if inContentsRail {
                VStack(alignment: .leading, spacing: Space.step) {
                    queryField
                        .textFieldStyle(.roundedBorder)
                    HStack(spacing: Space.step) {
                        countLabel
                        Spacer(minLength: Space.tight)
                        findNavigation
                    }
                }
                .padding(.horizontal, Space.roomy)
                .padding(.vertical, Space.step)
                .background(.bar)
            } else {
                HStack(spacing: Space.step) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    queryField.textFieldStyle(.plain)
                    countLabel
                    findNavigation
                }
                .padding(.horizontal, Space.roomy)
                .padding(.vertical, Space.snug)
                .frame(maxWidth: 460)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.separator))
                .shadow(color: .black.opacity(0.16), radius: 8, y: 2)
            }
        }
        .focusable()
        .focused($focus, equals: .navigation)
        .focusEffectDisabled()
        .onAppear { focus = .query }
        .onChange(of: annotator.findFocusToken) { _, _ in focus = .query }
        .onChange(of: annotator.findQuery) { _, _ in submittedQuery = "" }
        .task(id: annotator.findQuery) {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            annotator.updateFindHits()
        }
        .onKeyPress(.return) { advanceFind(by: 1) }
        // Only once the phrase is committed and the keys have left the field. Heard while
        // the field had them, J and K stepped through matches and never reached the query,
        // so no word with either letter in it could be typed.
        .onKeyPress("j") { focus == .navigation ? advanceFind(by: 1) : .ignored }
        .onKeyPress("k") { focus == .navigation ? advanceFind(by: -1) : .ignored }
        .onKeyPress(.escape) {
            annotator.closeFind()
            Prefs.shared.closeFindRail()
            return .handled
        }
    }

    private var queryField: some View {
        TextField("Find in PDF", text: $annotator.findQuery)
            .focused($focus, equals: .query)
            .accessibilityLabel("Find in PDF")
            .accessibilityIdentifier("reader.findField")
            .onSubmit {
                _ = advanceFind(by: 1)
                focus = .navigation
            }
            // The field remains the keyboard focus while searching. Make its arrows move
            // through the result list, then let Return make the selected occurrence the page.
            .onKeyPress(.downArrow) { moveFindSelection(by: 1) }
            .onKeyPress(.upArrow) { moveFindSelection(by: -1) }
            .onKeyPress(phases: .down) { press in
                guard press.key == KeyEquivalent("\r"), press.modifiers == .shift
                else { return .ignored }
                if annotator.findHits.isEmpty, !annotator.findQuery.isEmpty {
                    annotator.updateFindHits()
                }
                annotator.stepFind(by: -1)
                return .handled
            }
    }

    /// Return first turns to the first match. Once the phrase is committed, Return and
    /// J/K move through its occurrences from the search bar itself.
    private func advanceFind(by delta: Int) -> KeyPress.Result {
        let query = annotator.findQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return .handled }
        if submittedQuery != query {
            annotator.updateFindHits()
            submittedQuery = query
            if delta > 0 {
                annotator.jumpToSelectedFindHit()
            } else {
                annotator.stepFind(by: -1)
            }
        } else {
            annotator.stepFind(by: delta)
        }
        return .handled
    }

    private func moveFindSelection(by delta: Int) -> KeyPress.Result {
        if annotator.findHits.isEmpty, !annotator.findQuery.isEmpty {
            annotator.updateFindHits()
        }
        annotator.stepFind(by: delta, jumping: false)
        return .handled
    }

    private var countLabel: some View {
        Text(count)
            .font(Face.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .fixedSize()
            .accessibilityIdentifier("reader.findCount")
    }

    private var findNavigation: some View {
        HStack(spacing: Space.step) {
            Button { annotator.stepFind(by: -1) } label: {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(.borderless)
            .disabled(annotator.findHits.isEmpty)
            .accessibilityLabel("Previous occurrence")
            .accessibilityIdentifier("reader.findPrevious")
            .tip("Previous occurrence, or ↑")
            Button { annotator.stepFind(by: 1) } label: {
                Image(systemName: "chevron.down")
            }
            .buttonStyle(.borderless)
            .disabled(annotator.findHits.isEmpty)
            .accessibilityLabel("Next occurrence")
            .accessibilityIdentifier("reader.findNext")
            .tip("Next occurrence, or ↓")
            Button {
                annotator.closeFind()
                Prefs.shared.closeFindRail()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Close Find")
            .accessibilityIdentifier("reader.findClose")
            .tip("Close Find", key: "⎋")
        }
    }
}

// MARK: - Metadata

/// ⌘F and the magnifier open Find, and close it when it is what the rail shows, so the
/// same key that brought it out puts it away.
@MainActor
func toggleFind(_ annotator: Annotator, prefs: Prefs) {
    if annotator.showsFind, prefs.contentsShown, prefs.contentsRailMode == .find {
        annotator.closeFind()
        prefs.closeFindRail()
        return
    }
    annotator.openFind()
    guard annotator.showsFind else { return }
    prefs.showFindRail()
}

// MARK: - Contents

/// Two ways of looking at the same document from the side: what it says it contains, and
/// what its pages look like. A scan carries no outline and a textbook's outline is the
/// fastest way through it, so neither one alone is the rail.
enum ContentsRailMode: String, CaseIterable, Identifiable {
    case outline, thumbnails, bookmarks, find
    var id: String { rawValue }

    var label: String {
        switch self {
        case .outline: return "Contents"
        case .thumbnails: return "Pages"
        case .bookmarks: return "Bookmarks"
        case .find: return "Find"
        }
    }

    var icon: String {
        switch self {
        case .outline: return "text.alignleft"
        case .thumbnails: return "square.grid.2x2"
        case .bookmarks: return "bookmark"
        case .find: return "magnifyingglass"
        }
    }
}

/// The document's own table of contents, on the page's left where a reader expects it,
/// with its pages as thumbnails behind the same switch.
struct ContentsRail: View {
    var annotator: Annotator
    var findActive = false
    @Bindable private var prefs = Prefs.shared

    /// The chapter you are inside: the last one that starts at or before the page on
    /// screen. A table of contents that does not say where you are is a list of links.
    private var currentChapter: Annotator.Chapter.ID? {
        annotator.contents.last { ($0.page ?? .max) <= annotator.page }?.id
    }

    /// An outline is only worth offering when the document carries one. Without it the
    /// rail is the pages, and the switch would be a choice between a list and nothing.
    private var hasOutline: Bool { !annotator.contents.isEmpty }

    private var availableModes: [ContentsRailMode] {
        (hasOutline ? [.outline] : []) + [.thumbnails, .bookmarks]
            + (findActive ? [.find] : [])
    }

    /// Find only while a search is open: a saved `.find` with none open used to fall
    /// through as itself whenever the paper had an outline, and drew an empty search.
    private var shown: ContentsRailMode {
        switch prefs.contentsRailMode {
        case .find where findActive: return .find
        case .bookmarks: return .bookmarks
        case .outline where hasOutline, .find where hasOutline: return .outline
        default: return .thumbnails
        }
    }

    private var selection: Binding<ContentsRailMode> {
        Binding(get: { shown }, set: { prefs.contentsRailMode = $0 })
    }

    @State private var bookmarkToRename: Bookmark?
    @State private var bookmarkName = ""

    var body: some View {
        Group {
            if shown == .find {
                findRail.id("find")
            } else {
                browsingRail.id(shown)
            }
        }
        .background(.background.secondary)
        .clipped()
        .alert("Rename bookmark", isPresented: Binding(
            get: { bookmarkToRename != nil },
            set: { if !$0 { bookmarkToRename = nil } }
        )) {
            TextField("Bookmark name", text: $bookmarkName)
            Button("Save") {
                if let bookmark = bookmarkToRename {
                    _ = annotator.renameBookmark(bookmark, label: bookmarkName)
                }
                bookmarkToRename = nil
            }
            Button("Cancel", role: .cancel) { bookmarkToRename = nil }
        } message: {
            Text("Give this page a name you will recognise later.")
        }
    }

    private var railHeader: some View {
        HStack(spacing: Space.step) {
            Text(shown.label).font(Face.headline)
            Spacer(minLength: Space.tight)
            Picker("", selection: selection) {
                ForEach(availableModes) { mode in
                    Image(systemName: mode.icon)
                        .accessibilityLabel(mode.label)
                        .tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .tip("The chapters, pages, or bookmarks")
        }
        .paneBar()
    }

    private var findRail: some View {
        VStack(alignment: .leading, spacing: 0) {
            railHeader
            Divider()
            find.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private var browsingRail: some View {
        VStack(alignment: .leading, spacing: 0) {
            railHeader
            Divider()
            Group {
                switch shown {
                case .outline: outline
                case .thumbnails: PageThumbnails(view: annotator.view)
                case .bookmarks: bookmarks
                case .find: EmptyView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var outline: some View {
        ScrollViewReader { rail in
            outlineList
                // The rail follows the page too: a chapter marked as the one you are in,
                // scrolled off the top of its own list, is a highlight nobody can see.
                .onChange(of: currentChapter) { _, chapter in
                    guard let chapter else { return }
                    withAnimation(.easeOut(duration: 0.18)) {
                        rail.scrollTo(chapter, anchor: .center)
                    }
                }
        }
    }

    private var outlineList: some View {
        List(annotator.contents, selection: .constant(currentChapter)) { chapter in
            Button {
                annotator.go(to: chapter)
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: Space.snug) {
                    // The same two sizes the sidebar uses for a row and its count:
                    // a chapter is a place you can go, exactly as a shelf is.
                    Text(chapter.label)
                        .font(chapter.level == 0 ? Face.body.weight(.medium) : Face.caption)
                        .foregroundStyle(chapter.level == 0 ? .primary : .secondary)
                        .lineLimit(2)
                    Spacer(minLength: Space.tight)
                    if let page = chapter.page {
                        Text("\(page)")
                            .font(Face.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                // Depth by indent: a table of contents is read straight down far more
                // often than it is folded.
                .padding(.leading, CGFloat(chapter.level) * 11)
                .padding(.horizontal, Space.snug)
                .padding(.vertical, Space.tight)
                .contentShape(Rectangle())
                .background(chapter.id == currentChapter
                            ? Color.accentColor.opacity(0.13) : .clear,
                            in: RoundedRectangle(cornerRadius: Metric.control))
            }
            .buttonStyle(.plain)
            .railRow()
        }
        .railList()
    }

    private var bookmarks: some View {
        Group {
            if annotator.bookmarks.isEmpty {
                VStack(spacing: Space.step) {
                    Image(systemName: "bookmark")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("No bookmarks yet")
                        .font(Face.body)
                    Button("Bookmark page \(annotator.page)") {
                        _ = annotator.toggleBookmark()
                    }
                    .buttonStyle(.link)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(Space.roomy)
            } else {
                List(annotator.bookmarks) { bookmark in
                    Button {
                        annotator.jump(to: bookmark)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: Space.snug) {
                            Image(systemName: "bookmark.fill")
                                .foregroundStyle(Color.accentColor)
                            Text(bookmark.label)
                                .lineLimit(2)
                            Spacer(minLength: Space.tight)
                            Text("p. \(bookmark.page)")
                                .font(Face.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, Space.snug)
                        .padding(.vertical, Space.tight)
                        .contentShape(Rectangle())
                        .background(bookmark.page == annotator.page
                                    ? Color.accentColor.opacity(0.13) : .clear,
                                    in: RoundedRectangle(cornerRadius: Metric.control))
                    }
                    .buttonStyle(.plain)
                    .tip("Go to \(bookmark.label), page \(bookmark.page)")
                    .contextMenu {
                        Button("Go to Bookmark") { annotator.jump(to: bookmark) }
                        Button("Rename…") {
                            bookmarkName = bookmark.label
                            bookmarkToRename = bookmark
                        }
                        Divider()
                        Button("Remove Bookmark", role: .destructive) {
                            _ = annotator.removeBookmark(bookmark)
                        }
                    }
                    .railRow()
                }
                .railList()
            }
        }
    }

    private var find: some View {
        VStack(alignment: .leading, spacing: 0) {
            PDFSearchBar(annotator: annotator, inContentsRail: true)
            Divider()
            findResults.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var findResults: some View {
        if annotator.findQuery.isEmpty {
            ContentUnavailableView("Find in this PDF", systemImage: "magnifyingglass",
                                   description: Text("Type a phrase above."))
        } else if annotator.findHits.isEmpty {
            ContentUnavailableView("No matches", systemImage: "magnifyingglass",
                                   description: Text("Neither this PDF nor its notes match “\(annotator.findQuery)”."))
        } else {
            ScrollViewReader { rail in
                List(annotator.findHits) { hit in
                    Button {
                        annotator.selectFindHit(at: hit.id)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: Space.snug) {
                            Image(systemName: hit.mark == nil ? "text.magnifyingglass" : "note.text")
                                .foregroundStyle(hit.id == annotator.selectedFindHit
                                                 ? Color.accentColor : Color.secondary)
                            Text(hit.text).lineLimit(2)
                            Spacer(minLength: Space.tight)
                            Text("p. \(hit.page)")
                                .font(Face.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, Space.snug)
                        .padding(.vertical, Space.tight)
                        .contentShape(Rectangle())
                        .background(hit.id == annotator.selectedFindHit
                                    ? Color.accentColor.opacity(0.13) : .clear,
                                    in: RoundedRectangle(cornerRadius: Metric.control))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Occurrence \(hit.id + 1), page \(hit.page), \(hit.text)")
                    .accessibilityIdentifier("reader.findHit.\(hit.id)")
                    .tip("Show this occurrence on page \(hit.page)")
                    .railRow()
                }
                .railList()
                .onChange(of: annotator.selectedFindHit) { _, selected in
                    guard let selected else { return }
                    withAnimation(.easeOut(duration: 0.18)) {
                        rail.scrollTo(selected, anchor: .center)
                    }
                }
            }
        }
    }
}

/// The document's pages, drawn by PDFKit's own thumbnail view and wired straight to the
/// page on screen: clicking one turns to it, and turning a page moves the selection here.
struct PageThumbnails: NSViewRepresentable {
    let view: PDFView?

    func makeNSView(context: Context) -> PDFThumbnailView {
        let thumbnails = PDFThumbnailView()
        thumbnails.thumbnailSize = NSSize(width: 92, height: 122)
        thumbnails.maximumNumberOfColumns = 1
        thumbnails.backgroundColor = .clear
        thumbnails.pdfView = view
        return thumbnails
    }

    func updateNSView(_ thumbnails: PDFThumbnailView, context: Context) {
        // Identity, not equality: a new document means a new `PDFView`, and reassigning
        // the same one makes the thumbnail view rebuild every page for nothing.
        if thumbnails.pdfView !== view { thumbnails.pdfView = view }
    }

    static func dismantleNSView(_ thumbnails: PDFThumbnailView, coordinator: ()) {
        thumbnails.pdfView = nil
    }
}

private extension View {
    /// A row of the contents rail: close to its neighbours, with no rule between them.
    func railRow() -> some View {
        listRowInsets(EdgeInsets(top: 1, leading: 6, bottom: 1, trailing: 6))
            .listRowSeparator(.hidden)
    }

    /// A list in the rail, drawn on the rail's own background.
    func railList() -> some View {
        listStyle(.inset).scrollContentBackground(.hidden)
    }
}

/// What a bare key does in the notes list.
enum RailMove: String {
    case previousPage = "h", down = "j", up = "k", nextPage = "l"
    case edit = "e", delete = "d", recolour = "r"
}

/// The notes list's key monitor. A List is a table view whose type-select eats letters
/// before `onKeyPress` sees them, the reason the library uses a local monitor too; held in
/// a box so the rail installs one, removes the same one, and can swap what it calls.
final class RailKeyMonitor {
    private var monitor: Any?
    var handle: (NSEvent) -> Bool = { _ in false }

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handle(event) == true ? nil : event
        }
    }

    /// Drops the handler too: it holds the view, which holds this box.
    func remove() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        handle = { _ in false }
    }
}
