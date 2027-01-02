import SwiftUI
import AppKit
import PDFKit
import UniformTypeIdentifiers
import PaperShelfCore

struct PDFReadingAppearanceModifier: ViewModifier {
    let appearance: PDFReadingAppearance
    @Environment(\.colorScheme) private var colorScheme

    /// Dark tint dims the page, which is only ever wanted against a dark window; under a
    /// light theme it would put a grey sheet in a bright room, so it applies to neither.
    /// Sepia warms the page without dimming it and belongs under both.
    private var wash: Color? {
        guard let wash = appearance.wash,
              appearance != .tint || colorScheme == .dark else { return nil }
        return Color(red: wash.red, green: wash.green, blue: wash.blue)
    }

    func body(content: Content) -> some View {
        switch appearance {
        case .whiteOnBlack:
            content.compositingGroup().colorInvert()
        case .sepia, .tint:
            content.overlay {
                if let wash {
                    wash.blendMode(.multiply).allowsHitTesting(false)
                }
            }
        case .normal:
            content
        }
    }
}

struct ReviewInspector: View {
    /// Return in the name field renames the file on disk. Off means it confirms the name
    /// into the plan instead, to be applied with everything else later.
    /// Not `private`: the BibTeX side of this inspector lives in BibtexPanel.swift,
    /// and `private` is file-scoped.
    @Bindable var prefs = Prefs.shared

    /// Whether the page is one of the panes here.
    ///
    /// The shelf, the bibliography and the duplicates view are about a collection; the
    /// page belongs to the two places that are about one document -- the reviewer and the
    /// reader. Showing it everywhere is what gave a shelf of covers half a window of PDF
    /// nobody asked to see.
    let showsPage: Bool
    /// Presentation mode takes one page at a time and gives it the whole screen.
    var presentation = false
    /// How much room this whole region has. What folds is decided from it rather than
    /// from the window, since the sidebar and the browser have already taken their share.
    let paneWidth: CGFloat
    let item: Item
    var runner: Runner
    let passwords: [String]
    @Binding var draft: String
    @FocusState.Binding var editing: Bool
    let confirm: () -> Void
    let skip: () -> Void
    let skipFolder: () -> Void
    let applyNow: () -> Void
    let identify: () -> Void
    let copyCitation: () -> Void
    /// A raw exchange with the model, for correcting one entry. A closure because the
    /// client lives with the view that owns the settings, not with this one.
    let improveCitation: (String, String) async throws -> String
    let moveTo: () -> Void
    let aiReady: Bool
    let markDeleted: () -> Void
    let reopen: () -> Void
    /// Opens this document in the reader: the page, its outline and the marks on it, with
    /// the browser out of the way. The shelf draws no page of its own, so this is the way
    /// from a cover to what is inside it.
    let read: () -> Void
    /// Moves through the same ordered results as the reader's J/K commands. The PDF view
    /// only reports a horizontal trackpad gesture; this view owns what "next" means.
    let stepDocument: (Int) -> Void
    /// The library window owns native full screen, so the reader bar asks it to enter or
    /// leave presentation mode instead of toggling the window behind a palette.
    var togglePresentation: (() -> Void)?
    /// Set only while the reader is open, and the way back out of it. ⎋ does the same
    /// thing; a button is here because a way in that has no visible way out is a trap.
    var leaveReader: (() -> Void)?
    let reset: () -> Void
    let leaveField: () -> Void
    let excerpt: String?

    /// This file's tags, so the Details panel can show and change them.
    var tags: TagActions = .none

    var annotator: Annotator
    var palette: Palette
    var projectScopes: [HighlightMeaningScope] = []
    var documentID: String? = nil

    // The bibliography entry for this one file, edited in place. See BibtexPanel.swift.
    /// The same preference the bibliography tab uses, so one entry is never judged by a
    /// different standard from the file it will end up in.

    /// Where a per-entry improvement would be sent, so the confirmation can say it. The
    /// same key the rest of the app reads, never a copy of the string.

    @State var citationDraft = ""
    /// Non-nil while the confirmation for a single entry is up. Every other billed call in
    /// the app asks first; this one did not.
    @State var confirmingImprove = false
    /// The entry as it is kept with the document, or empty when nothing is.
    ///
    /// Not a `citationStored` flag. A flag was set when Store succeeded and cleared only
    /// when something in code replaced the draft, so typing in the editor left it saying
    /// "Stored" over an entry that no longer matched what was stored, with the button
    /// disabled and no way to keep the edit.
    @State var storedCitation = ""
    /// The mark the pointer is over, by id rather than by value: recolouring rewrites the
    /// entry in `marks`, and a copy held here would go on describing the old colour.
    @State private var hoveredMarkID: UUID?
    /// Holds the bar up for a moment after the pointer leaves the mark, so it can be
    /// reached. Without it the bar is gone before the pointer arrives at it.
    @State private var markBarHide: Task<Void, Never>?
    @State var citationImproving = false
    @State var citationImprovedByAI = false
    @State var citationNote: String?
    /// How tall the entry is, measured by the editor that draws it.
    @State var citationHeight: CGFloat = 40
    @State private var addingNote = false
    @State private var noteText = ""
    @State private var hovered: UUID?
    @State private var hoveringNote = false
    @State private var hoveringChatGPT = false
    @State private var documentProjectScopes: [HighlightMeaningScope] = []

    private var lastStyle: HighlightStyle? {
        let styles = palette.styles(for: effectiveMeaningScopes)
        return styles.first { $0.id.uuidString == prefs.lastHighlightColour } ?? styles.first
    }

    private var documentMeaningScope: HighlightMeaningScope {
        .forDocument(item.currentURL, id: documentID)
    }

    private var effectiveMeaningScopes: [HighlightMeaningScope] {
        [documentMeaningScope,
         .forFolder(item.currentURL.deletingLastPathComponent())]
            + documentProjectScopes + [.library]
    }

    private var effectiveStyles: [HighlightStyle] {
        palette.styles(for: effectiveMeaningScopes)
    }

    private var hoveredMeaning: String? {
        guard let hovered, let style = palette.styles.first(where: { $0.id == hovered })
        else { return nil }
        let meaning = palette.meaning(for: style, scopes: effectiveMeaningScopes)
        return meaning == "Highlight" ? "Unnamed highlighter" : meaning
    }

    /// Whether the panel is drawn at all. Only the switch that names it decides this.
    ///
    /// It used to be `!collapsed && !reading`, which meant the toolbar's inspector button,
    /// ⌥⌘I and ⌘⇧N all did nothing while reading: the mode hid the panel, so flipping the
    /// switch changed a value nothing was reading. Reading mode puts the panel away by
    /// entering (see `Chrome.toggleReading`) rather than by holding it shut.
    private var showsPanel: Bool { !prefs.inspectorCollapsed }

    /// Below `SplitLayout.inspectorOverlaysBelow` the panel is drawn over the page rather
    /// than beside it. Nothing is lost at a narrow width; it stops costing the page room
    /// it does not have, which is what lets the window reach 640 points.
    private var panelOverlays: Bool { SplitLayout.inspectorOverlays(paneWidth: paneWidth) }

    /// Below `SplitLayout.contentsFoldsBelow` the outline is a popover under its own
    /// toolbar button instead of a third column.
    private var contentsIsPopover: Bool { SplitLayout.contentsIsPopover(paneWidth: paneWidth) }

    private var hasContents: Bool { annotator.hasPages }

    private var decision: Decision? { runner.decision(for: item) }
    private var isEdited: Bool { sanitizedFilename(draft) != item.destinationName }

    private var pendingInFolder: Int { runner.pendingInFolder(of: item) }

    private var folderName: String {
        let folder = (item.relativePath as NSString).deletingLastPathComponent
        return folder.isEmpty ? "this folder" : (folder as NSString).lastPathComponent
    }

    private var folderScopeLabel: String {
        pendingInFolder > 0 ? "Skip folder (\(pendingInFolder))" : "Skip folder"
    }

    /// Just the folder. The filename is already on screen twice, in the field and in the
    /// "was" line under it.
    private var folderPath: String {
        let folder = (item.relativePath as NSString).deletingLastPathComponent
        return folder.isEmpty ? "in the selected folder" : folder + "/"
    }

    /// The marks on this document, inside the inspector rather than in a column of its
    /// own. It was a fixed 240 points that the window's minimum width had to reserve for
    /// whether or not anyone had opened it; here it costs nothing until it is asked for.
    private var notesPanel: some View {
        NotesRail(annotator: annotator, palette: palette,
                  addingNote: $addingNote, noteText: $noteText,
                  lastColour: (lastStyle ?? Palette.defaults[0]).nsColor,
                  title: item.currentFilename,
                  source: item.currentURL.path,
                  close: {},
                  openAtPage: { page in
                      // A mark on a document the reader does not have open is a way into
                      // it. Opening is what attaches the annotator, and the page cannot be
                      // turned to before the document is there, so the jump waits for it.
                      read()
                      Task { @MainActor in
                          for _ in 0..<40 {
                              if annotator.hasPages { break }
                              try? await Task.sleep(for: .milliseconds(50))
                          }
                          guard annotator.hasPages else { return }
                          annotator.go(toPage: page)
                      }
                  },
                  showsHeader: false,
                  projectScopes: projectScopes,
                  documentID: documentID,
                  effectiveProjectScopes: documentProjectScopes)
    }

