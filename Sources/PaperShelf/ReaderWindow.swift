import SwiftUI
import AppKit
import PDFKit
import PaperShelfCore

extension Notification.Name {
    static let readingFileRemoved = Notification.Name("PaperShelf.readingFileRemoved")
}

/// A window that is a page.
///
/// The library window has to know about sources, scans, watchers and a shelf before it can
/// show anything. None of that is needed to read a file somebody double-clicked in Finder,
/// so this window knows about three things: the file, an `Annotator`, and the palette of
/// highlighters. Nothing here touches `Runner` or `Covers`, which is what lets the app open
/// a PDF without building a library first.
struct ReaderWindow: View {
    let url: URL

    @State private var annotator = Annotator(opensToRead: true)
    @State private var fit: PageFit = .width
    @State private var presentation = false
    @State private var presentationFit: PageFit?
    @State private var presentationWindow: NSWindow?
    @State private var noteText = ""
    @State private var addingNote = false
    @State private var writingNote = false
    @State private var showsNotes = false
    @State private var hoveredStyle: UUID?
    @State private var showingPalette = false
    @State private var passwordPurpose: PasswordSheet.Purpose?
    /// The row this file has in the library, made when it is opened. Opening records; it
    /// never renames, moves or files anything.
    @State private var documentID: String?
    @State private var documentProjectScopes: [HighlightMeaningScope] = []
    @State private var readerWindow = PaneWindow()
    /// How wide the row under the page is, so it can fold before its controls collide.
    @State private var barWidth = SplitLayout.readerIdealWidth
    @State private var fileFacts = FileFacts()
    // Computed, not stored: a stored private property makes the memberwise initialiser
    // private too, and the delegate is the one that builds this window.
    private var palette: Palette { Palette.shared }
    private var prefs: Prefs { Prefs.shared }

    private var passwords: [String] { prefs.pdfPasswords }

