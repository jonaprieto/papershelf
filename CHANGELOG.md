# Changelog

All notable changes to PaperShelf are recorded here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versions are plain semantic
numbers rather than dates.

## [1.24.0] - 2027-01-01

### Added

- The bar over a selection, and the page's right-click menu, underline the selection in
  any highlighter colour.
- The notes panel corrects the spelling and grammar of every note in a paper, with the AI
  provider set in Settings. It asks first, leaves each reply line as it was written, and
  Undo takes a correction back.
- A reply, or a note being edited, can be dictated: the microphone sits beside Save.

### Changed

- Return keeps a note being written or edited. Shift-Return starts a new line in it.
- The marking bar sits beside the selected lines in a reader window and in a split view,
  as it already did in the library.

### Fixed

- J and K type into Find. In a reader window, so do H, L, N and the digits, in Find and in
  the search over the notes; the window used to answer those keys itself.
- A mark made just before quitting is written before the app goes away, and a write that
  failed is tried again rather than forgotten.
- The command palette searches the paper after a pause in the typing rather than on every
  letter, the notes list no longer visits the disk once per mark, and a text search asks
  the library only which papers have been read.
- The MCP tools refuse input they used to misread: a number for `pages`, a range with no
  first page, `true` for a bookmark id, a blank bookmark label or highlighter meaning, a
  file that is not a PDF, and a paper whose file is gone. A highlight profile that cannot
  be read is left alone rather than replaced with the defaults. Marks are written through
  a symbolic link, a deleted note changes the revision, and `ping` is answered.

## [1.23.1] - 2026-12-16

### Fixed

- Two marks in one PDF no longer share a short id. Where six characters would name both,
  each shows a longer id ending in those six, and the six alone are refused with both
  longer ids named rather than taken to mean either.
- A link to a paper inside a source, such as a build's PDF linked beside the project, no
  longer stops the app at launch. The paper is listed once, where it is.

## [1.23.0] - 2026-12-16

### Added

- Each mark in the notes list shows a short id, such as `#ilg0cs`, so a note can be named in
  a conversation. The highlight tools list it as `short_id` and take it wherever they take
  a mark's id.
- A note takes replies. Each reply goes under the note with who wrote it and when, in the
  note's own text, so every PDF reader shows the whole thread.
- A double click on a note in the notes list opens it for editing.
- A right click on a note copies the note, the passage or its id, edits it, replies to it,
  hands it to ChatGPT, or deletes the mark.

### Fixed

- The badge PDFKit draws beside a highlight with a note no longer covers the words after
  it. It shows only while the pointer is on that highlight.
- Highlighter colours name themselves as soon as they are pointed at in the bar over a
  mark, the reader window's bar and the split view's bar, rather than after the system
  tooltip's delay.

## [1.22.0] - 2026-11-26

### Added

- The command palette lists Undo, the library, About and the file in front, so every
  command is a line in one palette or the other.
- The palette deletes the selected mark, and exports, copies or opens a paper's notes.
- The palette adds a folder, PDF or project, clears the search and filters, asks the model
  for every pending name, trashes spare copies of identical files, and copies or saves the
  bibliography as BibTeX or Markdown.

### Changed

- Opening the app in List view with no saved plan reads the shelf, rather than stopping on
  a screen that asks to show the papers.

### Fixed

- Opening a paper no longer crashes the app when the AI key comes from your shell's
  `.zshrc`. The key is now looked up without holding up the window.
- A paper opened from Finder brings up no library window until one is asked for, and the
  library, when asked for, shows its sources rather than an empty shelf.
- Command-K inside a project opens the palette over the project, and leaves it only once a
  line is chosen.
- A reader opened from Finder answers the keys its commands are bound to, and the number
  keys recolour a selected mark there.
- Clearing filters from the palette also turns off List view's undecided-only switch.
  Shortcuts for Add Source, New Project and Clear Filters work on an empty shelf, and Copy
  and Save BibTeX work in a narrow window.
- The palette offers no AI batch while AI has no key to answer with.
- Undo, Delete Selected Mark and the notes commands in the palette act on the pane and
  paper they were asked from.

## [1.21.0] - 2026-11-20

### Added

- The notes list answers the keys the page does: H, J, K and L move between marks, E edits
  or adds a note, Shift-Return keeps it, D deletes the mark and R changes what it means.