    var body: some View {
        Group {
            if showsPage {
                pageAndPanel
            } else {
                // No page here, so the panel is the region: the shelf's inspector is one
                // column of Info, Rename, Notes and Cite, not a panel clinging to the
                // side of a PDF nobody opened.
                panelColumn
            }
        }
        .onAppear { if draft.isEmpty { draft = item.destinationName } }
        .focusedValue(\.findInPDF, showsPage ? FindInPDFAction(perform: openFind) : nil)
        // Only while the page is one of the panes. Undo belongs to whatever is in front of
        // you, and with the page shut that is the plan, not the marks on a document you
        // cannot see.
        .focusedValue(\.undoMark, showsPage
                      ? UndoMarkAction { annotator.undoLastMarkChange() }
                      : nil)
        .task(id: item.key + ":" + (documentID ?? "")) { await loadDocumentProjects() }
        .onChange(of: item.key) { _, _ in
            editing = false
            addingNote = false
            noteText = ""
        }
    }

    private func loadDocumentProjects() async {
        guard let library = Library.shared else { return }
        let record: DocumentRecord?
        if let documentID {
            record = try? await library.document(id: documentID)
        } else {
            let path = item.currentURL.resolvingSymlinksInPath().path
            record = try? await library.document(atPath: path)
        }
        guard let record else { return }
        annotator.setDocumentID(record.id)
        let projects = (try? await library.projects(containingDocument: record.id)) ?? []
        documentProjectScopes = projects.map { .project(id: $0.id, name: $0.name) }
    }

    /// The page and the panel beside it, rather than stacked. The panel was a drawer
    /// under the page capped at 300 points, which is why the notes needed a column of
    /// their own to be readable at all -- and that column was 240 fixed points the
    /// window's minimum width had to reserve for whether or not anyone opened it.
    private var pageAndPanel: some View {
        HStack(spacing: 0) {
            // Wide: the page and the panel side by side. Narrow: the panel keeps its
            // floor and the page folds away, which costs no horizontal room -- ⏎ opens
            // the reader, where the page has the whole region to itself.
            if pageFits {
                pageRegion
                if showsPanel { Divider() }
            }
            if showsPanel {
                panelColumn.frame(width: SplitLayout.panelWidth(paneWidth: paneWidth))
            }
        }
    }

    /// Whether there is room for the page beside the panel. The panel does not shrink
    /// below `SplitLayout.panelFloor`: asked to, its controls overflow the frame they
    /// were given and paint over whatever is beside them.
    private var pageFits: Bool {
        !showsPanel || SplitLayout.showsPageBesidePanel(paneWidth: paneWidth)
    }

    /// The page, with the outline beside it where the pane is wide enough to hold both.
    private var pageRegion: some View {
        DocumentPane(
            url: item.currentURL,
            passwords: passwords,
            annotator: annotator,
            fit: $prefs.pageFit,
            appearance: prefs.readingAppearance,
            styles: effectiveStyles,
            presentation: presentation,
            showsContentsRail: prefs.contentsShown && hasContents && !contentsIsPopover,
            // The library window is the one that draws a sidebar, a shelf and a status bar
            // beside this, and the one that keeps `Regions.available` current, so it is the
            // only one whose outline is a place focus can be.
            railRegion: .contents,
            onDocumentSwipe: stepDocument,
            onMarkClick: selectMark(at:),
            onPointer: { point in
                if let point { pointer(at: point) } else { hideMarkBar(after: .milliseconds(350)) }
            },
            openFind: openFind,
            togglePresentation: togglePresentation
        ) {
            // Only one of these is ever showing: a document that will not open has no
            // selection to mark and no highlight to hover. So this stack must not be
            // stretched to the pane and centred in it. It was, and the locked label, the
            // one thing here that is only as tall as itself, sat halfway down the page
            // instead of at the top corner where it belongs. The two floating bars need
            // no help: each is a GeometryReader, which takes the whole pane on its own.
            ZStack(alignment: .topLeading) {
                lockedOverlay
                    .frame(maxWidth: .infinity, alignment: .topTrailing)
                floatingSelectionBar
                floatingMarkBar
            }
        }
    }

    private func openFind() {
        toggleFind(annotator, prefs: prefs)
    }

    private var panelColumn: some View {
        panelStack
            // A frame is not a clip in SwiftUI: without this a panel narrower than its
            // own controls draws straight over the page beside it.
            .clipped()
            // Opaque on purpose: this sits against a page, and a panel of controls with
            // paragraphs showing through it is unreadable in both directions.
            .background(Color(nsColor: .windowBackgroundColor))
            .region(.inspector)
    }