    var body: some View {
        VStack(spacing: 0) {
            DocumentPane(
                url: url,
                passwords: passwords,
                annotator: annotator,
                fit: $fit,
                appearance: prefs.readingAppearance,
                styles: currentStyles,
                presentation: presentation,
                showsContentsRail: !presentation && prefs.contentsShown && annotator.hasPages,
                // This window keeps its page controls in the row underneath, with the
                // filename beside them, so it asks for no bar over the page.
                showsPageBar: false,
                onPageStep: presentation && prefs.leftRightTurnsPages
                    ? { annotator.go(toPage: annotator.page + $0) } : nil,
                onMarkClick: selectMark(at:),
                openFind: openFind
            ) {
                BySelection(annotator: annotator) { selectionBar }
            }
            .inspector(isPresented: $showsNotes) {
                NotesRail(annotator: annotator, palette: palette,
                          addingNote: $addingNote, noteText: $noteText,
                          lastColour: nextColour, title: title, source: url.path,
                          close: { showsNotes = false }, isWritingNote: $writingNote,
                          documentID: documentID,
                          effectiveProjectScopes: documentProjectScopes)
                .inspectorColumnWidth(min: SplitLayout.panelFloor, ideal: 320)
            }
            if !presentation {
                Divider()
                HStack(spacing: Space.roomy) {
                    PageBar(annotator: annotator, fit: $fit, openFind: openFind,
                            presentation: presentation, togglePresentation: togglePresentation)
                    notesButton
                    paletteButton
                    Spacer()
                    if !barFolded {
                        // As much as the bar has room for, the least needed going first: the
                        // build, then the file's size and when it last changed, then who
                        // wrote it and when, and at the narrowest the name alone. The same
                        // facts the library's status bar gives under a page.
                        ViewThatFits(in: .horizontal) {
                            ForEach(barLines, id: \.self) { line in
                                Text(line).lineLimit(1)
                            }
                            Text(url.lastPathComponent)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .font(Face.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, Space.roomy)
                .padding(.vertical, Space.tight)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { barWidth = $0 }
            }
        }
        .navigationTitle(Self.windowTitle(title, at: url))
        .preferredColorScheme(prefs.appearance.colorScheme)
        .focusedValue(\.findInPDF, FindInPDFAction(perform: openFind))
        .focusedValue(\.togglePane, TogglePaneAction { showsNotes.toggle() })
        .focusedValue(\.undoMark, UndoMarkAction { annotator.undoLastMarkChange() })
        .frame(minWidth: SplitLayout.readerFloorWidth,
               minHeight: SplitLayout.readerFloorHeight)
        .background { WindowReader { readerWindow.window = $0 }.frame(width: 0, height: 0) }
        .onReceive(NotificationCenter.default.publisher(for: .printPDF)) { note in
            guard let window = note.object as? NSWindow, window === readerWindow.window else { return }
            annotator.printPDF()
        }
        .onReceive(NotificationCenter.default.publisher(for: .openPDFSearch)) { note in
            guard let window = note.object as? NSWindow, window === readerWindow.window else { return }
            openFind()
        }
        .onReceive(NotificationCenter.default.publisher(for: .windowCommand)) { note in
            guard let window = note.object as? NSWindow, window === readerWindow.window,
                  let raw = note.userInfo?["command"] as? String,
                  let command = Command(rawValue: raw) else { return }
            perform(command)
        }
        .sheet(isPresented: $showingPalette) {
            CommandPalette(commands: Self.paletteCommands, documents: [],
                           run: perform, open: { _ in }, sources: paletteSources,
                           width: min(640, max(360, (readerWindow.window?.frame.width ?? 640) - 32)))
        }
        .sheet(item: $passwordPurpose) { purpose in
            PasswordSheet(purpose: purpose, annotator: annotator)
        }
        .task { await record() }
        // Again once marks have been written, which is what changes the file: the flag
        // falls when the write lands, not when the mark is made.
        .task(id: annotator.hasUnwrittenMarks) { await loadFileFacts() }
        // A window that is only a page goes full screen to be shown, so the green button
        // presents the way the presentation button does.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { note in
            guard !presentation, let window = note.object as? NSWindow,
                  window === readerWindow.window else { return }
            enterPresentation(in: window)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
            guard presentation, let window = note.object as? NSWindow,
                  let presentationWindow, window === presentationWindow
            else { return }
            leavePresentation()
        }
        // The five highlighters and a note, without a menu and without the shelf's command
        // table: this window has no scopes to resolve, so it reads the keys directly.
        .onKeyPress(phases: .down) { press in
            if writingNote || Self.isTyping(press.modifiers) { return .ignored }
            if let command = Command.pageActions.first(where: {
                Keymap.shared.shortcut(for: $0)?.matches(press) == true
            }), command.performPageAction(on: annotator, fit: $fit) {
                return .handled
            }
            if Keymap.shared.shortcut(for: .findInDocument)?.matches(press) == true {
                openFind()
                return .handled
            }
            if mark(with: press) == .handled { return .handled }
            // Whatever else this window answers, under the key it is bound to, so a
            // binding made in Settings works here as it does in the library.
            if let command = Self.paletteCommands.first(where: { command in
                !Command.highlights.contains(command) && command != .addNote
                    && Keymap.shared.shortcut(for: command)?.matches(press) == true
            }) {
                perform(command)
                return .handled
            }
            return .ignored
        }
        .onDisappear { annotator.flush() }
        .onReceive(NotificationCenter.default.publisher(for: .readingFileRemoved)) { note in
            guard let removed = note.object as? URL,
                  removed.resolvingSymlinksInPath() == url.resolvingSymlinksInPath() else { return }
            readerWindow.window?.close()
        }
    }

    /// Opening a file records it, so its marks, notes and projects have an owner.
    ///
    /// Where you were is the annotator's to restore and remember, as it is for a paper
    /// read in the library. This window did both a second time: two writes for every
    /// page turned, and an offer to resume at the page the annotator had already turned to.
    private func record() async {
        guard let library = Library.shared else { return }
        let resolved = url.resolvingSymlinksInPath()
        // Split rather than coalesced with ??: an autoclosure cannot carry an await.
        var record = try? await library.document(atPath: resolved.path)
        if record == nil {
            // Off the main actor, and only for a paper the library has not met: this
            // parses the whole document a second time for its title, author and page
            // count, which is a tenth of a second on a long paper.
            let input = await Task.detached { indexInput(for: resolved) }.value
            record = (try? await library.indexDocuments([input]))?.first
        }
        guard let record else { return }
        documentID = record.id
        annotator.setDocumentID(record.id)
        let projects = (try? await library.projects(containingDocument: record.id)) ?? []
        documentProjectScopes = projects.map { .project(id: $0.id, name: $0.name) }
    }

    /// What one paper can do with no library window behind it.
    static let paletteCommands: [Command] = Command.pageActions + Command.appearanceChoices + [
        .highlight1, .highlight2, .highlight3, .highlight4, .highlight5,
        .addNote, .addBookmark, .removeBookmark, .showBookmarks, .nextMark, .previousMark,
        .findInDocument, .toggleNotes, .toggleContents, .zenMode,
        .printPDF, .lockPDF, .unlockPDF, .openExternally, .revealInFinder, .openFile, .shortcuts,
        .openSettings, .undo, .showLibrary, .about, .checkForUpdates,
        .quickLook, .copyName, .copyPath,
        .deleteMark, .exportNotes, .copyNotes, .openNotesFile,
    ]

    /// Every command this window answers, from its palette, its menu items and its keys.
    private func perform(_ command: Command) {
        if command.performPageAction(on: annotator, fit: $fit) { return }
        if command.performAppearanceChoice() { return }
        if let slot = Command.highlights.firstIndex(of: command) {
            highlight(slot: slot)
            return
        }
        switch command {
        case .palette: showingPalette = true
        case .openSettings: PaletteSettings.openSettingsWindow()
        case .addNote:
            guard annotator.hasSelection || annotator.selectedMark != nil else { return }
            showsNotes = true
            addingNote = true
            writingNote = true
        case .addBookmark: _ = annotator.toggleBookmark()
        case .removeBookmark:
            if let bookmark = annotator.bookmarkOnCurrentPage { _ = annotator.removeBookmark(bookmark) }
        case .showBookmarks:
            prefs.showContents(.bookmarks)
        case .nextMark: annotator.stepMark(by: 1)
        case .previousMark: annotator.stepMark(by: -1)
        case .findInDocument: openFind()
        case .toggleNotes, .toggleInspector: showsNotes.toggle()
        case .toggleContents, .toggleSidebar: prefs.contentsShown.toggle()
        case .zenMode: togglePresentation()
        case .printPDF: annotator.printPDF()
        case .lockPDF: passwordPurpose = .lock
        case .unlockPDF: passwordPurpose = .unlock
        case .openExternally: NSWorkspace.shared.open(url)
        case .revealInFinder: NSWorkspace.shared.activateFileViewerSelecting([url])
        case .openFile: AppDelegate.current?.choosePDFs()
        case .undo: _ = annotator.undoLastMarkChange()
        case .showLibrary, .about, .checkForUpdates: command.runFromTheMenu()
        case .quickLook, .copyName, .copyPath, .openNotesFile: command.perform(on: url)
        case .deleteMark: _ = command.deleteSelectedMark(in: annotator)
        case .exportNotes, .copyNotes:
            showsNotes = true
            command.sendToNotes(in: readerWindow.window, about: url)
        case .shortcuts:
            prefs.settingsPane = .keyboard
            PaletteSettings.openSettingsWindow()
        default: break
        }
    }

    /// Paints the selection, or repaints the selected mark when nothing is selected, the
    /// way the library's reader does.
    private func highlight(slot: Int) {
        guard currentStyles.indices.contains(slot) else { return }
        let style = currentStyles[slot]
        if annotator.hasSelection {
            _ = annotator.highlightSelection(colour: style.nsColor)
            prefs.lastHighlightColour = style.id.uuidString
        } else if let id = annotator.selectedMark,
                  let mark = annotator.marks.first(where: { $0.id == id }) {
            annotator.setColour(style.nsColor, on: mark)
        }
    }

    /// This paper's passages and pages, and the library's other papers, each opening in a
    /// reader of its own.
    private var paletteSources: PaletteSources {
        PaletteSources(
            inTheLibrary: { text in
                await PaletteSources.libraryDocuments(matching: text) { path in
                    AppDelegate.current?.openReader(for: URL(fileURLWithPath: path))
                }
            },
            inThisDocument: { annotator.pageHits($0) },
            goToPage: { annotator.go(toPage: $0) },
            help: { perform(.shortcuts) }
        )
    }

    /// The bar's text from fullest to sparest, for `ViewThatFits` to take the first that
    /// fits. Internal for the test that holds it to unique lines.
    private var barLines: [String] {
        let dot = "  \u{00B7}  "
        let name = url.lastPathComponent
        var file: [String] = []
        if let bytes = fileFacts.bytes { file.append(formattedBytes(bytes)) }
        if let modified = fileFacts.modified {
            file.append("modified " + modified.formatted(.dateTime.day().month(.abbreviated)
                .year().hour().minute()))
        }
        let running = AppBuild.current
        let build = StatusBar.buildLabel(version: running.version, build: running.build,
                                         revision: running.revision)
        let paper = documentDetails.isEmpty ? [] : [documentDetails]
        let lines = [
            (paper + file + [name, build]).joined(separator: dot),
            (paper + file + [name]).joined(separator: dot),
            (paper + [name]).joined(separator: dot),
        ]
        // Unique, and never the bare name, which is the fallback after these. With nothing
        // known yet all three were the name, and `ViewThatFits` traps on children that
        // share an identity.
        var seen: Set<String> = [name]
        return lines.filter { seen.insert($0).inserted }
    }

    /// The file's size and when it last changed on disk, read off the main thread: a
    /// paper on a network share answers a stat with that share's own timeout.
    private func loadFileFacts() async {
        let url = url
        fileFacts = await Task.detached {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return FileFacts(bytes: values?.fileSize, modified: values?.contentModificationDate)
        }.value
    }

    struct FileFacts: Equatable, Sendable {
        var bytes: Int?
        var modified: Date?
    }

    /// Who wrote the paper and when, as the PDF itself says: its author field, and the
    /// date it was made, or last changed when it records no other. Empty when it says
    /// neither, which many PDFs do not.
    private var documentDetails: String {
        guard annotator.hasPages, let info = annotator.view?.document?.documentAttributes
        else { return "" }
        var parts: [String] = []
        if let author = info[PDFDocumentAttribute.authorAttribute] as? String,
           !author.trimmingCharacters(in: .whitespaces).isEmpty {
            parts.append(author.trimmingCharacters(in: .whitespaces))
        }
        if let date = (info[PDFDocumentAttribute.creationDateAttribute]
                       ?? info[PDFDocumentAttribute.modificationDateAttribute]) as? Date {
            parts.append(date.formatted(.dateTime.day().month(.abbreviated).year()))
        }
        return parts.joined(separator: "  \u{00B7}  ")
    }

    /// The notes beside the page, and how many there are. Without it a reader opened from
    /// Finder showed its notes only to somebody who selected text or clicked a highlight.
    /// A narrow reader: the file name goes and the buttons keep only their icons.
    private var barFolded: Bool { barWidth < SplitLayout.readerBarFoldsBelow }

    private var notesButton: some View {
        Button { showsNotes.toggle() } label: {
            Label {
                if !barFolded { Text(annotator.marks.isEmpty ? "Notes" : "\(annotator.marks.count)") }
            } icon: {
                Image(systemName: "highlighter")
            }
                .font(Face.caption)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(showsNotes ? Color.accentColor : .secondary)
        .accessibilityLabel(showsNotes ? "Hide the notes" : "Show the notes")
        .tip(showsNotes ? "Hide the notes" : "Highlights and notes in this PDF", command: .toggleNotes)
    }

    /// The palette's key, on screen. Nothing in this window said ⌘K existed.
    private var paletteButton: some View {
        Button { showingPalette = true } label: {
            Label {
                if !barFolded { Text(Keymap.shared.shortcut(for: .palette)?.display ?? "Commands") }
            } icon: {
                Image(systemName: "magnifyingglass")
            }
                .font(Face.caption)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .accessibilityLabel("Open command palette")
        .tip("Search this paper or the library, or run any command", command: .palette)
    }

    private var title: String {
        annotator.statedTitle?.isEmpty == false ? annotator.statedTitle! : url.lastPathComponent
    }

    /// The Dock's menu and the Window menu list readers by this alone, and three readers
    /// of three `main.pdf`s read the same there.
    static func windowTitle(_ title: String, at url: URL) -> String {
        "\(title) (\((url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath))"
    }

    private var nextColour: NSColor {
        (currentStyles.first { $0.id.uuidString == prefs.lastHighlightColour }
            ?? currentStyles.first)?.nsColor ?? .systemYellow
    }

    private var currentMeaningScopes: [HighlightMeaningScope] {
        [.forDocument(url, id: documentID), .forFolder(url.deletingLastPathComponent())]
            + documentProjectScopes + [.library]
    }

    private var currentStyles: [HighlightStyle] {
        palette.styles(for: currentMeaningScopes)
    }

    private func selectMark(at point: CGPoint) {
        guard let mark = annotator.mark(atViewPoint: point) else { return }
        annotator.selectedMark = mark.id
        showsNotes = true
    }

    private func openFind() {
        toggleFind(annotator, prefs: prefs)
    }

    private func togglePresentation() {
        if presentation {
            presentationWindow?.toggleFullScreen(nil)
            leavePresentation()
            return
        }
        guard let window = NSApp.keyWindow else { return }
        enterPresentation(in: window)
        window.toggleFullScreen(nil)
    }

    /// The page takes the keys, so the arrows turn it whatever was clicked last.
    private func enterPresentation(in window: NSWindow) {
        presentationFit = fit
        fit = .page
        showsNotes = false
        presentation = true
        presentationWindow = window
        window.makeFirstResponder(annotator.view)
    }

    private func leavePresentation() {
        presentation = false
        if let presentationFit { fit = presentationFit }
        presentationFit = nil
        presentationWindow = nil
    }

    /// The bar that appears beside a selection. The keys are the fast path; this is the one
    /// somebody finds without being told, which is why both exist and why this can be
    /// switched off once you no longer need it.
    ///
    /// `BySelection` holds it against the selected lines, so marking them is a short move
    /// of the pointer rather than a trip to the top of the page.
    @ViewBuilder
    private var selectionBar: some View {
        if prefs.selectionPalette, annotator.hasSelection {
            HStack(spacing: Space.step) {
                ForEach(currentStyles) { style in
                    Button {
                        _ = annotator.highlightSelection(colour: style.nsColor)
                        prefs.lastHighlightColour = style.id.uuidString
                    } label: {
                        Circle().fill(Color(style.nsColor)).frame(width: 16, height: 16)
                    }
                    .buttonStyle(.plain)
                    .onHover { hoveredStyle = $0 ? style.id : nil }
                    .accessibilityLabel(palette.meaning(for: style.nsColor, scopes: currentMeaningScopes))
                }
                UnderlineMenu(annotator: annotator, styles: currentStyles).compact
                NewHighlighterButton { style in
                    _ = annotator.highlightSelection(colour: style.nsColor)
                    prefs.lastHighlightColour = style.id.uuidString
                }
                Divider().frame(height: Metric.barDivider)
                AskReadingAssistant {
                    annotator.selectionPrompt()
                }
                Button {
                    showsNotes = true
                    addingNote = true
                    writingNote = true
                } label: {
                    Label("Note", systemImage: "square.and.pencil")
                }
                .buttonStyle(.plain)
                .tip("Add a note to the selection", command: .addNote)
                Button {
                    _ = annotator.toggleBookmark()
                } label: {
                    Image(systemName: annotator.bookmarkOnCurrentPage == nil
                          ? "bookmark" : "bookmark.fill")
                }
                .buttonStyle(.plain)
                .help(annotator.bookmarkOnCurrentPage == nil
                      ? "Bookmark this page" : "Remove the bookmark from this page")
            }
            .padding(.horizontal, Space.roomy)
            .padding(.vertical, Space.snug)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.separator))
            .overlay(alignment: .bottom) {
                HoverLabel(text: currentStyles.first { $0.id == hoveredStyle }
                    .map { palette.meaning(for: $0.nsColor, scopes: currentMeaningScopes) })
                    .offset(y: 26)
            }
            .transition(.opacity)
        }
    }

    /// Whether a bare key is going into a text field: Find, or the search over the notes.
    /// This window's keys are single letters and digits, and answered from here they never
    /// reached the field, so those characters could not be typed in it.
    static func isTyping(_ modifiers: EventModifiers,
                         responder: NSResponder? = NSApp.keyWindow?.firstResponder) -> Bool {
        modifiers.isDisjoint(with: [.command, .control, .option])
            && (responder as? NSTextView)?.isEditable == true
    }

    /// 1 to 5 paint the selection, or repaint the selected mark, with the palette's
    /// colours; N opens a note on either. Keys with neither under them are left alone, so
    /// typing in a field the inspector owns still types.
    private func mark(with press: KeyPress) -> KeyPress.Result {
        guard annotator.hasSelection || annotator.selectedMark != nil else { return .ignored }
        if Keymap.shared.shortcut(for: .addNote)?.matches(press) == true {
            showsNotes = true
            addingNote = true
            writingNote = true
            return .handled
        }
        guard let slot = Command.highlights.firstIndex(where: { Keymap.shared.shortcut(for: $0)?.matches(press) == true }),
              currentStyles.indices.contains(slot) else { return .ignored }
        highlight(slot: slot)
        return .handled
    }
}