- Shift-H and Shift-L move the keys between the panes: outline, page and notes.
- Each mark in the notes list says where it stands, as (10/23).
- The reader's bar names the paper's author and date, its size, when the file last
  changed, and the PaperShelf build, dropping the least needed first as the window
  narrows.
- Settings > Notes takes the name your marks are signed with. It was always your account's
  full name.
- A mark in the notes file names its printed page where that differs from the PDF's own
  page number.

### Changed

- Papers opened from Finder or a terminal join the reader in front as tabs, rather than
  each opening a window of its own.
- A note in the notes list is drawn in the main text colour with a little more space
  between lines, so it reads as easily as the passage it is about.
- A mark's page, author and date sit on one line under its note, with its buttons at the
  end of that line, and the year is left out for this year's marks.
- The note editor grows with the note.

### Fixed

- A highlight's quotation in the notes file keeps to the lines that were marked. A word on
  the line above or below whose glyph box grazed the mark was quoted with it.
- Adding or editing a mark from an assistant returns that mark, even where another mark
  sits on the same passage with the same bounds. It could hand back the other one's id.
- Command-B in a reader opened from Finder folds its outline, and Shift-Command-B its
  notes. The first folded the library's sidebar in a window behind it, and the second did
  nothing anybody could see.

## [1.20.1] - 2026-11-11

### Added

- An assistant connected through the MCP server can mark a paper. `add_highlight`
  highlights, underlines or strikes out a passage on a page, with a note if wanted;
  `update_highlight` rewrites a mark's note or colour; `remove_highlight` takes it off.
  `list_highlights` gives every mark the id these take. Marks are written into the PDF the
  way the reader writes its own, and a paper open in the reader shows them. The passage is
  found however its spacing, line breaks and hyphens fall, a passage that appears twice on
  the page is refused rather than guessed at, and an encrypted PDF is left alone.
- `list_highlights` says when each mark was made or last changed, who made it, and what
  its colour means.