    private var panelStack: some View {
        VStack(alignment: .leading, spacing: 0) {
            panelHeader
            Divider()
            // Notes are not padded and not scrolled here. They are a list with a bar of
            // their own at the top and another at the bottom, and inside this scroll view
            // both bars scrolled away with the marks -- the export bar sat below the fold
            // of a pane it was supposed to be pinned to.
            if prefs.inspectorPanel == .notes {
                notesPanel
            } else if prefs.inspectorPanel == .details {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        MetadataPanel(item: item, excerpt: excerpt, tags: tags, read: read,
                                      livePage: showsPage ? annotator.page : nil,
                                      livePageCount: showsPage ? annotator.pageCount : nil)
                            .padding(Space.roomy)
                        Divider()
                        infoActions
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.step) {
                        switch prefs.inspectorPanel {
                        case .rename: renamePanel
                        case .details: EmptyView()
                        case .bibtex: bibtexPanel
                        case .notes: EmptyView()
                        }
                    }
                    .padding(Space.roomy)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                // Rename decisions stay pinned while the editable name and proposal scroll.
                if prefs.inspectorPanel == .rename {
                    Divider()
                    renameActions
                }
            }
        }
    }

    private var panelHeader: some View {
        header
    }

    /// Four tabs, the way back out of the reader, and the way to hide the panel.
    ///
    /// It used to carry a status pill, the contents toggle, Reveal, Open and a notes button
    /// beside them, which on a 320-point panel left the four tabs squeezed to about half
    /// the row. Every one of those has a key and a home elsewhere: the contents rail is a
    /// toolbar button, Reveal and Open are ⌥⌘R and O, and Notes is one of the tabs.
    private var header: some View {
        HStack(spacing: Space.step) {
            if let leaveReader {
                Button(action: leaveReader) {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(.borderless)
                .tip("Back to the shelf", key: "⎋")
            }

            // Drawn while reading too. The panel is only here at all if it was asked for,
            // and a panel you can open on a tab you cannot leave is a dead end.
            Picker("", selection: $prefs.inspectorPanel) {
                ForEach(InspectorPanel.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(prefs.inspectorCollapsed)
            .tip("Rename this file, read what it says about itself, or take its citation")

            // The way out, on the panel itself. The toolbar has one too, but that one folds
            // into the overflow chevron on exactly the narrow window that wants this panel
            // gone, and a dragged divider only resizes.
            if !prefs.inspectorCollapsed {
                Button { prefs.inspectorCollapsed = true } label: {
                    Image(systemName: "sidebar.trailing")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Hide the inspector")
                .accessibilityIdentifier("inspector.hide")
                .tip("Hide the inspector", command: .toggleInspector)
            }
        }
        .paneBar()
    }

    /// The marking bar, placed against the selection rather than parked at an edge.
    ///
    /// It sits above the selected lines where there is room and below them otherwise, and
    /// is kept inside the pane so it cannot end up half off the side.
    @ViewBuilder
    private var floatingSelectionBar: some View {
        if annotator.hasSelection {
            GeometryReader { geometry in
                // Wider when the ChatGPT menu is in it: the bar's width is fixed, so a
                // new target has to be paid for rather than squeezed out of the swatches.
                let handoff = ChatGPTHandoff.isInstalled && (prefs.offerChatGPT || prefs.offerChatGPTCopy)
                // Measured from the palette, for the same reason the mark bar's is: these
                // were 250 and 284, written when the palette had five colours in it, and
                // the palette is a list the reader edits.
                let bar = CGSize(width: CGFloat(effectiveStyles.count) * 27 + (handoff ? 282 : 248),
                                 height: 40)
                let box = annotator.selectionRect ?? CGRect(
                    x: geometry.size.width / 2, y: geometry.size.height - 60, width: 0, height: 0)
                let above = box.minY - bar.height - 8
                let y = above > 8 ? above : min(box.maxY + 8, geometry.size.height - bar.height - 8)
                let x = min(max(box.midX - bar.width / 2, 8), max(8, geometry.size.width - bar.width - 8))

                selectionBar
                    .fixedSize()
                    .offset(x: x, y: y)
                    .animation(.easeOut(duration: 0.12), value: box)
            }
            .transition(.opacity)
        }
    }

    /// The mark under the pointer, read fresh out of the annotator each time.
    private var hoveredMark: Annotator.Mark? {
        guard let hoveredMarkID else { return nil }
        return annotator.marks.first { $0.id == hoveredMarkID }
    }

    private func pointer(at point: CGPoint) {
        guard !annotator.hasSelection else { return }
        if let mark = annotator.mark(atViewPoint: point) {
            markBarHide?.cancel()
            markBarHide = nil
            if hoveredMarkID != mark.id { hoveredMarkID = mark.id }
        } else {
            hideMarkBar(after: .milliseconds(350))
        }
    }

    private func selectMark(at point: CGPoint) {
        guard let mark = annotator.mark(atViewPoint: point) else { return }
        annotator.selectedMark = mark.id
        prefs.showInspector(.notes)
    }

    private func hideMarkBar(after delay: Duration) {
        guard hoveredMarkID != nil, markBarHide == nil else { return }
        markBarHide = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            hoveredMarkID = nil
            markBarHide = nil
        }
    }

    /// The same bar a fresh selection gets, over a mark that already exists.
    ///
    /// A highlight you have already made was a thing you could only act on from the notes
    /// rail: to change its colour you had to find its row. It is the same three questions
    /// either way -- what colour, what note, and whether to keep it -- so it is the same
    /// bar, in the same place, against the thing it is about.
    @ViewBuilder
    private var floatingMarkBar: some View {
        if !annotator.hasSelection, let mark = hoveredMark, let box = annotator.rect(of: mark) {
            GeometryReader { geometry in
                // Measured from the palette rather than fixed. A swatch and its gap are
                // 27 points, the divider and the two buttons about 60, and the capsule's
                // own padding 24; a fixed number is a bar that is centred correctly only
                // for whichever palette size it was written for, and this one is a list
                // the reader edits.
                // An estimate, used to centre the bar over the mark and to keep it
                // inside the pane. The bar takes its own width -- `.frame(width:)`
                // squeezed the content into a number written for a five-colour palette,
                // and a reader who had added two more got a trash can cut in half by the
                // capsule's edge.
                let bar = CGSize(width: CGFloat(effectiveStyles.count) * 27 + 96, height: 40)
                let above = box.minY - bar.height - 8
                let y = above > 8 ? above : min(box.maxY + 8, geometry.size.height - bar.height - 8)
                let x = min(max(box.midX - bar.width / 2, 8), max(8, geometry.size.width - bar.width - 8))

                markBar(mark)
                    .fixedSize()
                    .offset(x: x, y: y)
                    .animation(.easeOut(duration: 0.12), value: box)
                    // Hovering the bar counts as still being on the mark, or it would
                    // vanish on the way to it.
                    .onHover { inside in
                        if inside {
                            markBarHide?.cancel()
                            markBarHide = nil
                        } else {
                            hideMarkBar(after: .milliseconds(350))
                        }
                    }
            }
            .transition(.opacity)
        }
    }

    private func markBar(_ mark: Annotator.Mark) -> some View {
        let current = effectiveStyles.min {
            $0.distance(to: mark.colour) < $1.distance(to: mark.colour)
        }
        return HStack(spacing: Space.step) {
            ForEach(effectiveStyles) { style in
                Button { annotator.setColour(style.nsColor, on: mark) } label: {
                    Circle()
                        .fill(style.swatch)
                        .frame(width: 19, height: 19)
                        .overlay(Circle().strokeBorder(.primary.opacity(
                            style.id == (hovered ?? current?.id) ? 0.6 : 0.15), lineWidth: 1.5))
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 ? style.id : nil }
                .accessibilityLabel(palette.meaning(for: style, scopes: effectiveMeaningScopes))
                .tip("Change this mark to \(palette.meaning(for: style, scopes: effectiveMeaningScopes))")
            }

            Divider().frame(height: 16)

            Button {
                annotator.selectedMark = mark.id
                prefs.showInspector(.notes)
                noteText = mark.note
                addingNote = true
            } label: {
                Image(systemName: "text.bubble")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(mark.note.isEmpty ? "Add note" : "Edit note")
            .tip(mark.note.isEmpty ? "Write a note on this mark" : "Show this mark's note")

            Button { _ = annotator.toggleBookmark() } label: {
                Image(systemName: annotator.bookmarkOnCurrentPage == nil
                      ? "bookmark" : "bookmark.fill")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(annotator.bookmarkOnCurrentPage == nil
                                ? "Add bookmark" : "Remove bookmark")
            .tip(annotator.bookmarkOnCurrentPage == nil
                 ? "Bookmark this page" : "Remove the bookmark from this page")

            Button { annotator.remove(mark) } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Delete this mark")
            .tip("Remove this mark from the file")
        }
        .padding(.horizontal, Space.gutter)
        .padding(.vertical, Space.snug)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.separator.opacity(0.6)))
        .overlay(alignment: .top) { HoverLabel(text: hoveredMeaning).offset(y: -24) }
        .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
    }

    private var selectionBar: some View {
        HStack(spacing: Space.step) {
            ForEach(effectiveStyles) { style in
                Button {
                    annotator.highlightSelection(colour: style.nsColor)
                    prefs.lastHighlightColour = style.id.uuidString
                    prefs.showInspector(.notes)
                } label: {
                    Circle()
                        .fill(style.swatch)
                        .frame(width: 19, height: 19)
                        .overlay(Circle().strokeBorder(.primary.opacity(
                            style.id == (hovered ?? lastStyle?.id) ? 0.6 : 0.15), lineWidth: 1.5))
                }
                .buttonStyle(.plain)
                // Named in the bar itself rather than left to the system tooltip, which
                // waits a second or two: too slow for a palette whose whole point is
                // knowing what a colour stands for.
                .onHover { hovered = $0 ? style.id : nil }
                .accessibilityLabel(palette.meaning(for: style, scopes: effectiveMeaningScopes))
                .tip("Highlight as \(palette.meaning(for: style, scopes: effectiveMeaningScopes))")
            }

            UnderlineMenu(annotator: annotator, styles: effectiveStyles).compact
            NewHighlighterButton { style in
                annotator.highlightSelection(colour: style.nsColor)
                prefs.lastHighlightColour = style.id.uuidString
                prefs.showInspector(.notes)
            }

            Divider().frame(height: 16)

            Button {
                prefs.showInspector(.notes)
                addingNote = true
            } label: {
                Label("Note", systemImage: "text.bubble")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add note")
            .tip("Write a note on the selected text")
            .onHover { hoveringNote = $0 }

            Button { _ = annotator.toggleBookmark() } label: {
                Image(systemName: annotator.bookmarkOnCurrentPage == nil
                      ? "bookmark" : "bookmark.fill")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(annotator.bookmarkOnCurrentPage == nil
                                ? "Add bookmark" : "Remove bookmark")
            .tip(annotator.bookmarkOnCurrentPage == nil
                 ? "Bookmark this page" : "Remove the bookmark from this page")

            AskReadingAssistant {
                annotator.selectionPrompt()
            }
            .buttonStyle(.plain)

            // One menu, not two more bare icons: the bar is a fixed width and already
            // carries the swatches, a divider and the note button. Hover is reported into
            // the same immediate label the rest of the bar uses, since `.help` waits a
            // second or two before saying anything.
            if ChatGPTHandoff.isInstalled && (prefs.offerChatGPT || prefs.offerChatGPTCopy) {
                Menu {
                    if prefs.offerChatGPT {
                        Button("Open in ChatGPT") { handOffSelection(copyOnly: false) }
                    }
                    if prefs.offerChatGPTCopy {
                        Button("Copy for ChatGPT") { handOffSelection(copyOnly: true) }
                    }
                } label: {
                    Image(systemName: "bubble.left.and.text.bubble.right")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .onHover { hoveringChatGPT = $0 }
                .accessibilityLabel("Send the selected passage to ChatGPT")
                .tip("Open or copy the selected passage for ChatGPT")
            }
        }
        .padding(.horizontal, Space.step)
        .padding(.vertical, Space.snug)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Metric.card))
        .overlay(alignment: .top) { meaningLabel }
        .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
    }

    /// Hands whatever is selected right now to ChatGPT. Read at the moment the button is
    /// pressed rather than held in state, so a selection changed while the menu was open
    /// cannot send the passage the reader was looking at a moment ago.
    private func handOffSelection(copyOnly: Bool) {
        guard let prompt = annotator.selectionPrompt() else { return }
        if copyOnly {
            ChatGPTHandoff.copy(prompt)
        } else {
            ChatGPTHandoff.open(prompt)
        }
    }

    /// What the colour under the pointer means, shown immediately above the bar.
    private var meaningLabel: some View {
        HoverLabel(text: hoveredMeaning
            ?? (hoveringNote ? "Highlight and attach a note" : nil)
            ?? (hoveringChatGPT ? "Ask ChatGPT about this passage" : nil))
            .offset(y: -24)
    }

    /// What Return in the name field does. Applying the rename there and then is what
    /// most of this app's editing is for, and it makes the button beside the field a
    /// second way to do the same thing rather than the only way. Someone building a plan
    /// to apply in one go wants the other behaviour, so it is a setting.
    private func submit() {
        if prefs.returnAppliesRename {
            applyNow()
        } else {
            confirm()
        }
    }

    @ViewBuilder
    /// The name, where it came from, what the document says, and what you can do about
    /// it -- in that order, because that is the order the question is answered in.
    ///
    /// It was a field, a "was" line and eleven buttons in two wrapping rows. The buttons
    /// were the loudest thing in the panel and the reasoning behind the name was not in it
    /// at all, so agreeing with a name meant taking it on trust.
    private var renamePanel: some View {
        VStack(alignment: .leading, spacing: Space.gutter) {
            newNameSection
            builtFromSection
            readFromDocumentSection

            // Ask AI only. Copying a citation is what the Cite tab is for, and its own
            // Copy button carries the same B; a second one here made the rename panel
            // answer a question it was not being asked. The shortcut still works.
            HStack(spacing: Space.step) {
                Button(action: identify) { KeyLabel(.askAI, "Ask AI") }
                    .disabled(!aiReady || runner.ai.isThinking(item))
                    .tip(aiReady ? "Read the opening pages and suggest a title"
                                 : "Add an API key in Settings first", command: .askAI)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A section heading: what the block under it is, in the smallest type that still
    /// reads, so the blocks are told apart without a rule between them.
    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(Face.caption.weight(.semibold))
            .tracking(0.7)
            .foregroundStyle(.secondary)
    }

    private var newNameSection: some View {
        VStack(alignment: .leading, spacing: Space.snug) {
            sectionLabel("NEW NAME")
            TextField("Name", text: $draft, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .font(Face.mono)
                .lineLimit(1...3)
                .focused($editing)
                .onSubmit(submit)
                .onKeyPress(.escape) {
                    leaveField()
                    return .handled
                }
                .strikethrough(decision == .deleted)
                .tip(prefs.returnAppliesRename
                     ? "Edit the filename, then press Return to apply it"
                     : "Edit the filename, then press Return to confirm it for the batch")

            HStack(spacing: Space.snug) {
                if isEdited {
                    Text("edited").foregroundStyle(Ink.blue)
                    Button("Reset", action: reset).buttonStyle(.link)
                    Spacer(minLength: 0)
                } else {
                    KeyLabel(.editName, "to edit")
                    Text("\u{00B7}")
                    KeyLabel(.undo, "to undo the last decision")
                    Spacer(minLength: 0)
                }
            }
            .font(Face.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)

            if !item.message.isEmpty {
                Text(item.message)
                    .font(Face.caption)
                    .foregroundStyle(item.status == .failed ? Ink.red : Ink.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The ingredients, and the one or two things worth saying about how they were found.
    /// Both come from `nameProvenance`, which claims nothing it cannot point at.
    @ViewBuilder
    private var builtFromSection: some View {
        let provenance = nameProvenance(for: item, guess: runner.ai.guesses[item.key])
        if !provenance.isEmpty {
            VStack(alignment: .leading, spacing: Space.step) {
                sectionLabel("BUILT FROM")
                FlowLayout(spacing: Space.snug) {
                    ForEach(provenance.parts, id: \.value) { part in
                        HStack(spacing: Space.tight) {
                            Text(part.label).foregroundStyle(.secondary)
                            // A title can be the whole name. Held to the panel's width
                            // and truncated in the middle, since both ends of a slug are
                            // what identify it; the field above carries the whole thing.
                            Text(part.value)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .font(Face.caption)
                        .frame(maxWidth: 230, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, Space.step)
                        .padding(.vertical, Space.tight)
                        .background(.quaternary.opacity(0.45),
                                    in: RoundedRectangle(cornerRadius: Metric.control))
                    }
                }
                if !provenance.notes.isEmpty {
                    Text(provenance.notes.joined(separator: " "))
                        .font(Face.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// What the file itself says, as against what the plan made of it. Four lines: enough
    /// to tell whether the name above is right, and no more -- the rest is the Info tab.
    @ViewBuilder
    private var readFromDocumentSection: some View {
        let rows = documentRows
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: Space.step) {
                sectionLabel("READ FROM THE DOCUMENT")
                VStack(alignment: .leading, spacing: Space.tight) {
                    ForEach(rows, id: \.0) { row in
                        HStack(alignment: .firstTextBaseline, spacing: Space.step) {
                            Text(row.0)
                                .foregroundStyle(.secondary)
                                .frame(width: 52, alignment: .leading)
                            Text(row.1)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(Face.caption)
                    }
                }
            }
        }
    }

    /// Only what the document actually said. A row of "unknown" four times over says
    /// nothing except that the file is a scan, which the page already shows.
    private var documentRows: [(String, String)] {
        var rows: [(String, String)] = []
        let guess = runner.ai.guesses[item.key]
        if let title = stated(item.documentInfo["Title"]) ?? guess?.title {
            rows.append(("Title", title))
        }
        if let author = stated(item.documentInfo["Author"]) ?? guess?.author {
            rows.append(("Author", author))
        }
        if let year = guess?.year ?? item.metadataDate.map({ ReviewInspector.year.string(from: $0) }) {
            rows.append(("Year", year))
        }
        if let pages = item.pageCount {
            let lock: String
            switch item.status {
            case .decrypted: lock = " \u{00B7} unlocked with a password you gave"
            case .locked: lock = " \u{00B7} locked, no password matched"
            case .encrypted: lock = " \u{00B7} will be written out locked"
            default: lock = ""
            }
            rows.append(("Pages", "\(pages)\(lock)"))
        }
        return rows
    }

    /// A year on its own, for the one row that wants one.
    private static let year: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy"
        return formatter
    }()

    private func stated(_ text: String?) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// What can be done with the file, pinned under what it says about itself, in the
    /// same place the Rename tab keeps its decision.
    ///
    /// "Read" is not offered while the page is already on screen: a button that opens
    /// what is open is a button that does nothing, and it was the loudest thing on the
    /// tab.
    ///
    /// The test was `leaveReader == nil`, which is only true in the reader as a place of
    /// its own. It missed the ordinary case -- the page beside the panel in the list and
    /// on the shelf -- so a big blue Read sat under an open document offering to open it.
    /// `showsPage` is what the Cite tab already asks before offering its own way in.
    private var infoActions: some View {
        VStack(spacing: Space.step) {
            if !showsPage {
                Button(action: read) {
                    Label("Read", systemImage: "book").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tip("Open the page, its outline and your marks on it", key: "⏎")
            }
            HStack(spacing: Space.step) {
                Button("Reveal") {
                    NSWorkspace.shared.activateFileViewerSelecting([item.currentURL])
                }
                .frame(maxWidth: .infinity)
                .tip("Show this file in the Finder", command: .revealInFinder)
                Button("Quick Look") { QuickLook.show(item.currentURL) }
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, Space.roomy)
        .padding(.vertical, Space.step)
        .background(.bar)
    }

    /// The decision, pinned under the panel rather than scrolled with it.
    ///
    /// A reviewer presses one of these on every file, so they belong where the pointer
    /// already is instead of below however much the document had to say about itself.
    private var renameActions: some View {
        VStack(spacing: Space.step) {
            Button("Apply this name", action: applyNow)
                .disabled(runner.busy || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          || (decision != nil && !isConfirmed))
                .tip("Apply the edited name to this file now", command: .applyOne)
            if decision == nil {
                Button(action: confirm) {
                    KeyLabel(.confirm, "Confirm and continue")
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tip("Confirm this name for the next batch and go to the next file", command: .confirm)
            } else {
                Button(action: reopen) {
                    KeyLabel(.reopen, decidedLabel).frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .tip("Undo this decision and look at the file again", command: .reopen)
            }

            HStack(spacing: Space.step) {
                Button(action: skip) { KeyLabel(.skip, "Skip") }
                    .tip("Leave this file exactly as it is", command: .skip)
                Button(action: skipFolder) { KeyLabel(.skipFolder, "Folder") }
                    .disabled(pendingInFolder == 0)
                    .tip("Skip the rest of \(folderName)", command: .skipFolder)
                Button(action: moveTo) { KeyLabel(.moveTo, "Move") }
                    .tint(Ink.purple)
                    .tip("Choose the folder this file will move to on Apply", command: .moveTo)
                Button(action: markDeleted) { KeyLabel(.trash, "Trash") }
                    .tint(Ink.red)
                    .tip("To the Trash on apply, recoverable", command: .trash)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, Space.roomy)
        .padding(.vertical, Space.step)
        .background(.bar)
    }

    private var isConfirmed: Bool {
        if case .confirmed = decision { return true }
        return false
    }

    /// What the row was decided, for the button that takes it back.
    private var decidedLabel: String {
        switch decision {
        case .confirmed: return "Confirmed \u{2014} reopen"
        case .applied: return "Applied \u{2014} reopen"
        case .skipped: return "Skipped \u{2014} reopen"
        case .deleted: return "Going to the Trash \u{2014} reopen"
        case .moveTo(let folder): return "Moving to \(folder.lastPathComponent) \u{2014} reopen"
        case nil: return "Reopen"
        }
    }

    @ViewBuilder
    private var lockedOverlay: some View {
        if item.status == .locked {
            Label("No password matched, cannot be shown", systemImage: "lock.fill")
                .font(Face.caption.weight(.medium))
                .padding(.horizontal, Space.step)
                .padding(.vertical, Space.tight)
                .fittedBackground(.regularMaterial, in: Capsule())
                .padding(Space.step)
        }
    }

}

/// A button label that carries its own shortcut, so the keys are discoverable without a
/// legend somewhere else in the window.
struct KeyLabel: View {
    let key: String?
    let title: String

    init(_ command: Command, _ title: String) {
        self.key = Keymap.shared.shortcut(for: command)?.display
        self.title = title
    }

    var body: some View {
        HStack(spacing: Space.tight) {
            if let key {
                Text(key)
                    .font(Face.mono.weight(.bold))
                    .frame(minWidth: 14, minHeight: 14)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: Metric.keyCap))
            }
            Text(title)
        }
    }
}

/// A `PDFView` that fits the page to the pane's width and starts at the top of the
/// document, rather than shrinking the whole page to fit and centring it.
/// How big the page is drawn. Named rather than a scale factor because these are the
/// three answers a reader actually wants, and only one of them is a number.
enum PageFit: String, CaseIterable, Identifiable {
    case width, page, actual
    var id: String { rawValue }

    var command: Command {
        switch self {
        case .width: return .fitWidth
        case .page: return .fitPage
        case .actual: return .actualSize
        }
    }

    var label: String { command.title }
}

/// A colour's name or a button's purpose, shown the moment the pointer is on it. `.help`
/// waits a second or two, too slow for a palette whose point is what each colour means.
struct HoverLabel: View {
    let text: String?

    var body: some View {
        if let text {
            Text(text)
                .font(Face.caption)
                .lineLimit(1)
                .padding(.horizontal, Space.step)
                .padding(.vertical, Space.tight)
                .fittedBackground(.regularMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
                .fixedSize()
                .transition(.opacity)
        }
    }
}

final class FitWidthPDFView: PDFView {
    private var wantsTopScroll = false
    private var wantsFit = true
    private var fittedScale: CGFloat?
    private var fittedViewport: CGSize?
    private var fittedPageSize: CGSize?

    var usesCustomZoom: Bool {
        guard !wantsFit, let fittedScale else { return false }
        return abs(scaleFactor - fittedScale) > 0.002
    }

    override var document: PDFDocument? {
        didSet {
            if document !== oldValue {
                wantsFit = true
                fittedScale = nil
                wantsTopScroll = false
            }
        }
    }

    /// Puts a new version of the open file on the page. Assigning a document asks for a
    /// fit, which is right for another paper and wrong for this one: the reader chose that
    /// zoom, and a rebuild is no reason to take it away.
    func replaceDocument(with document: PDFDocument) {
        let zoom = usesCustomZoom ? (scale: scaleFactor, fitted: fittedScale) : nil
        self.document = document
        guard let zoom else { return }
        wantsFit = false
        fittedScale = zoom.fitted
        scaleFactor = zoom.scale
    }

    /// Explicit fit actions also work when the menu already names that mode.
    func requestFit(_ mode: PageFit) {
        fit = mode
        wantsFit = true
        needsLayout = true
    }
    var onDocumentSwipe: ((Int) -> Void)?
    var onMarkClick: ((CGPoint) -> Void)?
    var onPageStep: ((Int) -> Void)?
    private var horizontalSwipe: CGFloat = 0
    private var verticalSwipe: CGFloat = 0
    private var swipeConsumed = false
    private var pageObserver: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        observePageChanges()
        _ = Self.noteBadgesStartHidden
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        observePageChanges()
        _ = Self.noteBadgesStartHidden
    }

    /// PDFKit's badge for a mark with a note sits on the words after the mark, so each one
    /// is hidden as PDFKit makes it, before it reaches a page, and shown only while the
    /// pointer is on its mark. PDFKit never shows a hidden badge again by itself.
    private static let noteBadgesStartHidden: NSObjectProtocol = NotificationCenter.default
        .addObserver(forName: NSView.frameDidChangeNotification, object: nil, queue: nil) { note in
            guard let badge = note.object as? NSImageView, badge.window == nil,
                  NSStringFromClass(type(of: badge)).hasPrefix("PDF") else { return }
            badge.isHidden = true
        }

    private var hoverArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseMoved, .mouseEnteredAndExited,
                                            .activeInActiveApp, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        showNoteBadge(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        showNoteBadge(at: nil)
    }

    /// Shows the badge of the mark under the point, or of the badge under it, and hides
    /// every other one.
    func showNoteBadge(at point: CGPoint?) {
        let badges = noteBadges
        let pointed = point.flatMap { point in
            badges.first { convert($0.frame, from: $0.superview).contains(point) }
                .flatMap(badgeOwner) ?? notedMark(at: point)
        }
        for badge in badges {
            let shows = pointed != nil && badgeOwner(badge) === pointed
            if badge.isHidden == shows { badge.isHidden = !shows }
        }
    }

    private var noteBadges: [NSView] {
        (documentView?.subviews ?? []).flatMap(\.subviews).filter { $0 is NSImageView }
    }

    private func notedMark(at point: CGPoint) -> PDFAnnotation? {
        guard let page = page(for: point, nearest: false) else { return nil }
        let onPage = convert(point, to: page)
        return page.annotations.last {
            !($0.contents ?? "").isEmpty && $0.type != "Popup" && $0.bounds.contains(onPage)
        }
    }

    /// The mark a badge belongs to. PDFKit sets the badge just off the mark's top-right
    /// corner and says nothing else about which mark it is for, so the nearest corner of
    /// a mark with a note is taken as its own.
    private func badgeOwner(_ badge: NSView) -> PDFAnnotation? {
        let frame = convert(badge.frame, from: badge.superview)
        let corner = CGPoint(x: frame.minX, y: frame.minY)
        guard let page = page(for: corner, nearest: true) else { return nil }
        let onPage = convert(corner, to: page)
        return page.annotations
            .filter { !($0.contents ?? "").isEmpty }
            .min { hypot($0.bounds.maxX - onPage.x, $0.bounds.maxY - onPage.y)
                < hypot($1.bounds.maxX - onPage.x, $1.bounds.maxY - onPage.y) }
    }

    deinit {
        if let pageObserver { NotificationCenter.default.removeObserver(pageObserver) }
    }

    private func observePageChanges() {
        pageObserver = NotificationCenter.default.addObserver(
            forName: .PDFViewPageChanged, object: self, queue: .main
        ) { [weak self] _ in
            self?.needsLayout = true
        }
    }

    /// A horizontal two-finger scroll is a document gesture only after it is clearly
    /// horizontal and has crossed a small distance. Small horizontal movement remains
    /// ordinary PDF scrolling, and vertical movement never changes documents.
    static func documentStep(horizontal: CGFloat, vertical: CGFloat) -> Int? {
        guard abs(horizontal) >= 80, abs(horizontal) > abs(vertical) * 1.25 else { return nil }
        return horizontal < 0 ? 1 : -1
    }

    /// AppKit's native swipe event uses the opposite sign convention from scroll deltas:
    /// positive `deltaX` means a swipe to the left. Keep both input paths explicit so a
    /// trackpad gesture works whether PDFKit forwards it as a swipe or a scroll.
    static func documentStep(forSwipeDeltaX deltaX: CGFloat, deltaY: CGFloat) -> Int? {
        guard abs(deltaX) > abs(deltaY), deltaX != 0 else { return nil }
        return deltaX > 0 ? 1 : -1
    }

    static func pageStep(for keyCode: UInt16, arrowsEnabled: Bool) -> Int? {
        guard arrowsEnabled else { return nil }
        switch keyCode {
        case KeyCode.left: return -1
        case KeyCode.right: return 1
        default: return nil
        }
    }

    /// Which way H, J, K and L move the page: the way they move the cursor in vi.
    enum ScrollStep { case left, down, up, right }

    /// Only a bare key, and only one no reader command answers to, so a highlighter
    /// somebody moved onto H still highlights.
    static func scrollStep(for event: NSEvent, keymap: Keymap) -> ScrollStep? {
        let modifiers = event.modifierFlags.intersection([.command, .option, .shift, .control])
        guard modifiers.isEmpty, keymap.command(for: event, in: .reader) == nil else { return nil }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "h": return .left
        case "j": return .down
        case "k": return .up
        case "l": return .right
        default: return nil
        }
    }

    /// Four of PDFView's own lines a press: one is ten points, which a held key barely
    /// moves. Up and down go through PDFView's line scroll because it keeps the current
    /// page in step; moving the clip view directly left the page bar where it started.
    /// Its line scroll moves along the document view's y axis, which runs down the page
    /// on macOS 27 and up it on macOS 26, so the direction follows the axis.
    /// Sideways never changes the page, and PDFView has no sideways line to scroll by.
    func scroll(by step: ScrollStep) {
        let lines = 4
        let yRunsDown = documentView?.isFlipped ?? true
        switch step {
        case .down, .up:
            for _ in 0..<lines {
                if (step == .down) == yRunsDown { scrollLineDown(nil) } else { scrollLineUp(nil) }
            }
        case .left, .right:
            guard let scrollView = documentView?.enclosingScrollView else { return }
            let clip = scrollView.contentView
            let distance = scrollView.horizontalLineScroll * CGFloat(lines) / scrollView.magnification
            var origin = clip.bounds.origin
            origin.x += step == .left ? -distance : distance
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
            scrollView.reflectScrolledClipView(clip)
        }
    }

    override func wantsScrollEventsForSwipeTracking(on axis: NSEvent.GestureAxis) -> Bool {
        axis == .horizontal && onDocumentSwipe != nil
    }

    override func wantsForwardedScrollEvents(for axis: NSEvent.GestureAxis) -> Bool {
        axis == .horizontal && onDocumentSwipe != nil
    }

    override func swipe(with event: NSEvent) {
        guard let onDocumentSwipe,
              let step = Self.documentStep(forSwipeDeltaX: event.deltaX, deltaY: event.deltaY)
        else {
            super.swipe(with: event)
            return
        }
        onDocumentSwipe(step)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 1 {
            let point = convert(event.locationInWindow, from: nil)
            if let box = noteBadgeTarget(at: point) {
                onMarkClick?(CGPoint(x: box.midX, y: bounds.height - box.midY))
                return
            }
            onMarkClick?(CGPoint(x: point.x, y: bounds.height - point.y))
        }
        super.mouseDown(with: event)
    }

    /// PDFKit puts a small badge beside each mark that carries a note, and a click on it
    /// opened PDFKit's own popup: a yellow box with an unreadable Done button, no way to
    /// delete the mark, and no way to make it bigger. Claiming the click here sends it
    /// where a click on the mark goes, so the notes rail opens on that mark instead.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard hit is NSImageView, let superview,
              noteBadgeTarget(at: convert(point, from: superview)) != nil else { return hit }
        return self
    }

    /// The box, in this view, of the mark whose shown note badge is under a point. A
    /// hidden badge leaves the words under it to the page.
    func noteBadgeTarget(at point: CGPoint) -> CGRect? {
        guard let badge = noteBadges.first(where: {
            !$0.isHidden && convert($0.frame, from: $0.superview).contains(point)
        }), let mark = badgeOwner(badge), let page = mark.page else { return nil }
        return convert(mark.bounds, from: page)
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers.intersection([.command, .option, .shift, .control]).isEmpty,
           let onPageStep,
           let step = Self.pageStep(for: event.keyCode, arrowsEnabled: true) {
            onPageStep(step)
            return
        }
        if let step = Self.scrollStep(for: event, keymap: .shared) {
            scroll(by: step)
            return
        }
        super.keyDown(with: event)
    }

    /// The reader owns document navigation, while PDFView owns page scrolling. Horizontal
    /// trackpad scrolling is intercepted only when a reader supplied a destination.
    override func scrollWheel(with event: NSEvent) {
        guard onDocumentSwipe != nil else {
            super.scrollWheel(with: event)
            return
        }
        if event.phase == .began { resetSwipe() }

        let horizontal = event.scrollingDeltaX
        let vertical = event.scrollingDeltaY
        guard abs(horizontal) > abs(vertical) * 1.25, abs(horizontal) > 0 else {
            if event.phase == .ended || event.momentumPhase == .ended { resetSwipe() }
            super.scrollWheel(with: event)
            return
        }

        horizontalSwipe += horizontal
        verticalSwipe += vertical
        if !swipeConsumed,
           let step = Self.documentStep(horizontal: horizontalSwipe, vertical: verticalSwipe) {
            swipeConsumed = true
            onDocumentSwipe?(step)
        }

        // Consume horizontal movement so the same gesture cannot both switch documents
        // and pan the PDF. The next gesture starts after the momentum phase ends.
        if event.phase == .ended || event.momentumPhase == .ended { resetSwipe() }
    }

    private func resetSwipe() {
        horizontalSwipe = 0
        verticalSwipe = 0
        swipeConsumed = false
    }

    /// How the page is sized in the room it has. Fitting the width is what a page of text
    /// wants; the other two are here because a figure and a scan do not.
    var fit: PageFit = .width {
        didSet {
            if fit != oldValue {
                wantsFit = true
                needsLayout = true
            }
        }
    }

    var presentation = false {
        didSet {
            guard presentation != oldValue else { return }
            wantsFit = true
            displayMode = presentation ? .singlePage : .singlePageContinuous
            displaysPageBreaks = !presentation
            pageBreakMargins = pageInsets
            needsLayout = true
        }
    }

    /// The gap between the page and the pane around it. A page drawn edge to edge reads
    /// as the window's background rather than as a sheet of paper, which is what the
    /// shadow and this margin together are for.
    static let margin: CGFloat = 28

    /// The space above and below a page, so half the gap between two of them. PDFKit reads
    /// this in page points and multiplies it by the zoom, which is why it cannot share
    /// `margin`: at 28 a fitted page sat some 90 points of bare canvas from the next one,
    /// and the eye crossed that at the foot of every page.
    static let pageSpacing: CGFloat = 5

    private var pageMargin: CGFloat { presentation ? 16 : Self.margin }

    /// The sides are divided by the fitted zoom because PDFKit multiplies them by it, as it
    /// does `pageSpacing`. Left at 28 page points, a slide fitted to a full-screen window at
    /// four times its size had 170 points of room to slide sideways, and a page turned with
    /// the down arrow jumped to its left edge. PDFKit also rounds the document's width up
    /// to a whole point, which left the fitted page a fraction of one to slide into, so
    /// the sides are trimmed until page and margins make a whole width.
    var pageInsets: NSEdgeInsets {
        let vertical = presentation ? pageMargin : Self.pageSpacing
        var side = pageMargin / (fittedScale ?? 1)
        if let width = fittedPageSize?.width { side = (floor(width + 2 * side) - width) / 2 }
        return NSEdgeInsets(top: vertical, left: side, bottom: vertical, right: side)
    }

    override var acceptsFirstResponder: Bool { true }

    override func layout() {
        super.layout()
        fitToWidth()
    }

    func showFromTop() {
        wantsTopScroll = true
        needsLayout = true
    }

    /// PDFView keeps its own scroll view, whose content width already excludes a legacy
    /// scroller. Measuring that instead of `bounds` stops the fit from oscillating by a
    /// scroller's width on every layout pass.
    private var availableWidth: CGFloat {
        let inner = subviews.compactMap { $0 as? NSScrollView }.first
        return inner.map { $0.contentSize.width } ?? bounds.width
    }

    private func fitToWidth() {
        guard let page = currentPage ?? document?.page(at: 0) else { return }
        let box = page.bounds(for: displayBox)
        let width = availableWidth
        guard box.width > 0, width > 0 else { return }

        // PDFKit lays out while scrolling and zooming. A fit belongs to a sizing
        // request, not to those passes, and a manually chosen scale must survive them.
        guard !usesCustomZoom else { return }
        let viewport = CGSize(width: width, height: bounds.height)
        guard wantsFit || wantsTopScroll || fittedViewport != viewport || fittedPageSize != box.size else { return }

        let room = max(1, width - 2 * pageMargin)
        let wanted: CGFloat
        switch fit {
        case .width: wanted = room / box.width
        case .page:
            let height = max(1, bounds.height - 2 * pageMargin)
            wanted = box.height > 0 ? min(room / box.width, height / box.height) : room / box.width
        case .actual: wanted = 1
        }
        let target = min(max(wanted, minScaleFactor), maxScaleFactor)
        fittedScale = target
        fittedPageSize = box.size
        pageBreakMargins = pageInsets
        fittedViewport = viewport
        wantsFit = false
        if abs(scaleFactor - target) > 0.002 { scaleFactor = target }

        if wantsTopScroll {
            wantsTopScroll = false
            let top = CGPoint(x: 0, y: page.bounds(for: displayBox).maxY)
            go(to: PDFDestination(page: page, at: top))
        }
    }
}

/// When a file was last written, read off the main thread: a PDF can sit on a network
/// volume, where asking costs a round trip and the main thread is the one drawing the page.
func fileModificationDate(_ url: URL) async -> Date? {
    await Task.detached(priority: .utility) { modificationDate(url) }.value
}

/// Renders the PDF as it is right now, unlocking it for display with the same passwords
/// the run would use. Read-only: the file on disk is untouched.
struct PDFPreview: NSViewRepresentable {
    let url: URL
    let passwords: [String]
    var annotator: Annotator?
    var fit: PageFit = .width
    var appearance: PDFReadingAppearance = .normal
    var presentation = false
    /// Open at this page, one-based. For a citation, which is about one page rather than
    /// about the document: opening its book at the front and leaving you to find p. 108
    /// is most of the work the citation was supposed to save.
    var page: Int?
    /// Finder-opened reader windows have one PDF and no collection to move through. The
    /// main reader supplies the collection's existing step function.
    var onDocumentSwipe: ((Int) -> Void)?
    /// Presentation can handle arrow keys inside a reader window that has no library
    /// command monitor of its own.
    var onPageStep: ((Int) -> Void)?
    /// The main reader uses this to select a mark in its Notes tab when the page is clicked.
    var onMarkClick: ((CGPoint) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(annotator: annotator) }

    func makeNSView(context: Context) -> FitWidthPDFView {
        let view = FitWidthPDFView()
        view.onDocumentSwipe = onDocumentSwipe
        view.onMarkClick = onMarkClick
        view.onPageStep = onPageStep
        view.presentation = presentation
        // An NSView does not clip its content to its own bounds, so a PDF squeezed by the
        // pane beside it went on drawing at the width it had a moment ago -- straight over
        // the inspector. SwiftUI's own `.clipped()` cannot fix that: the page is a real
        // AppKit view, not something SwiftUI rasterises.
        view.clipsToBounds = true
        // autoScales fits the whole page and centres it, which is the opposite of what a
        // page of text wants.
        view.autoScales = false
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        // A sheet of paper on a desk, rather than ink printed on the window. The shadow
        // and the margin are what say where the page ends, which matters most on a scan
        // whose own paper is off-white and on a figure that runs to the trim.
        view.pageShadowsEnabled = true
        view.pageBreakMargins = view.pageInsets
        // Not `.underPageBackgroundColor`, which is very nearly white: against it a page
        // has no edge, and the shadow has nothing to fall on.
        view.backgroundColor = Self.canvasColor(for: appearance)
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.selectionChanged),
            name: .PDFViewSelectionChanged, object: view
        )
        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.fileRewritten(_:)),
            name: .pdfRewritten, object: nil
        )
        return view
    }

    func updateNSView(_ view: FitWidthPDFView, context: Context) {
        update(view, coordinator: context.coordinator)
    }

    func update(_ view: FitWidthPDFView, coordinator: Coordinator) {
        // What the view is showing is not the whole answer any more: a load can be in
        // flight, and SwiftUI calls this again for reasons that have nothing to do with
        // the file. The coordinator remembers what was asked for, so the same file is
        // never read twice over and A -> B -> A does not end up showing B.
        view.onDocumentSwipe = onDocumentSwipe
        view.onMarkClick = onMarkClick
        view.onPageStep = onPageStep
        view.backgroundColor = Self.canvasColor(for: appearance)
        view.presentation = presentation
        // Set before the early return: the fit changes far more often than the file, and
        // reading a different document is not what a zoom menu is asking for.
        view.fit = fit
        // Kept current for the re-read after a rewrite: a password set or typed since the
        // file was opened is the one that will open it next.
        coordinator.passwords = passwords
        if coordinator.wanted == url, let page, coordinator.shown != page {
            coordinator.shown = page
            Self.go(view, to: page)
        }
        let previousAnnotator = coordinator.annotator
        let changedAnnotator = coordinator.annotator !== annotator
        if changedAnnotator {
            coordinator.annotator?.detach()
            coordinator.annotator = annotator
            if coordinator.wanted == url, view.document != nil {
                annotator?.attach(view, url: url)
            }
        }
        guard coordinator.wanted != url else { return }

        // Parsing a document is not free: a two-hundred-page thesis takes the better part
        // of a tenth of a second, and doing it here held the main thread for exactly that
        // long on every move through the list. It is read off the main thread instead, and
        // a load that lands after the selection has moved on is dropped rather than drawn
        // over the file now selected.
        let wanted = url
        coordinator.annotator?.detach()
        view.document = nil
        coordinator.generation &+= 1
        let generation = coordinator.generation
        coordinator.wanted = wanted
        coordinator.shown = nil
        let passwords = passwords

        Task { @MainActor in
            await previousAnnotator?.finishSaving()
            guard coordinator.generation == generation else { return }
            let loaded = await PDFPreview.load(url: wanted, passwords: passwords)
            guard coordinator.generation == generation, coordinator.wanted == wanted else { return }
            guard let document = loaded.document else {
                // Nothing to show and nothing to remember: a later pass should be free to
                // try this file again rather than treat it as already handled.
                coordinator.wanted = nil
                coordinator.annotator?.reportOpenFailure(wanted)
                return
            }
            view.document = document
            coordinator.loadedDate = loaded.date
            coordinator.passwords = passwords
            coordinator.watchForRewrites(of: view)
            // After the document, not before it: PDFView drops the setting when a
            // document is assigned, which is why the page had a margin and no shadow.
            view.pageShadowsEnabled = true
            if let page {
                coordinator.shown = page
                Self.go(view, to: page)
            } else {
                view.showFromTop()
            }
            coordinator.annotator?.attach(view, url: wanted)
            // The reader's local key monitor deliberately lets arrows continue down the
            // responder chain. Make the PDF canvas that responder so scrolling and text
            // selection work from the keyboard without first clicking the page.
            view.window?.makeFirstResponder(view)
        }
    }

    static func dismantleNSView(_ view: FitWidthPDFView, coordinator: Coordinator) {
        coordinator.generation &+= 1
        coordinator.watch?.invalidate()
        coordinator.watch = nil
        if coordinator.annotator?.view === view { coordinator.annotator?.detach() }
        NotificationCenter.default.removeObserver(coordinator)
    }

    /// White-on-black inverts the hosted PDF view, including its canvas. Start that canvas
    /// light so inversion leaves the page black on a dark grey surround.
    ///
    /// A wash covers the canvas too, and for once that is the wanted answer: sepia carries
    /// the desk along with the paper, so the page keeps an edge and a shadow to fall on
    /// without a warm surround having to be named here and kept in step by hand.
    static func canvasColor(for appearance: PDFReadingAppearance) -> NSColor {
        if appearance == .whiteOnBlack { return srgb(232, 232, 235) }
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? srgb(28, 28, 30) : srgb(232, 232, 235)
        }
    }

    /// Turns to a page, one-based and clamped, at the top of it.
    private static func go(_ view: PDFView, to number: Int) {
        guard let document = view.document, document.pageCount > 0,
              let page = document.page(at: min(max(number, 1), document.pageCount) - 1)
        else { return }
        view.go(to: PDFDestination(page: page,
                                   at: CGPoint(x: 0, y: page.bounds(for: .mediaBox).maxY)))
    }

    /// Carries a document back from the thread that parsed it, along with what the file
    /// said at the moment it was read. `PDFDocument` is not `Sendable`, and nothing else
    /// touches this one until the hop is done.
    private struct Loaded: @unchecked Sendable {
        let document: PDFDocument?
        let date: Date?
    }

    private static func load(url: URL, passwords: [String]) async -> Loaded {
        await Task.detached(priority: .userInitiated) {
            // Read before parsing: a file rewritten between the two is then remembered as
            // older than it is, which costs one re-read rather than leaving the reader on
            // a version nobody has any more.
            let date = modificationDate(url)
            let document = PDFDocument(url: url)
            if document?.isLocked == true {
                for password in passwords where document?.unlock(withPassword: password) == true {
                    break
                }
            }
            return Loaded(document: document, date: date)
        }.value
    }

    /// Re-reads the open file when something else has written it, staying on the page the
    /// reader is on.
    ///
    /// A paper recompiled from its source, a scan re-exported, a download finished over
    /// the top of itself: the path does not change, so nothing about the view's own state
    /// says the pages it holds are last week's.
    @MainActor
    static func refreshIfChanged(_ view: FitWidthPDFView, coordinator: Coordinator) {
        guard !coordinator.refreshing, view.document != nil, let url = coordinator.wanted
        else { return }
        // Marks still waiting to be written would be lost by re-reading, and the write
        // that follows them is this app's own doing rather than news from elsewhere.
        guard coordinator.annotator?.hasUnwrittenMarks != true else { return }
        coordinator.refreshing = true
        let generation = coordinator.generation
        let passwords = coordinator.passwords
        Task { @MainActor in
            defer { coordinator.refreshing = false }
            let date = await fileModificationDate(url)
            guard coordinator.generation == generation, coordinator.wanted == url,
                  let date, date != coordinator.loadedDate
            else { return }
            coordinator.loadedDate = date
            // A save of this reader's own lands on the file as surely as another app's
            // write does, and re-reading after it would throw away the scroll position
            // for a document already on screen.
            guard date != coordinator.annotator?.writtenDate else { return }
            let resume = view.currentPage.map { view.document?.index(for: $0) ?? 0 }.map { $0 + 1 }
            let loaded = await load(url: url, passwords: passwords)
            guard coordinator.generation == generation, coordinator.wanted == url,
                  let document = loaded.document
            else { return }
            coordinator.loadedDate = loaded.date ?? date
            coordinator.annotator?.detach()
            view.replaceDocument(with: document)
            view.pageShadowsEnabled = true
            coordinator.annotator?.attach(view, url: url)
            if let resume {
                coordinator.shown = resume
                go(view, to: resume)
            }
        }
    }

    final class Coordinator: NSObject {
        var annotator: Annotator?
        @MainActor var generation = 0
        /// The file the view should end up showing, so a slower load of the file before it
        /// can tell that it is no longer wanted.
        @MainActor var wanted: URL?
        /// The page it was last turned to, so asking for the same one twice does not
        /// scroll it back there while somebody is reading around it.
        @MainActor var shown: Int?
        /// What the file said when it was read, so a rewrite of it can be told from the
        /// same bytes being asked about again.
        @MainActor var loadedDate: Date?
        /// The passwords the file was opened with, so re-reading it does not need the
        /// view struct that supplied them.
        @MainActor var passwords: [String] = []
        @MainActor var watch: Timer?
        /// The page the timer asks about. Weak: the timer is invalidated with the view,
        /// and a poll must never be what keeps a closed reader alive.
        @MainActor weak var watched: FitWidthPDFView?
        @MainActor var refreshing = false
        init(annotator: Annotator?) { self.annotator = annotator }

        /// Polls the open file for a rewrite.
        ///
        /// FSEvents would be the tighter answer, but the reader opens files from anywhere,
        /// including outside every watched folder, and one stat off the main thread every
        /// second and a half is cheaper than a stream per open document.
        @MainActor func watchForRewrites(of view: FitWidthPDFView) {
            watched = view
            guard watch == nil else { return }
            // A target and a selector rather than a closure: the timer's closure is
            // `@Sendable`, and neither the coordinator nor the page it watches is.
            watch = Timer.scheduledTimer(timeInterval: 1.5, target: self,
                                         selector: #selector(checkForRewrite),
                                         userInfo: nil, repeats: true)
            // Lets the system fold these wakeups in with others rather than waking for each.
            watch?.tolerance = 0.5
        }

        @MainActor @objc private func checkForRewrite() {
            guard let watched else { return }
            // A page nobody can see, minimised or behind another window or on another Space,
            // has nothing to keep current; the first tick after it is seen again catches up.
            if let window = watched.window, !window.occlusionState.contains(.visible) { return }
            PDFPreview.refreshIfChanged(watched, coordinator: self)
        }

        @objc func fileRewritten(_ note: Notification) {
            guard let url = note.object as? URL else { return }
            Task { @MainActor in
                guard url.resolvingSymlinksInPath() == wanted?.resolvingSymlinksInPath() else { return }
                checkForRewrite()
            }
        }

        @objc func selectionChanged() {
            Task { @MainActor in annotator?.selectionChanged() }
        }
    }
}

/// Which panel the inspector's bottom pane shows.
enum InspectorPanel: String, CaseIterable, Identifiable {
    case details, rename, notes, bibtex
    var id: String { rawValue }

    var label: String {
        switch self {
        case .details: return "Info"
        case .rename: return "Rename"
        case .notes: return "Notes"
        case .bibtex: return "Cite"
        }
    }
}

/// What the file says about itself, under the actions that act on it.
///
/// Only what exists is shown. A grid of mostly-empty rows would push the useful line off
/// the bottom, and an absent field is not worth a row saying so.
struct MetadataPanel: View {
    let item: Item
    let excerpt: String?
    /// Tagging where the file is actually being looked at. It was reachable only by
    /// right-clicking a row, which is not somewhere anyone looks for it.
    var tags: TagActions = .none
    /// Opens this document in the reader. The shelf shows no page, so this is the way in.
    var read: (() -> Void)?

    /// How far in the reader got last time, read from the library rather than from the
    /// page, since the shelf has no page open.
    @State private var position: ReadingPosition?
    var livePage: Int? = nil
    var livePageCount: Int? = nil
    /// Which reading projects this document is filed under.
    @State private var projects: [String] = []

    var body: some View {
        panel.task(id: item.key) { await loadPosition() }
    }

    private func loadPosition() async {
        position = nil
        projects = []
        guard let library = Library.shared else { return }
        let path = item.currentURL.resolvingSymlinksInPath().path
        guard let record = try? await library.document(atPath: path) else { return }
        position = try? await library.readingPosition(forDocument: record.id)
        projects = ((try? await library.projects(containingDocument: record.id)) ?? [])
            .map(\.name)
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: Space.roomy) {
            heading
            group("File", rows: fileRows)
            group("Reading", rows: readingRows)
            opening
        }
        .padding(.top, Space.hair)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// What the book calls itself, in its own voice, with the tags under it.
    private var heading: some View {
        VStack(alignment: .leading, spacing: Space.tight) {
            Text(title)
                .font(Face.page)
                .fontWeight(.semibold)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            if let author = item.documentInfo["Author"], !author.isEmpty {
                Text(author)
                    .font(Face.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            TagStrip(actions: tags)
        }
    }

    private var title: String {
        let stated = item.documentInfo["Title"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let stated, !stated.isEmpty { return stated }
        return (item.currentFilename as NSString).deletingPathExtension
    }

    /// One labelled group, drawn only when it has something to say. An absent field is
    /// not worth a row saying so.
    @ViewBuilder
    private func group(_ label: String, rows: [(String, String)]) -> some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: Space.tight) {
                Text(label)
                    .font(Face.section)
                    .foregroundStyle(.secondary)
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 3) {
                    ForEach(rows, id: \.0) { name, value in
                        GridRow {
                            Text(name)
                                .font(Face.caption)
                                .foregroundStyle(.secondary)
                                .gridColumnAlignment(.trailing)
                            Text(value)
                                .font(Face.caption)
                                .lineLimit(3)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        }
    }

    private var fileRows: [(String, String)] {
        var rows: [(String, String)] = [("Name", item.currentURL.lastPathComponent)]
        let folder = (item.relativePath as NSString).deletingLastPathComponent
        rows.append(("Where", folder.isEmpty
                     ? item.root.lastPathComponent
                     : item.root.lastPathComponent + " / " + folder.replacingOccurrences(of: "/", with: " / ")))
        let size = [
            item.byteCount.map { formattedBytes($0) },
            item.pageCount.map { counted($0, "page") },
        ].compactMap { $0 }.joined(separator: " · ")
        if !size.isEmpty { rows.append(("Size", size)) }
        if let modified = item.modifiedDate {
            rows.append(("Added", modified.formatted(date: .abbreviated, time: .omitted)))
        }
        rows.append(("Status", item.status.rawValue.capitalized))
        return rows
    }

    private var readingRows: [(String, String)] {
        var rows: [(String, String)] = []
        // While the page is visible, the PDF view is the source of truth. The library
        // position is intentionally debounced, so reading it here made the inspector
        // lag behind the page by up to a second.
        if let livePage, let livePageCount, livePage > 1, livePage < livePageCount {
            let percent = (livePage - 1) * 100 / (livePageCount - 1)
            rows.append(("Progress", "page \(livePage) of \(livePageCount) · \(percent)%"))
        } else if let position, position.isInProgress {
            let percent = position.fraction.map { " · \(Int($0 * 100))%" } ?? ""
            let total = position.pageCount.map { " of \($0)" } ?? ""
            rows.append(("Progress", "page \(position.page)\(total)\(percent)"))
        }
        if !projects.isEmpty {
            rows.append(("Projects", projects.joined(separator: ", ")))
        }
        return rows
    }

    /// The first words of the document, or the reason there are none.
    @ViewBuilder
    private var opening: some View {
        if let excerpt, !excerpt.isEmpty {
            Text(excerpt)
                .font(Face.caption)
                .foregroundStyle(.secondary)
                .lineLimit(4)
                .textSelection(.enabled)
                .padding(Space.step)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: Metric.control))
                // Keep stale/oversized text from painting over the actions below it.
                // `lineLimit` controls layout, but hosted inspector content still needs a
                // hard visual bound when SwiftUI receives a very long PDF text layer.
                .frame(maxHeight: 88, alignment: .top)
                .clipped()
        } else if item.status == .locked {
            Label("Locked, so nothing inside can be read", systemImage: "lock.fill")
                .font(Face.caption)
                .foregroundStyle(.secondary)
        }
    }

}

// MARK: - Status