- Every mark says who made it. The reader signs its marks with your name, an assistant
  signs with its own (the client's name, or one it gives), and marks from other apps keep
  theirs, in the PDF's standard author field. The notes rail and the notes file name the
  writer of any mark that is not yours.
- A highlighter can be added from the bar beside a selection: pick a colour, say what it
  means, and the selection takes it. `add_highlighter` does the same from an assistant.
- The Notes panel has a search field that narrows the list to marks whose passage or note
  contains the text. The Find bar lists matching notes among the PDF's own matches, and
  choosing one turns to its mark.
- The first screen links to Settings > Integrations, where an assistant is connected.

### Changed

- A mark whose colour is none of your highlighters, one made in another app usually, is
  called a Note, in purple, rather than a Highlight nobody named.
- A notes file keeps its bookkeeping out of sight. The PaperShelf version and date, the
  PDF's path, when each mark was made and its colour are HTML comments, so rendered
  Markdown shows the title, quotations, notes and meanings only, and Settings > Notes
  chooses which of the four a file carries. Exported notes follow the same choices.
- The README and the website lead with what PaperShelf does, and say which tools can
  change files.

### Fixed

- Find can be put away. Its close button and Escape left the rail showing an empty search
  whenever the paper had a table of contents; they now give the rail back as it was before
  Find opened it, hidden if it was hidden. ⌘F and the magnifier close Find as well as open
  it.
- Clicking the badge beside a mark with a note opens the notes rail on that mark, where the
  note can be read, edited or removed, instead of PDFKit's popup, whose Done button could
  not be read.
- v1.20.0 was tagged and never built, and nothing was published under it. A test of the
  note badge expected PDFKit to draw one on the macOS 26 release runner, where it does
  not. v1.20.0's changes are in this release.

## [1.19.1] - 2026-11-10

### Added

- ⌘= and ⌘- zoom the page. They are in the View menu too, so a PDF opened from Finder has
  them, and the palette finds them.
- H, J, K and L scroll the page being read: J and K four lines a press, H and L sideways
  on a page wider than the window. While reading, Shift-J and Shift-K move between files,
  which J and K still do everywhere else.
- The page bar has a menu for the page colour beside the page size, and the palette
  chooses page colours and themes by name. The setting is called Page colour everywhere.
- The inspector can be hidden from a button in its own header, which stays at every width.

### Changed

- A PDF opened from Finder presents when its window goes full screen, as the presentation
  button does, and leaving full screen gives the reading layout back. Its title names the
  folder the file is in, so the Dock's menu tells three `main.pdf` apart.

### Fixed

- The note editor opens in the notes list beside the passage it is about, under its mark
  or where the new highlight will be filed, instead of above every mark and out of sight.
- v1.19.0 was tagged and never built, and nothing was published under it. On the macOS 26
  release runner J and K did not scroll, because PDFKit's line scroll runs the other way
  there, and with scroll bars always shown a page fitted to the width sat four points off
  its margin. Both are fixed here, and v1.19.0's changes are in this release.
- ⌃⌘F presents from a PDF opened from Finder, where it did nothing. View > Presentation
  Mode carries it.
- A page fitted to the width no longer slides sideways, and turning a page with the arrows
  keeps the view where it was across. A slide fitted to a full-screen window had some 170
  points to move into, and the down arrow jumped it to its left edge.
- The page follows a PDF rebuilt by another program, a LaTeX build for one, and keeps its
  zoom when it does. One highlight no longer stops it following for as long as the paper
  stays open.
- The shelf reads a paper rewritten where it stands instead of showing the first
  version's pages, size, dates, excerpt and cover, and `read_document` reads it again
  instead of serving its old text.
- A negative limit no longer ends the MCP server, and `search_documents` says how far a
  text search reads.
- A PDF opened from Finder uses its project's highlight meanings in its colours as well as
  in its notes.
- The library and a reader fit a column handed out by a tiling window manager: the library
  down to 360 points, a reader to 400.
- The gap between pages stays small at reading zoom, and the sidebar starts directly under
  the toolbar.

### Performance

- The palette searches a document once for each thing typed. One render searched a
  300-page book 25 times.
- Indexing a long book no longer recounts its text on every page, `list_project_documents`
  counts unread papers without reading them, and dates and page ranges keep their
  formatters.

## [1.18.0] - 2026-10-26

### Added

- Open a PDF from the File menu (⌘O), in a window of its own the way a double-click in
  Finder opens one, and reopen one from Open Recent, which the Dock's menu shares.
- ⌘K over a PDF opened on its own searches that PDF: its passages and pages, its
  highlighters, notes, bookmarks and print, and the library's other papers, each opening
  in a window of its own. It used to open the library window instead, pointed at the
  paper's folder. The reader's bottom bar shows the palette's key and how many marks the
  paper has.
- Lock a PDF with a password, or take its password off, from the File menu or the palette.
  Marks still waiting are written into it first, and the file is replaced only once the
  new one is complete. A password set this way is kept until PaperShelf quits and is
  written down nowhere.
- Highlights and notes made in Preview, Acrobat or any other app reach the notes file once
  the paper is read. A notes file that exists is kept current wherever the paper is shown;
  a new one is written only for a paper opened to read, never for one passed in a list.
- The View menu has Appearance and PDF Contrast, which were only in the library toolbar;
  Library moves to the Window menu; and Help leads to the keyboard shortcuts and the
  palette instead of a page saying there is no help.
- A notes file says which PaperShelf wrote it and when, above its title.

### Changed

- The notes file beside a PDF is named `paper-notes.md` rather than `paper notes.md`. A
  file under the old name is renamed the next time it is written or its PDF is renamed.
- Jumping to a mark no longer selects the text under it. That selection was built from
  the mark's box and could take in words the mark never covered.
- The first screen names ⌘O and ⌘K, and no longer says originals are kept by default.

### Fixed

- A launch in the list no longer plans every PDF in the sources again, blanking the
  window and the paper open in it until it had. Last run's plan is shown at once and only
  new files are read.
- A paper opened from Finder while the library is on screen no longer closes the library,
  and opening a second paper no longer brings up an empty one.
- The notes list stays on the mark you chose instead of following the page off it, and
  clicking a highlight with the notes shut opens them on that mark.
- A locked PDF answered in its password field over the page now shows its marks, outline
  and title, which stayed empty while it was shut.
- Print reaches a file with no page on screen, from a row of the list or the BibTeX view.
- The palette's button stays in a narrow library toolbar instead of folding into the
  overflow with everything else, and the palette fits a narrow reader.
- The app builds with Swift 6.4, and the UI smoke test reads the toolbar and settings on
  macOS 27.

### Performance

- Covers are held to 96 MB as well as to four hundred, share one Core Image context, and
  a page turn in a reader opened from Finder is written to the library once, not twice.
- The library database opens off the main thread, a sort no longer re-syncs every path,
  and a page in a window nobody can see is not polled for rewrites.

## [1.17.0] - 2026-09-23

### Added

- Open a paper in a new tab, or beside the one being read, from its row's menu. The split
  button and ⌘\ now also join two panes back into one, keeping every paper open.
- Settings gain Library and Updates & logs panes, taken out of a General pane that had
  grown to ten sections.

### Changed

- Renaming no longer keeps a copy of the original by default. Turn Keep the originals on
  under Files & passwords to have them moved to a folder inside each source; a setting
  already chosen is left as it was.
- The sidebar keeps rows for All Documents and Recently Added. Reading Now, Unfiled and
  Opened are in the command palette, and take a row while they are the shelf on screen.
- The command palette lists matching documents above the folders and lists whose names
  match.

### Fixed

- The reading mode button lights whenever the page has the window, including with a paper
  open, and pressing it then goes back to the collection with every tab kept. It used to
  do nothing visible from an open paper.
- Open With names each application once. Every copy of PaperShelf on the machine was
  listed, with nothing to tell them apart.
- The view menu shows the icon of the view it is on.

## [1.16.3] - 2026-09-23

### Fixed

- Offer the papers first on a shelf nothing has read yet. The window opened on "Ready to
  run" and gave Review names, which reads every PDF's metadata, the one prominent button.
  Show the papers is the cheap read of paths and names, and naming is a job you choose on
  a shelf you can already see.
- Draw the changelog in the About window as headings, bullets and paragraphs rather than
  printing the Markdown file verbatim. Each entry is joined back into one run of text, so
  a sentence wraps to the window instead of breaking where the file happens to break.
- Wait for the armed highlighter's mark in its test rather than sleeping fifty
  milliseconds past the debounce that applies it, which is margin enough on a quiet
  machine and not on a loaded one. v1.16.2 was tagged and never built for this reason;
  nothing was published under it.

## [1.16.1] - 2026-09-22

### Performance

- Count the shelves in one walk of the collection rather than four a pass, and remember
  what each path resolves to. The sidebar's four rows each asked how many papers were on
  their list, and each question asked the filesystem to resolve every file's path: one
  pass of that column over two thousand papers measured 64 milliseconds, and a pass runs
  whenever anything in it changes.

## [1.16.0] - 2026-09-22

### Added

- Open every folder that holds a paper when a run lands, instead of the first level only.
  The papers are what the shelf is for, and they were two or three clicks away from being
  seen at all.

### Fixed

- Show the current version of a PDF that another program has rewritten. A paper recompiled
  from its source or re-exported over itself went on showing the pages the reader first
  read, because the path never changed and the path was the only thing the view watched.
  A save this reader made itself is not mistaken for that, and marks still waiting to be
  written are never re-read away.

### Performance

- Come back from a hidden sidebar without freezing the window. Hiding or showing it
  unmounts the contents and builds them again, and a `List` rebuilt that way cost about
  four tenths of a second of frozen main thread on every click of the button. The sections
  are drawn in a lazy stack instead.
- Build only the rows of an open source that are on screen. Its rows sat inside a
  `DisclosureGroup`, which builds every one of them whether or not anybody can see them:
  on a shelf of three hundred papers in one folder that was 2.8 seconds of frozen main
  thread across sixteen toggles of the sidebar, and is now none.

## [1.15.1] - 2026-09-12

### Fixed

- Borrow the folder of a paper opened from Finder when the command palette key is pressed.
  The app could never reach its own delegate, so v1.15.0 opened the palette without lending
  the folder, and asking for the Library window from its menu item, the palette or Open
  Website did not keep that window open when another paper arrived from Finder.
- Undo a mark with Undo whenever a reader is in front. The menu item stayed disabled after
  a highlight, so the key reached the page and nothing was taken back.
- Keep shortcuts working with Caps Lock on. The highlighter keys 1 to 5 silently stopped
  working, and a shortcut on an arrow key could never match.
- Stop asking the filesystem on the main thread about sources edited in Settings, opened
  documents outside every source, and the tabs restored at launch. A network volume that
  has stopped answering no longer holds the window, and editing the sources keeps a folder
  that cannot be reached right now instead of dropping it.
- Keep the test suite out of the real support folder. A full run rewrote the highlight
  profile and appended to the diagnostics log beside the library. Saved web articles
  also follow `PAPERSHELF_SUPPORT_PATH` now.
- Run the UI smoke test against a sandboxed copy of the app with its own identity, library
  and support folder, and find the command palette button in the toolbar's overflow menu
  when a narrow or tiled window hides it there.
- Sign release builds with the entitlement note dictation needs, so a notarized build keeps
  its microphone access, and set up the release keychain the way codesign expects.

### Performance

- Rescan only the files and folders the watcher saw change, instead of every folder of
  every source. A source that is also a working tree no longer costs a full walk for every
  burst of changes.

## [1.15.0] - 2026-09-12

### Added

- Open a paper from Finder and press the command palette key to stand the window in that
  paper's folder for the session. The folder is borrowed rather than chosen: it is never
  saved as a source, the sidebar says so and gives your own back in one click, and any
  edit to the sources ends it.
- Take back the last change to a document's marks with Undo. Highlighting, deleting a
  mark, recolouring one and editing its note are all covered; clearing every mark keeps
  its confirmation and stays outside it. Undo follows focus, so it still takes back a
  decision in the plan when the page is not what you are looking at.
- Leave out what Git ignores when scanning a source, so build output and vendored copies
  no longer arrive as papers.
- Show available releases and completed local builds beside the running version. Check
  manually from the app menu, About, Settings or command palette. Release builds check
  daily by default; development builds use manual remote checks. Keep cached results and
  distinguish failed checks from a verified current release.
- Identify each completed app bundle by its channel, build ID and build time. Preserve
  the running identity across local rebuilds, and verify staged apps before replacement.
- Suggest subject tags for the current PDF with the configured model, review and edit
  them before saving, and browse a library-wide tag cloud with document counts.
- Turn off AI features in General settings to hide model tools, cancel pending requests,
  and block assistant handoffs and MCP access. Reading, notes, search and citation metadata
  remain available. Configure local model servers with separate local credentials.
- Navigate websites, save versioned reading copies and web archives, and cite page-supplied
  metadata with the source URL and capture date. Saved articles use the PDF reader's notes,
  highlights, search and split panes. Reopening the live page and freezing again retains
  the old annotated version.
- Ask the configured API provider about a passage, a mark or all notes without requiring
  the ChatGPT application.

### Fixed

- Ask whether a source is reachable off the main thread and with a deadline. A network
  volume that has stopped answering no longer freezes the window for the length of its
  mount timeout, and a folder that cannot be reached is kept out of the scan, the watcher
  and the shelf until it answers again.
- Open a folder asked for from the sidebar, instead of narrowing to it and leaving its
  rows folded.
- Say a plan row's state once rather than twice, and make the line under a filename state
  a pending rename instead of claiming the file is already named correctly.
- Keep a document's identity steady while a run renames it. It was derived in a way that
  answered differently once the file had moved, which is what the library holds a paper's
  tags, notes, reading position and project membership against.
- Point the diagnostics log and run cache elsewhere with PAPERSHELF_SUPPORT_PATH, so a run
  against a scratch collection stops writing beside the real one.
- Keep manual PDF zoom and reading position through scrolling, page changes and routine
  interface updates. Show the custom zoom percentage, and let an explicit fit action
  restore automatic sizing even when that same fit mode was selected before zooming.
- Simplify the command palette footer with clear keycaps and an action label for the
  selected result. Add Normal mode to leave presentation or native full screen.
- Run Fit page, Fit width, Actual size and page navigation from the command palette,
  and assign them custom shortcuts. Show every matching command in the `>` list.
- Keep Review renamings compact in the toolbar. Rename the current file from the
  command palette or its context menu, with an explicit Apply this name action.
  Save annotations before renaming, keep repeated renames on the current file, and
  leave failed operations selected for correction.
- Keep menu shortcuts, hover tooltips and rename key labels aligned with custom
  bindings. Detect alternate-key conflicts, and let N add a reader note instead of
  advancing to the next file. Standalone readers use the configured mark and find keys.
- Remove successfully trashed PDFs from the shelf and open readers as soon as Apply
  finishes. Save pending annotations before moving them, and forget their library
  locations instead of indexing the copies in Trash.
- Keep a compact command-palette button beside the website and highlighter controls.
  Restore toolbar help and add tooltips to reader, tab, search, naming and settings actions.
- Simplify notes export and file actions, align saved-website details, and keep the web
  highlighter compact. Wait for equations and fonts before capture, and retain refreshed
  citation metadata and revision dates without altering older versions.
- Reflow long websites onto A4 PDF pages with margins instead of saving one tall strip.
- Show the note editor from the reader toolbar and command palette.
- Keep the split inspector attached to the clicked page instead of changing on hover.
- Accept file drops in the single reader, drag tabs between panes, and enlarge tab close
  targets. Add selection highlighting, copying and notes to the reader context menu.

### Performance

- Work out a document's identity once instead of on every read. It resolved symlinks, so
  every read was a filesystem call, and a card on the shelf asks for it five times to draw
  itself once.
- Hold the sidebar's narrowed and flattened tree, and the duplicates view's groups, rather
  than rebuilding them on every pass of a view body.
- Leave the watcher alone for changes no scan could find. A source that is also a working
  tree used to cost a full rescan for every burst of build output.
- Answer an unanchored ignore rule without splitting the path it was given.

## [1.14.1] - 2026-09-07

### Fixed

- Draw one tab strip for each split page, rather than a second strip across both pages.
- Return to one reader when opening a paper from the catalogue or list. Split reading stays
  an explicit action from its command, tab menu, split button, or a drop onto the reader.

## [1.14.0] - 2026-09-07

### Added

- Hold more than one document open at a time, drawn as tabs above the page. The reviewer's
  selection is a preview tab, replaced as the selection moves rather than accumulating, so
  walking a folder of two hundred files still opens nothing; Return or the new command keeps
  one. Four commands come with it, in the palette and rebindable: keep this document open in
  a tab, close this tab, next tab, previous tab. What was open comes back at the next launch.
- Read two open papers side by side. The tab menu, split control, palette, and dragging a
  library PDF into a reader all place a paper in either pane; the inspector follows whichever
  page has focus. Close all open tabs from the palette to return to the library.
- Right-clicking a file in the Sources tree opens a menu. Only folders had one, so a file
  reached an empty menu, which macOS draws as nothing at all.
- Read on sepia paper. A fourth PDF contrast beside Normal, Dark tint and White on black,
  warming the page without touching the ink, so it is worth having under a light theme as
  well as a dark one. The shelf's covers and the scripting command know it too.

### Fixed

- Keep the shelf wider than its bare floor beside the inspector. One absolute width was
  shared by every display, so a 13 inch laptop opened with a 360 point file list.
- Fold the filter bar into an overflow menu rather than drawing it over the inspector. Its
  controls could not shrink, so a running plan painted up to 305 points past the pane.
- Open a reader from Finder at a size the display can show, and reopen it where you left it.
- Draw no outline where it would be too narrow to read, rather than a sliver of one.
- Find the selected file by key instead of walking the shelf. Every walk resolved symlinks
  per file, which measured 48ms over five thousand documents on each pass.
- Hold the file list's rows instead of flattening the whole tree on every redraw.
- Make the command palette available from every window, and make the pane shortcut work from
  the focused reader as well as the catalogue.

## [1.13.0] - 2026-09-05

### Added

- Add a full-screen Presentation mode that fits each PDF page without scrolling, hides every
  panel initially, and supports optional left and right arrow page turns.
- Let the command palette teach each command's shortcut and toggle the Sidebar, Inspector,
  Notes, and Contents while presenting.

### Fixed

- Keep incomplete Find fields from filtering the document list.

## [1.12.0] - 2026-09-05

### Added

- Find text in an open PDF with ⌘F, a focused query field, every occurrence listed by page,
  keyboard selection, and Return to jump to the selected occurrence.

### Fixed

- Put Find controls in the Find panel so searching stays usable in reading mode.
- Let a stale Markdown notes companion be synchronized directly from Notes.

## [1.11.4] - 2026-09-04

### Added

- Show the timestamp for each mark, the Markdown companion's current state, and a direct
  way to open that companion from Notes.

### Fixed

- Keep a new highlight's exact selected text instead of including the rectangular gap
  around wrapped lines.
- Create a library record when bookmarking an open PDF that has not been scanned yet, so
  the Bookmarks view receives the new bookmark.

## [1.11.3] - 2026-09-02

### Fixed

- Start directly in the catalogue when catalogue view is selected, even when automatic
  previews are disabled.

## [1.11.2] - 2026-09-02

### Added

- Make the current file's BibTeX citation directly searchable in the command palette.

### Changed

- Keep PDF contrast consistent in thumbnails, pages, and the surrounding reading canvas.
- Remember the library window's layout and appearance preferences between launches.
- Keep Info actions beside the metadata they act on, and restore standard Settings window
  controls.

### Fixed

- Remove redundant filename lines under catalogue thumbnails.
- Keep the reading-mode toolbar state and source navigation in sync with the current view.
- Restore the inspector shortcut even when no file is selected.
- Make Zen mode hide every panel, fit the page to width, and restore the previous layout
  when it ends.
- Handle native trackpad swipes over a PDF as previous/next document navigation.

## [1.11.1] - 2026-09-01

### Added

- Add Finder-style context menus to catalogue PDF cards, including a recoverable Move to
  Trash action that runs through the existing Apply flow.

### Changed

- Align scoped highlight editing with Settings, including editable colours and blank fields
  that clearly inherit the library meaning.

## [1.11.0] - 2026-09-01

### Added

- Publish a focused landing page, a real catalogue screenshot, and newcomer build and
  contribution guides.
- Make the repository public with GitHub Pages and a protected release workflow.

### Changed

- Keep vendored agent skills out of the repository and remove machine-specific paths from
  tracked files.
- Center the app icon artwork and keep its geometry covered by a regression test.

## [1.10.2] - 2026-09-01

### Added

- Open the selected Catalogue or List PDF with Space in native Quick Look, and close it
  with Escape.

## [1.10.1] - 2026-09-01

### Added

- Configure PaperShelf as the macOS default PDF viewer from Settings.

### Fixed

- Make settings search keywords case-insensitive.

## [1.10.0] - 2026-09-01

### Added

- Pull live highlights and notes through MCP with revision polling, so ChatGPT can check for
  changes without receiving the same document twice.
- Read and update highlight colors and semantic meanings through MCP at library, folder,
  project, or document scope.

### Fixed

- Preserve quoted text from PDFs whose embedded font mapping makes PDFKit return mangled text.

## [1.9.0] - 2026-09-01

### Added

- Share all highlights and notes from the Notes rail with ChatGPT, either in a new
  conversation or by copying them into an existing one.
- Add quick theme and PDF contrast controls to the top toolbar.

### Fixed

- Find `OPENAI_API_KEY` from `~/.zshrc` when the app is launched outside a shell.

## [1.8.0] - 2026-09-01

### Added

- Move between PDFs with a horizontal trackpad gesture and read any PDF in a focused full-screen window.
- Choose normal, tinted, or white-on-black PDF contrast.
- Start a note directly from the note action or highlighting bar, keep selected highlights and notes in sync, and dictate notes with audio transcription.
- Keep annotations synchronized with a generated Markdown companion beside each PDF, with a preference to turn synchronization off.
- Review and apply file renamings from the command palette.
- Customize highlight meanings at library, project, or paper scope, with paper settings surviving filename changes.

### Fixed

- Preserve annotation quote text for imported PDFs and text containing Unicode punctuation or ligatures.

## [1.7.0] - 2026-09-01

### Added

- Searching the library no longer needs a file path. Asking about a topic searches every
  indexed document and comes back with quoted passages and the page each one came from.
- Every result carries an id that reading, highlighting, citing, filing and tagging all
  accept, so nothing needs a path once something has been found.
- Documents can be filed into reading projects and tagged from a conversation.
- Bibliographies can be scoped to a folder, a project, a tag, or an explicit set of
  documents.
- Duplicate copies of the same work can be found across the whole library, not only
  within one folder.
- Renaming files from a conversation, off by default behind a preference in Settings,
  Integrations. A proposal shows what would happen before anything moves; applying it
  re-checks every file and refuses the whole plan if anything changed underneath it.

### Changed

- The stored text index now records which page each passage came from, so page numbers
  in an answer are real rather than estimated. Existing documents are re-read once to
  pick this up.

### Security

- Encrypted documents open with the passwords already saved in the app. No tool asks
  anyone to type one any more.
