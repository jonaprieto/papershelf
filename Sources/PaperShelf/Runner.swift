import SwiftUI
import AppKit
import PDFKit
import UniformTypeIdentifiers
import PaperShelfCore

@MainActor
@Observable
final class Runner {
    enum Phase: Equatable { case idle, scanning, processing }

    private(set) var results: [Item] = [] { didSet { resultsToken &+= 1 } }
    /// Changes exactly when `results` does. A view that has to know whether the set it
    /// filtered last time is still the same set can compare one integer instead of two
    /// arrays. Tracked like everything else here, which costs nothing: observation is per
    /// property, so this reaches only the views that read it.
    private(set) var resultsToken = 0
    var phase: Phase = .idle
    /// Everything that changes many times a second while work runs, on an object of its
    /// own so a scan tick no longer invalidates every row on screen. See `Activity`.
    let activity = Activity()
    /// What the model has been asked and what it said, likewise. See `Identifications`.
    let ai = Identifications()

    // Written here, read by the two views that show progress. Private on purpose: these
    // are `Activity`'s properties, and a view has to read them off `Activity` to be
    // tracked against it rather than against this object.
    private var done: Int {
        get { activity.done }
        set { activity.done = newValue }
    }
    private var total: Int {
        get { activity.total }
        set { activity.total = newValue }
    }
    private var found: Int {
        get { activity.found }
        set { activity.found = newValue }
    }
    private var current: String {
        get { activity.current }
        set { activity.current = newValue }
    }
    private var absorbing: Bool {
        get { activity.absorbing }
        set { activity.absorbing = newValue }
    }
    private var lastAbsorbed: Int {
        get { activity.lastAbsorbed }
        set { activity.lastAbsorbed = newValue }
    }
    private var showingCached: Bool {
        get { activity.showingCached }
        set { activity.showingCached = newValue }
    }
    private var guesses: [String: BookGuess] { ai.guesses }

    var lastRunWasDry = true
    private(set) var lastApplyCount = 0
    /// When the results on screen were produced. Nil before the first run.
    var builtAt: Date?
    /// Snapshot of the inputs the current results were produced from.
    var fingerprint = ""
    /// Keyed by `Item.key`.
    private(set) var decisions: [String: Decision] = [:]

    // Derived state is cached rather than recomputed. A view body runs constantly, and
    // filtering a list of a hundred thousand results on every pass is what turns a large
    // folder from slow into unusable.
    private(set) var tree: [Node] = []
    private(set) var statusCounts: [(Status, Int)] = []
    private(set) var bib: [BibEntry] = []
    private(set) var bibByItem: [String: BibEntry] = [:]
    private(set) var bibLoading = false
    private var bibStale = true
    private var bibGeneration = 0
    private var bibTask: Task<Void, Never>?
    /// One entry per undoable step. A step can touch many files, so each holds the
    /// decisions exactly as they were before it ran.
    private var undoStack: [[(key: String, decision: Decision?)]] = []

    var canUndo: Bool { !undoStack.isEmpty }
    private(set) var confirmedCount = 0
    private(set) var appliedCount = 0
    /// Bumped whenever the suggested names change without the list itself changing.
    private(set) var revision = 0
    private(set) var skippedCount = 0
    private(set) var deletedCount = 0
    private(set) var movedCount = 0

    /// Indices into `results`, grouped by containing folder, so folder questions cost the
    /// size of one folder rather than a scan of everything.
    private var byFolder: [String: [Int]] = [:]
    private var indexByKey: [String: Int] = [:]
    private var ancestorsByKey: [String: [String]] = [:]
    /// Only ever sweeps forward, so walking the whole stack is linear overall rather than
    /// quadratic. Reopening a file earlier in the list pulls it back.
    private var cursor = 0

    private(set) var duplicates: [DuplicateGroup] = [] { didSet { duplicatesToken &+= 1 } }
    /// As `resultsToken`, for the duplicate groups. A check finishing does not touch
    /// `results`, so nothing derived from the results would otherwise know the groups had
    /// arrived (see `DuplicatesFilter`).
    private(set) var duplicatesToken = 0
    /// A burst that arrived while another was being absorbed (see `absorbChanges`).
    private var deferredAbsorb: AbsorbRequest?
    /// `Item.key` to the kind of duplicate it is, for the badge on a row or card.
    private(set) var duplicateKind: [String: DuplicateGroup.Kind] = [:]
    private(set) var findingDuplicates = false
    /// Whether a comparison has been run, so "none found" reads differently to "not asked".
    private(set) var duplicatesChecked = false

    private var jobs: [Job] = []
    /// The current scan/apply task. A new source or run replaces it instead of letting two
    /// detached walks compete for the same SSD.
    private var workTask: Task<Void, Never>?
    private var workGeneration = 0
    private var searchTask: Task<Void, Never>?
    private var searchGeneration = 0
    /// The text indexer, which runs beside everything else rather than instead of it: a
    /// shelf stays usable while its documents are being read. See `TextIndexing.swift`.
    var indexTask: Task<Void, Never>?
    var indexGeneration = 0
    /// How many documents in the library have text on record.
    private(set) var indexedTextCount = 0
    /// What the whole library adds up to, for the status bar. Nil until it has been asked.
    private(set) var libraryTotals: LibraryTotals?

    func setIndexedTextCount(_ count: Int) { indexedTextCount = count }


    var busy: Bool { phase != .idle }
    var reviewed: Int { confirmedCount + appliedCount + skippedCount + deletedCount + movedCount }
    var pendingCount: Int { results.count - reviewed }
    /// Every file decided. Read by the inspector's "nothing left to review" state; Apply
    /// deliberately does not wait for it, since it only ever touches what was decided.
    var allReviewed: Bool { lastRunWasDry && !results.isEmpty && pendingCount == 0 }
    /// What a batch Apply would still touch. Files already applied are done.
    var actionable: Int { confirmedCount + deletedCount + movedCount }

    func decision(for item: Item) -> Decision? { decisions[item.key] }

    func item(_ key: String) -> Item? {
        indexByKey[key].map { results[$0] }
    }

    /// Node ids of the folders a file sits under, so the tree can open itself to it.
    func ancestors(of key: String) -> [String] { ancestorsByKey[key] ?? [] }

    /// Every folder in the tree that has a paper somewhere under it, which is every folder
    /// the list can open. Read off the ancestor index rather than walking the tree again:
    /// a folder is in it exactly when some file named it as a parent.
    var folderIDs: Set<String> { Set(ancestorsByKey.values.joined()) }

    /// Recomputes every suggested name under new rules, from dates already captured.
    /// Decisions are left alone: a confirmed name is the one the user chose, and it is
    /// still what Apply will use. Reopening a file picks up the new suggestion.
    func restyle(options: Options) {
        guard lastRunWasDry, !results.isEmpty else { return }
        let snapshot = results
        let known = guesses
        // Off the main actor: at ten thousand files this is most of a second, and it runs
        // on every rule toggle. Doing it here would freeze the window each time.
        Task.detached(priority: .userInitiated) { [self] in
            let restyled = PaperShelfCore.restyled(snapshot, options: options, known: known)
            await MainActor.run {
                // A newer run may have landed while this was working.
                guard self.results.count == snapshot.count, self.lastRunWasDry else { return }
                self.results = restyled
                self.refreshBib()
                self.revision += 1
            }
        }
    }

    /// The next file still waiting, from the cursor onwards, wrapping once.
    func nextPending() -> Item? {
        var index = cursor
        while index < results.count {
            if decisions[results[index].key] == nil {
                cursor = index
                return results[index]
            }
            index += 1
        }
        index = 0
        while index < min(cursor, results.count) {
            if decisions[results[index].key] == nil {
                cursor = index
                return results[index]
            }
            index += 1
        }
        return nil
    }

    func confirm(_ item: Item, as name: String) {
        remember([item.key])
        let final = sanitizedFilename(name)
        set(.confirmed(final), for: item.key)
        note(.confirmed, for: item, detail: final == item.destinationName ? "" : "as \(final)")
    }

    func skip(_ item: Item) {
        remember([item.key])
        set(.skipped, for: item.key)
        note(.skipped, for: item)
    }

    func markForDeletion(_ item: Item) {
        remember([item.key])
        set(.deleted, for: item.key)
        note(.trashed, for: item, detail: "marked")
    }

    func move(_ item: Item, to folder: URL) {
        remember([item.key])
        set(.moveTo(folder), for: item.key)
        note(.moved, for: item, detail: "marked for \(folder.path)")
    }

    /// Drops every file that came from a source, in place. A rescan would give the same
    /// answer at the cost of walking the disk again, and everything downstream, the tree,
    /// the counts, the duplicates and the entries, is rebuilt from the results anyway.
    func removeSource(_ root: URL, fingerprint: String) {
        let path = root.resolvingSymlinksInPath().path
        func belongs(_ url: URL) -> Bool {
            let candidate = url.resolvingSymlinksInPath().path
            return candidate == path || candidate.hasPrefix(path + "/")
        }

        let survivors = results.filter { !belongs($0.root) }
        guard survivors.count != results.count else {
            self.fingerprint = fingerprint
            return
        }

        let gone = Set(results.filter { belongs($0.root) }.map(\.key))
        for key in gone {
            set(nil, for: key)
            ai.forget(key)
            // Otherwise its bytes stay in the index and a later, unrelated arrival is
            // reported as a copy of a file that is no longer being watched.
            duplicateIndex?.remove(key)
        }
        jobs.removeAll { belongs($0.root) }

        // Groups can lose members, and one survivor is no longer a duplicate of anything.
        duplicates = duplicates.compactMap { group in
            var trimmed = group
            trimmed.items.removeAll { gone.contains($0.key) }
            return trimmed.items.count > 1 ? trimmed : nil
        }
        duplicateKind = Dictionary(uniqueKeysWithValues: duplicates.flatMap { group in
            group.items.map { ($0.key, group.kind) }
        })

        finish(survivors, keepingDecisions: true)
        // The results now match the smaller selection, so the preview is current again.
        self.fingerprint = fingerprint
    }


    func reopen(_ item: Item) {
        remember([item.key])
        set(nil, for: item.key)
        if let index = results.firstIndex(where: { $0.key == item.key }) {
            cursor = min(cursor, index)
        }
    }

    private func set(_ decision: Decision?, for key: String) {
        tally(decisions[key], by: -1)
        decisions[key] = decision
        tally(decision, by: 1)
    }

    /// Records what the given keys looked like, so one step can be taken back.
    private func remember(_ keys: [String]) {
        guard !keys.isEmpty else { return }
        undoStack.append(keys.map { (key: $0, decision: decisions[$0]) })
        if undoStack.count > 200 { undoStack.removeFirst() }
    }

    func undo() {
        guard let step = undoStack.popLast() else { return }
        for (key, decision) in step { set(decision, for: key) }
        note(.edited, subject: counted(step.count, "file"), detail: "undone")
    }

    func note(_ kind: LogEntry.Kind, subject: String, detail: String = "") {
        activity.note(kind, subject: subject, detail: detail)
    }

    private func note(_ kind: LogEntry.Kind, for item: Item, detail: String = "") {
        note(kind, subject: item.relativePath, detail: detail)
    }

    private func tally(_ decision: Decision?, by delta: Int) {
        switch decision {
        case .confirmed: confirmedCount += delta
        case .applied: appliedCount += delta
        case .skipped: skippedCount += delta
        case .deleted: deletedCount += delta
        case .moveTo: movedCount += delta
        case nil: break
        }
    }

    /// Accepts every suggestion still waiting, for when reviewing thousands of files one
    /// at a time is not what you came here for.
    func confirmAllPending() {
        remember(results.filter { decisions[$0.key] == nil }.map(\.key))
        note(.confirmed, subject: "\(pendingCount) pending", detail: "all remaining")
        for item in results where decisions[item.key] == nil {
            decisions[item.key] = .confirmed(item.destinationName)
            confirmedCount += 1
        }
        cursor = results.count
    }

    func skipFolder(of item: Item) {
        let scope = (byFolder[folderPath(of: item)] ?? []).map { results[$0].key }
        remember(scope.filter { decisions[$0] == nil })
        note(.skipped, subject: folderPath(of: item), detail: "rest of folder")
        for index in byFolder[folderPath(of: item)] ?? [] where decisions[results[index].key] == nil {
            decisions[results[index].key] = .skipped
            skippedCount += 1
        }
    }

    func pendingInFolder(of item: Item) -> Int {
        (byFolder[folderPath(of: item)] ?? []).reduce(0) {
            $0 + (decisions[results[$1].key] == nil ? 1 : 0)
        }
    }

    /// Carries out one file right now instead of queueing it. Runs on the main actor:
    /// it is a single document, and doing it inline keeps the result and the row in step.
    @discardableResult
    func applyNow(_ item: Item, as name: String, options: Options) async -> Bool {
        guard !busy, let original = jobs.first(where: { $0.key == item.key }) else { return false }
        let job = original.replacingFile(with: item.currentURL)
        let trashing = decisions[item.key] == .deleted
        guard await prepareToMove(trashing || !options.dryRun ? [job] : []) else { return false }
        let done = trashing
            ? moveToTrash(job, dryRun: false)
            : process(job: job, options: options, overrideName: name)
        if done.wasTrashed {
            removeReadingFile(item.key)
            Annotator.didRemove(item.currentURL)
        } else {
            // Keep the shelf's key across repeated renames, while operations and library
            // sync use the file's current location.
            var shown = item
            shown.destination = done.destination
            shown.carriedOut = item.carriedOut || done.carriedOut
            shown.status = done.status
            shown.message = done.message
            replace(item.key, with: shown)
            if done.carriedOut { set(.applied, for: item.key) }
        }
        note(kind(for: done.status), for: item, detail: "-> \(done.destinationName)")
        moveNotesSidecar(for: done)
        // The library needs the operation report, including the destination of a file
        // that has already disappeared from the shelf.
        await syncLibrary(with: [done])
        return done.carriedOut
    }

    private func prepareToMove(_ jobs: [Job]) async -> Bool {
        guard !jobs.isEmpty else { return true }
        let generation = workGeneration
        phase = .processing
        defer { if workGeneration == generation { phase = .idle } }
        for job in jobs {
            do {
                // Detaching a reader flushes its notes. Finish that write before moving
                // the PDF so its last edits reach the file at its new location.
                try await Annotator.prepareToRemove(job.file)
            } catch {
                note(.failed, subject: job.file.lastPathComponent, detail: error.localizedDescription)
                return false
            }
            guard workGeneration == generation, !Task.isCancelled else { return false }
        }
        return true
    }

    /// Updates one row in place. The tree holds keys, so it needs no rebuilding.
    private func replace(_ key: String, with item: Item) {
        guard let index = indexByKey[key] else { return }
        // The file may have moved, so anything read from the old path is now stale.
        excerpts[key] = nil
        textCache[key] = nil
        openings[key] = nil
        let previous = results[index].status
        results[index] = item
        // The row now describes a different file on disk, so the copy the duplicate index
        // holds is stale: it would match a future file against bytes that have moved.
        if duplicateIndex != nil {
            duplicateIndex?.remove(key)
            _ = duplicateIndex?.insert(item)
        }
        refreshBib()
        revision += 1
        guard previous != item.status else { return }
        var counts = Dictionary(uniqueKeysWithValues: statusCounts)
        counts[previous, default: 1] -= 1
        counts[item.status, default: 0] += 1
        statusCounts = Status.allCases.compactMap { status in
            counts[status].flatMap { $0 > 0 ? (status, $0) : nil }
        }
    }

    var identicalExtras: Int {
        duplicates.filter { $0.kind == .identical }.reduce(0) { $0 + $1.extras.count }
    }

    /// Drops everything held from previous runs.
    func reset() {
        begin(fingerprint: "", dry: true)
        phase = .idle
        clearRunCache()
    }

    /// Marks the entries out of date. They are not rebuilt here: most runs never open
    /// the bibliography, and building them for a large collection on every rename is
    /// work nobody asked for.
    private func refreshBib() {
        bibStale = true
        bibGeneration &+= 1
    }

    /// Builds the entries if anything has moved since they were last needed.
    private(set) var searchText = ""
    private(set) var searching = false
    /// Nil when no query is active, so the views can tell "no filter" from "no matches".
    private(set) var matchingKeys: Set<String>? { didSet { matchingToken &+= 1 } }
    /// As `resultsToken`, for the search result. Hashing a set of ten thousand keys to
    /// notice it had not changed would cost more than the filter it is meant to skip.
    private(set) var matchingToken = 0
    /// Opening text, read once per file and only when a text query has asked for it.
    private var textCache: [String: String] = [:]
    /// Built once from what is already on the shelf, then kept current as files arrive.
    private var duplicateIndex: DuplicateIndex?

    /// The searchable projection of every file, built once per result set. Rebuilding it
    /// per keystroke was most of what a metadata search cost.
    private var projections: [Searchable] = []
    private var projectionsIncludeText = false
    /// What the library already knows about files this shelf listed without opening them:
    /// page counts, titles, authors. A source added the cheap way has none of its own
    /// until a plan runs, and a search should not be blind to what an earlier one read.
    private var libraryFacts: [String: DocumentFacts] = [:]

    private func buildProjections(includingText: Bool) {
        projections = results.map { item in
            let known = libraryFacts[item.key]
            return Searchable(item: item, text: includingText ? textCache[item.key] : nil,
                              pageCount: known?.pageCount,
                              title: known?.title, author: known?.author)
        }
        projectionsIncludeText = includingText
    }

    /// Reads what the library knows and drops the projections built without it, so the
    /// next search sees what an earlier pass had already read out of the PDFs.
    func refreshLibraryFacts() async {
        guard let library = Library.shared else { return }
        libraryTotals = try? await library.totals()
        guard let facts = try? await library.documentFactsByPath() else { return }
        libraryFacts = facts
        projections = []
    }

    /// How many of the files on screen the library has never read, for a search over the
    /// inside of documents to be honest about what it could not look at.
    private(set) var unindexedInSearch = 0

    func search(_ text: String, passwords: [String]) {
        searchGeneration &+= 1
        searchTask?.cancel()
        searchTask = nil
        searching = false
        searchText = text
        unindexedInSearch = 0
        let query = Query(text)
        guard !query.isEmpty else {
            matchingKeys = nil
            return
        }

        // Two halves. What a file says about itself is answered here, from projections
        // built once per result set; what a document says inside itself is answered by
        // the library, which is the only thing that has read it.
        let local = Query(terms: query.localTerms)
        let stored = query.storedTerms
        let localKeys = local.isEmpty ? nil : keysMatching(local)

        guard !stored.isEmpty else {
            matchingKeys = localKeys ?? Set(results.map(\.key))
            return
        }

        searching = true
        let generation = searchGeneration
        let snapshot = results
        searchTask = Task { [weak self] in
            let keys = await Runner.storedMatches(stored, among: snapshot)
            guard let self, !Task.isCancelled, self.searchGeneration == generation else { return }
            self.matchingKeys = localKeys.map { $0.intersection(keys.matched) } ?? keys.matched
            self.unindexedInSearch = keys.unindexed
            self.searching = false
            self.searchTask = nil
        }
    }

    /// The keys a projection-answerable query matches.
    private func keysMatching(_ query: Query) -> Set<String> {
        if projections.count != results.count { buildProjections(includingText: projectionsIncludeText) }
        let prepared = PreparedQuery(query)
        return Set(zip(results, projections).filter { matches($0.1, prepared) }.map(\.0.key))
    }

    /// Asks the library which of these files match every stored term, and how many of them
    /// it has never read. A term nobody could answer is not a term everybody passes: an
    /// unindexed shelf answers nothing and says how much of itself it has not read.
    private static func storedMatches(
        _ terms: [Query.Term], among items: [Item]
    ) async -> (matched: Set<String>, unindexed: Int) {
        guard let library = Library.shared,
              let idsByPath = try? await library.documentIDsByPath() else { return ([], items.count) }
        let indexed = Set(((try? await library.textIndexRows()) ?? [])
            .filter { $0.extractedAt != nil }
            .map(\.documentID))

        var matched: Set<String>?
        for term in terms {
            let ids: Set<String>
            switch term.field {
            case "abstract":
                ids = Set((try? await library.documentIDsMatchingAbstract(term.value)) ?? [])
            default:
                ids = Set((try? await library.documentIDsMatchingText(term.value)) ?? [])
            }
            matched = matched.map { $0.intersection(ids) } ?? ids
        }
        let hits = matched ?? []
        var keys: Set<String> = []
        var unindexed = 0
        for item in items {
            guard let id = idsByPath[item.key] else { unindexed += 1; continue }
            if !indexed.contains(id) { unindexed += 1 }
            if hits.contains(id) { keys.insert(item.key) }
        }
        return (keys, unindexed)
    }

    private(set) var excerpts: [String: String] = [:]

    /// Reads the opening words of one file, for the panel under the actions. One file at
    /// a time and cached, so browsing costs a single read per file at most.
    func loadExcerpt(for item: Item, passwords: [String]) {
        guard excerpts[item.key] == nil, textCache[item.key] == nil else { return }
        let source = item.currentURL
        let key = item.key
        Task.detached(priority: .utility) { [self] in
            let text = openingText(of: source, passwords: passwords, pages: 2)
            let squeezed = text
                .split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
            await MainActor.run { self.excerpts[key] = squeezed }
        }
    }

    /// Squeezed once and kept. `@ObservationIgnored`, because this is filled in from a
    /// view body asking for it, and a tracked write there would invalidate the very view
    /// that asked and have it ask again.
    @ObservationIgnored private var openings: [String: String] = [:]

    func excerpt(for item: Item) -> String? {
        if let ready = excerpts[item.key] { return ready.isEmpty ? nil : ready }
        if let ready = openings[item.key] { return ready.isEmpty ? nil : ready }
        guard let cached = textCache[item.key] else { return nil }
        // A text search fills this cache with whole documents. Squeezing all of one, on
        // every pass of the body that shows three lines of it, was the single most
        // expensive thing on the path between two files in the list.
        let squeezed = squeezedOpening(of: cached)
        openings[item.key] = squeezed
        return squeezed.isEmpty ? nil : squeezed
    }

    /// Re-orders in place. Everything derived hangs off the results, so the tree, the
    /// folder index and the cursor are rebuilt from the new order.
    func sortResults(by order: ItemSort, descending: Bool) {
        guard !results.isEmpty else { return }
        finish(sorted(results, by: order, descending: descending), keepingDecisions: true,
               syncLibrary: false)
    }

    /// The entry type the next rebuild should use.
    var bibType: BibType = .book {
        didSet { if bibType != oldValue { refreshBib() } }
    }

    func ensureBib() {
        guard bibStale, !bibLoading else { return }
        bibStale = false
        bibLoading = true
        bib = []
        bibByItem = [:]
        let generation = bibGeneration
        let snapshot = results
        let known = guesses
        let type = bibType
        bibTask = Task { [weak self] in
            let entries = await Task.detached(priority: .utility) {
                bibEntries(for: snapshot, known: known, type: type)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.bibLoading = false
            self.bibTask = nil
            guard generation == self.bibGeneration else {
                self.ensureBib()
                return
            }
            self.bib = entries
            self.bibByItem = Dictionary(uniqueKeysWithValues: entries.map { ($0.itemKey, $0) })
        }
    }

    /// Waits for the background bibliography build when an action needs a complete
    /// answer immediately, such as Copy citation. The view itself stays responsive.
    func ensureBibReady() async {
        ensureBib()
        while bibLoading { await Task.yield() }
    }

    /// A saved web reading copy joins the shelf without discarding the open review.
    func includeReadingFile(_ url: URL) {
        guard item(url.path) == nil,
              let job = collectJobs(roots: [url], recursive: false).first else { return }
        let added = libraryItem(for: job, options: Options(passwords: [], recursive: false, dryRun: true))
        jobs.append(job)
        finish(results + [added], keepingDecisions: true)
    }

    func removeReadingFile(_ key: String) {
        set(nil, for: key)
        ai.forget(key)
        duplicateIndex?.remove(key)
        jobs.removeAll { $0.key == key }
        duplicates = []
        duplicateKind = [:]
        duplicatesChecked = false
        finish(results.filter { $0.key != key }, keepingDecisions: true, syncLibrary: false)
    }

    func findDuplicates(passwords: [String] = []) {
        guard !results.isEmpty, !findingDuplicates else { return }
        let startedAt = ProcessInfo.processInfo.systemUptime
        findingDuplicates = true
        let snapshot = results
        Task.detached(priority: .userInitiated) { [self] in
            let found = duplicateGroups(in: snapshot, passwords: passwords)
            await MainActor.run {
                self.duplicates = found
                self.duplicateKind = Dictionary(
                    uniqueKeysWithValues: found.flatMap { group in
                        group.items.map { ($0.key, group.kind) }
                    }
                )
                self.findingDuplicates = false
                self.duplicatesChecked = true
                self.activity.record("Duplicate check", startedAt: startedAt)
            }
        }
    }

    /// Marks the spare copies of byte-identical files for the Trash, keeping the best of
    /// each. Only identical groups: a likely match is a guess, and guesses do not get to
    /// delete a book on their own.
    /// Promotes a different copy to keeper within its group.
    func keep(_ item: Item, inGroup id: String) {
        guard let index = duplicates.firstIndex(where: { $0.id == id }) else { return }
        duplicates[index].keep(item.key)
    }

    /// Marks the spare copies of one group, whichever kind it is. Doing this for a whole
    /// kind at once is only offered for identical groups; here the choice is per group,
    /// having looked at it.
    func trashExtras(of id: String) {
        guard let group = duplicates.first(where: { $0.id == id }) else { return }
        for extra in group.extras where decisions[extra.key] != .deleted {
            set(.deleted, for: extra.key)
        }
    }

    func markIdenticalExtras() {
        for group in duplicates where group.kind == .identical {
            for extra in group.extras where decisions[extra.key] == nil {
                decisions[extra.key] = .deleted
                deletedCount += 1
            }
        }
    }

    /// Asks the model what a file is and puts the answer in as the suggested name.
    /// Nothing is decided: the suggestion still has to be confirmed like any other.
    func identify(_ item: Item, client: AIClient, passwords: [String], rules: NameRules) async {
        guard ai.begin(item.key) else { return }
        defer { ai.end(item.key) }

        let source = item.currentURL
        let excerpt = await Task.detached(priority: .userInitiated) {
            openingText(of: source, passwords: passwords)
        }.value

        do {
            let guess = try await client.identify(filename: item.sourceName, excerpt: excerpt)
            ai.record(guess, for: item.key)
            let name = filename(for: guess, rules: rules)
            guard !name.isEmpty, let index = indexByKey[item.key] else { return }
            var updated = results[index]
            updated.destination = updated.source.deletingLastPathComponent()
                .appendingPathComponent(name)
            replace(item.key, with: updated)
        } catch {
            ai.error = error.localizedDescription
        }
    }

    /// Runs over everything still undecided, a few at a time so one slow reply does not
    /// hold up the rest and the service is not hit with hundreds at once.
    func identifyPending(client: AIClient, passwords: [String], rules: NameRules) async {
        let queue = results.filter { decisions[$0.key] == nil }
        var index = 0
        while index < queue.count {
            let slice = queue[index..<min(index + 4, queue.count)]
            await withTaskGroup(of: Void.self) { group in
                for item in slice {
                    group.addTask { @MainActor in
                        await self.identify(item, client: client, passwords: passwords, rules: rules)
                    }
                }
            }
            index += 4
        }
    }

    /// Puts the previous run on screen at once. Nothing here is a claim about the present:
    /// it is what was true last time, shown so the window is not empty while the disk is
    /// read, and replaced the moment a real scan lands.
    @discardableResult
    func showCached(fingerprint: String) -> Bool {
        guard results.isEmpty, let cache = loadRunCache(matching: fingerprint) else { return false }
        begin(fingerprint: fingerprint, dry: true)
        showingCached = true
        finish(cache.items)
        phase = .idle
        note(.previewed, subject: "\(cache.items.count) files",
             detail: "from \(cache.savedAt.formatted(date: .abbreviated, time: .shortened))")
        return true
    }

    /// Folds changes on disk into the current results without starting over.
    ///
    /// Only new files are opened; ones already known keep the item they have, and with it
    /// any decision made about them. Files that have gone are dropped. A full rescan would
    /// be correct too, but it would reopen every PDF and discard the review in progress,
    /// which is the opposite of what a watcher is for.
    ///
    /// `changed` is where the watcher saw things change, or nil to walk every source. Given
    /// places, only those are walked and the rest of the plan is kept (`mergeRescan`): a
    /// source that is also a working tree used to cost a walk of every folder in it for
    /// every burst the watcher settled.
    ///
    /// A burst that lands while the last one is still being absorbed is kept and absorbed
    /// straight after, rather than dropped. Dropping it was harmless while every absorb
    /// walked everything, because the next one would find what this one missed; a scoped
    /// absorb only ever looks where it was told, so a dropped burst would stay unseen.
    func absorbChanges(roots: [URL], options: Options, fingerprint: String,
                       changed: [ChangedPlace]? = nil) async {
        guard !busy, lastRunWasDry, !results.isEmpty else { return }
        let request = AbsorbRequest(roots: roots, options: options, fingerprint: fingerprint,
                                    changed: changed)
        guard !absorbing else {
            deferredAbsorb = deferredAbsorb.map { $0.joined(with: request) } ?? request
            return
        }
        absorbing = true
        defer { absorbing = false }
        var next: AbsorbRequest? = request
        while let current = next {
            await absorb(current)
            next = deferredAbsorb
            deferredAbsorb = nil
            guard !busy, lastRunWasDry, !results.isEmpty else { return }
        }
    }

    private func absorb(_ request: AbsorbRequest) async {
        let roots = request.roots
        let options = request.options
        let fingerprint = request.fingerprint
        let known = Dictionary(uniqueKeysWithValues: results.map { ($0.key, $0) })
        let backup = options.backup
        let recursive = options.recursive
        // The plan's own jobs are what a scoped walk is merged into, so they have to describe
        // exactly what is on the shelf. Straight after launch they do not: a cached shelf is
        // on screen before the walk behind it has finished. Then everything is walked, as
        // before, rather than every file outside the changed places vanishing.
        let previous = Set(jobs.map(\.key)) == Set(known.keys) ? jobs : nil
        let changed = previous == nil ? nil : request.changed
        let walk = await Task.detached(priority: .utility) { () -> (found: [Job], rewritten: [Job]) in
            // Only what this walk looked at: a stat of the whole shelf for every burst is
            // the cost scoping exists to avoid.
            func rewritten(among jobs: [Job]) -> [Job] {
                jobs.filter { job in
                    known[job.key].map {
                        wasRewritten(seen: $0.modifiedDate, onDisk: modificationDate(job.file))
                    } ?? false
                }
            }
            guard let changed, let previous, changed.count <= scopedRescanLimit else {
                let all = collectJobs(roots: roots, recursive: recursive, backup: backup)
                return (all, rewritten(among: all))
            }
            let sources = roots.map { Item.identity(of: $0) + "/" }
            let skip = backup.safeFolderName
            // Only places still under a source: a burst can outlive the roots it was
            // gathered for, and a walk rooted outside every source has no owner to give.
            let relevant = changed.filter { place in
                let key = Item.identity(of: place.url) + "/"
                return sources.contains { key.hasPrefix($0) }
                    && !place.url.pathComponents.contains(skip)
            }
            let scopes = relevant.map(\.url).filter { FileManager.default.fileExists(atPath: $0.path) }
            let walked = collectJobs(roots: scopes, recursive: recursive, backup: backup)
            // Out of the merge rather than the walk: a walked job is rooted at the place it
            // was walked from, and only the merge gives it back its source.
            let merged = mergeRescan(previous: previous, found: walked, changed: relevant, roots: roots)
            let looked = Set(walked.map(\.key))
            return (merged, rewritten(among: merged.filter { looked.contains($0.key) }))
        }.value

        let found = walk.found
        let rewritten = walk.rewritten
        let fresh = found.filter { known[$0.key] == nil }
        let present = Set(found.map(\.key))
        let vanished = results.filter { !present.contains($0.key) }.map(\.key)
        guard !fresh.isEmpty || !vanished.isEmpty || !rewritten.isEmpty else {
            // The disk agrees with the shelf, so what launch put on screen from the cache
            // is now what is there, and the next burst can be walked where it happened.
            jobs = found
            showingCached = false
            return
        }

        var arrived: [String: Item] = [:]
        if !fresh.isEmpty || !rewritten.isEmpty {
            total = fresh.count + rewritten.count
            done = 0
            let previewed = await Task.detached(priority: .utility) {
                process(jobs: fresh + rewritten, options: options)
            }.value
            arrived = Dictionary(uniqueKeysWithValues: previewed.map { ($0.key, $0) })
        }
        if !fresh.isEmpty {
            note(.scanned, subject: counted(fresh.count, "new file"),
                 detail: "picked up while watching")
        }
        if !rewritten.isEmpty {
            note(.scanned, subject: counted(rewritten.count, "rewritten file"),
                 detail: "read again")
        }
        for job in rewritten {
            guard let item = arrived[job.key] else { continue }
            let quoted = excerpts[job.key] != nil
            replace(job.key, with: item)
            // Asked for once, on selection. A paper already selected would not ask again.
            if quoted { loadExcerpt(for: item, passwords: options.passwords) }
        }
        if !vanished.isEmpty {
            note(.vanished, subject: counted(vanished.count, "file"),
                 detail: "no longer on disk")
        }

        // Rebuilt in scan order, so a new file lands where it belongs rather than at the end.
        let merged = found.compactMap { arrived[$0.key] ?? known[$0.key] }
        for key in vanished {
            set(nil, for: key)
            ai.forget(key)
            duplicateIndex?.remove(key)
        }
        jobs = found
        lastAbsorbed = fresh.count

        let derived = await Task.detached(priority: .utility) { Runner.derive(merged) }.value
        finish(merged, keepingDecisions: true, derived: derived)
        self.fingerprint = fingerprint
        saveRunCache(RunCache(fingerprint: fingerprint, items: merged))

        await announceDuplicates(among: fresh.compactMap { arrived[$0.key] }, all: merged,
                                 options: options)
    }

    /// One absorb's worth of work, kept so a burst that lands mid-absorb is not lost.
    struct AbsorbRequest {
        let roots: [URL]
        let options: Options
        let fingerprint: String
        let changed: [ChangedPlace]?

        /// Two bursts as one: the later roots and options, and the places of both, or
        /// everything when either asked for everything or together they name too many.
        func joined(with later: AbsorbRequest) -> AbsorbRequest {
            var places: [ChangedPlace]?
            if let mine = changed, let theirs = later.changed {
                let both = Set(mine).union(theirs)
                places = both.count > scopedRescanLimit ? nil : Array(both)
            }
            return AbsorbRequest(roots: later.roots, options: later.options,
                                 fingerprint: later.fingerprint, changed: places)
        }
    }

    /// A copy of something already on the shelf, said as it arrives.
    ///
    /// The check is incremental on purpose: the watcher fires on every settle, and
    /// rescanning the whole library each time would read every PDF again to answer a
    /// question about one new file.
    private func announceDuplicates(among fresh: [Item], all: [Item], options: Options) async {
        guard !fresh.isEmpty else { return }
        let passwords = options.passwords
        if duplicateIndex == nil {
            // Seeding reads the opening pages of every file already on the shelf, which is
            // far too much work for the main actor: every other heavy path in this file is
            // detached for the same reason.
            let existing = all.filter { item in !fresh.contains { $0.key == item.key } }
            var index = await Task.detached(priority: .utility) {
                DuplicateIndex(items: existing, passwords: passwords)
            }.value
            // Anything already decided stays decided, including across a relaunch.
            if let library = Library.shared,
               let dismissed = try? await library.dismissedDuplicateIDs() {
                for id in dismissed { index.dismiss(id) }
            }
            duplicateIndex = index
        }
        for item in fresh {
            // Reading one arriving file is small beside seeding, and it has to update the
            // index that lives here, so it stays put.
            guard let group = duplicateIndex?.insert(item, passwords: passwords) else { continue }
            note(.scanned, subject: item.sourceName, detail: "looks like a copy of something here")
            // Two pages, drawn once each as the window is built. The window exists to be
            // looked at; handing it a closure that answered nil made it a pair of grey
            // rectangles with a filename under each.
            let pages = Dictionary(uniqueKeysWithValues: group.items.map { copy in
                (copy.key, firstPageImage(of: copy.currentURL, passwords: passwords, height: 480))
            })
            DuplicateAlert.present(
                group,
                thumbnail: { pages[$0.key] ?? nil },
                trashNow: { [weak self] copy in
                    guard let self else { return }
                    // "Trash now" means now: mark the decision and carry it out in the same
                    // step, the way `applyNow` already does for a single file everywhere
                    // else in this class. `applyNow`'s own `.deleted` branch always trashes
                    // for real (it calls `moveToTrash(dryRun: false)` outright), so this
                    // reaches the Trash even though `absorbChanges` itself always previews.
                    self.markForDeletion(copy)
                    Task { await self.applyNow(copy, as: copy.destinationName, options: options) }
                },
                onKeepBoth: { [weak self] id in self?.duplicateIndex?.dismiss(id) }
            )
        }
    }

    func preview(roots: [URL], options: Options, fingerprint: String) {
        let startedAt = ProcessInfo.processInfo.systemUptime
        let wasCached = showingCached
        begin(fingerprint: fingerprint, dry: true)
        let generation = workGeneration
        // Keep the old rows visible while the new ones are being worked out, so a refresh
        // does not blank the window.
        showingCached = wasCached

        workTask = Task.detached(priority: .userInitiated) { [self] in
            let throttle = Throttle(milliseconds: 80)
            let found = collectJobs(
                roots: roots,
                recursive: options.recursive,
                progress: { directory, count in
                    guard throttle.allow() else { return }
                    Task { @MainActor in
                        guard self.workGeneration == generation else { return }
                        self.current = directory
                        self.found = count
                    }
                },
                cancelled: { Task.isCancelled }
            )
            guard !Task.isCancelled else { return }
            let current = await MainActor.run { self.workGeneration == generation }
            guard current else { return }
            await MainActor.run {
                guard self.workGeneration == generation else { return }
                self.jobs = found
                self.phase = .processing
                self.total = found.count
                self.found = found.count
                self.current = ""
            }
            // Every core reports every file it finishes; without a throttle a plan over
            // fourteen thousand of them queues that many main-actor hops, and the window
            // spends the run redrawing a counter nobody can read that fast.
            let reports = Throttle(milliseconds: 80)
            let out = process(jobs: found, options: options,
                              progress: { done, total, name in
                                  guard reports.allow() else { return }
                                  self.report(done: done, total: total, name: name,
                                              generation: generation)
                              }, cancelled: { Task.isCancelled })
            guard !Task.isCancelled else { return }
            let derived = Runner.derive(out)
            saveRunCache(RunCache(fingerprint: fingerprint, items: out))
            await MainActor.run {
                guard self.workGeneration == generation else { return }
                self.showingCached = false
                self.finish(out, derived: derived)
                self.workTask = nil
                self.activity.record("Review \(out.count) files", startedAt: startedAt)
            }
        }
    }

    /// A shelf only needs paths and names to become useful. PDF metadata is deliberately
    /// deferred to the explicit Review names action, which keeps a first import of a large
    /// external volume bounded by its directory walk rather than its PDF contents.
    func libraryPreview(roots: [URL], options: Options, fingerprint: String,
                        preservingVisibleResults: Bool = false) {
        let startedAt = ProcessInfo.processInfo.systemUptime
        if preservingVisibleResults {
            cancelWork()
            cancelSearch()
            // Keep the cached shelf interactive while the cheap filesystem refresh runs.
            // `showingCached` is the honest status marker; a full `begin` would blank the
            // shelf and make a fast refresh feel slower than it is.
            self.fingerprint = fingerprint
            showingCached = true
            phase = .idle
        } else {
            begin(fingerprint: fingerprint, dry: true)
        }
        let generation = workGeneration
        workTask = Task.detached(priority: .utility) { [self] in
            // The walk is the slow part of adding a volume, and it is the part with
            // nothing on screen to show for it. Same throttled report as a full scan:
            // which folder is being read, and how many PDFs are in it so far.
            let throttle = Throttle(milliseconds: 80)
            let found = collectJobs(
                roots: roots,
                recursive: options.recursive,
                progress: { directory, count in
                    guard throttle.allow() else { return }
                    Task { @MainActor in
                        guard self.workGeneration == generation else { return }
                        self.current = directory
                        self.found = count
                    }
                },
                cancelled: { Task.isCancelled }
            )
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard self.workGeneration == generation else { return }
                self.total = found.count
                self.found = found.count
                self.current = ""
                // A refresh behind a shelf that is already on screen stays idle on
                // purpose: `busy` blanks the shelf, and this pass is fast.
                if !preservingVisibleResults { self.phase = .processing }
            }
            let out = found.map { libraryItem(for: $0, options: options) }
            let derived = Runner.derive(out)
            await MainActor.run {
                guard self.workGeneration == generation else { return }
                self.jobs = found
                self.finish(out, derived: derived, syncLibrary: false)
                self.showingCached = false
                // Register paths immediately, but keep it off the first-render path. The
                // shelf can open before this batch is indexed; the library catches up in
                // one SQLite write so notes, tags and reading positions have an owner.
                Task {
                    await self.syncLibrary(with: out)
                    await self.refreshLibraryFacts()
                }
                self.workTask = nil
                self.activity.record("Refresh \(out.count) files", startedAt: startedAt)
            }
        }
    }

    /// Carries out the decisions in the reviewed plan. Confirmed names are passed through
    /// verbatim, so the result matches the preview line for line, and a file nobody decided
    /// on is left alone on disk and kept on the shelf.
    func apply(options: Options) async {
        guard !busy else { return }
        let startedAt = ProcessInfo.processInfo.systemUptime
        let decisions = self.decisions
        let queue = jobs.filter {
            switch decisions[$0.key] {
            case .confirmed, .deleted, .moveTo: return true
            case .skipped, .applied, nil: return false
            }
        }
        var overrides: [String: String] = [:]
        var trashed: Set<String> = []
        var moves: [String: URL] = [:]
        for (key, decision) in decisions {
            switch decision {
            case .confirmed(let name): overrides[key] = name
            case .deleted: trashed.insert(key)
            case .moveTo(let folder): moves[key] = folder
            case .skipped, .applied: break
            }
        }

        guard await prepareToMove(options.dryRun ? [] : queue) else { return }
        let before = results
        begin(fingerprint: fingerprint, dry: false)
        let generation = workGeneration
        total = queue.count

        workTask = Task.detached(priority: .userInitiated) { [self] in
            await MainActor.run { self.phase = .processing }
            let reports = Throttle(milliseconds: 80)
            let out = process(jobs: queue, options: options, overrides: overrides,
                              trashed: trashed, moves: moves,
                              progress: { done, total, name in
                                  guard reports.allow() else { return }
                                  self.report(done: done, total: total, name: name,
                                              generation: generation)
                              }, cancelled: { Task.isCancelled })
            guard !Task.isCancelled else { return }
            let reported = Dictionary(out.map { ($0.key, $0) }, uniquingKeysWith: { $1 })
            let shelf = before.map { reported[$0.key] ?? $0 }
            let derived = Runner.derive(shelf)
            await MainActor.run {
                guard self.workGeneration == generation else { return }
                for item in out { self.note(self.kind(for: item.status), for: item,
                                            detail: "-> \(item.destinationName)") }
                self.lastApplyCount = out.count
                self.finish(out, shelf: shelf, derived: derived)
                self.workTask = nil
                self.activity.record("Apply \(out.count) files", startedAt: startedAt)
            }
        }
    }

    private func kind(for status: Status) -> LogEntry.Kind {
        switch status {
        case .decrypted: return .decrypted
        case .renamed: return .renamed
        case .moved: return .moved
        case .trashed: return .trashed
        case .failed: return .failed
        case .locked: return .renamed
        // Both rewrite the file, and the log has one word for that.
        case .encrypted: return .decrypted
        }
    }

    private func cancelWork() {
        workGeneration &+= 1
        workTask?.cancel()
        workTask = nil
    }

    private func cancelSearch() {
        searchGeneration &+= 1
        searchTask?.cancel()
        searchTask = nil
        searching = false
    }

    private func begin(fingerprint: String, dry: Bool) {
        cancelWork()
        cancelSearch()
        phase = dry ? .scanning : .processing
        showingCached = false
        results = []
        tree = []
        statusCounts = []
        byFolder = [:]
        indexByKey = [:]
        ancestorsByKey = [:]
        duplicates = []
        duplicateKind = [:]
        duplicatesChecked = false
        // A scan of a different folder must not go on matching arrivals against the last
        // one's files. The index is rebuilt from whatever this run finds.
        duplicateIndex = nil
        ai.forgetEverything()
        matchingKeys = nil
        searchText = ""
        textCache = [:]
        excerpts = [:]
        openings = [:]
        projections = []
        projectionsIncludeText = false
        decisions = [:]
        confirmedCount = 0
        appliedCount = 0
        skippedCount = 0
        deletedCount = 0
        movedCount = 0
        cursor = 0
        done = 0
        total = 0
        found = 0
        current = ""
        lastRunWasDry = dry
        // When this plan was built, so the bar under it can say how old what you are
        // looking at is. A plan an hour stale is one the disk may have moved on from.
        builtAt = Date()
        self.fingerprint = fingerprint
    }

    private nonisolated func report(done: Int, total: Int, name: String, generation: Int) {
        Task { @MainActor in
            guard self.workGeneration == generation else { return }
            self.done = done
            self.total = total
            self.current = name
        }
    }

    /// Everything derived from the results is built once, here.
    /// Everything derived from a result set, computed together so it can be built away
    /// from the main actor.
    struct Derived: Sendable {
        let tree: [Node]
        let statusCounts: [(Status, Int)]
        let byFolder: [String: [Int]]
        let indexByKey: [String: Int]
        let ancestorsByKey: [String: [String]]
    }

    /// Building the tree and the indexes is linear in the collection, which at ten
    /// thousand files is long enough to be felt if it happens on the main actor.
    nonisolated static func derive(_ out: [Item]) -> Derived {
        let tree = buildTree(out)

        var counts: [Status: Int] = [:]
        var folders: [String: [Int]] = [:]
        var keys: [String: Int] = [:]
        for (index, item) in out.enumerated() {
            counts[item.status, default: 0] += 1
            folders[folderPath(of: item), default: []].append(index)
            keys[item.key] = index
        }

        var ancestors: [String: [String]] = [:]
        func walk(_ nodes: [Node], path: [String]) {
            for node in nodes {
                if let key = node.itemKey {
                    ancestors[key] = path
                } else {
                    walk(node.children ?? [], path: path + [node.id])
                }
            }
        }
        walk(tree, path: [])

        return Derived(
            tree: tree,
            statusCounts: Status.allCases.compactMap { status in counts[status].map { (status, $0) } },
            byFolder: folders,
            indexByKey: keys,
            ancestorsByKey: ancestors
        )
    }

    func finish(_ out: [Item], shelf: [Item]? = nil, keepingDecisions: Bool = false,
                derived: Derived? = nil, syncLibrary: Bool = true) {
        for item in out { moveNotesSidecar(for: item) }
        if !keepingDecisions { cursor = 0 }
        // The activity log keeps the operation report. The shelf keeps only files that
        // are still there; a failed or previewed Trash action must remain visible.
        let removed = out.filter(\.wasTrashed)
        results = (shelf ?? out).filter { !$0.wasTrashed }
        let parts = removed.isEmpty ? (derived ?? Runner.derive(results)) : Runner.derive(results)
        tree = parts.tree
        statusCounts = parts.statusCounts
        byFolder = parts.byFolder
        indexByKey = parts.indexByKey
        ancestorsByKey = parts.ancestorsByKey
        refreshBib()
        projections = []

        done = out.count
        current = ""
        phase = .idle
        if !removed.isEmpty {
            let keys = Set(removed.map(\.key))
            jobs.removeAll { keys.contains($0.key) }
            for item in removed {
                set(nil, for: item.key)
                ai.forget(item.key)
                duplicateIndex?.remove(item.key)
                Annotator.didRemove(item.source)
            }
            duplicates = []
            duplicateKind = [:]
            duplicatesChecked = false
        }

        // Every path that produces results ends here: a preview, a real run, and the
        // watcher absorbing what changed on disk. One call covers all three, and it is the
        // call that keeps a renamed document's tags, notes and project membership attached
        // to it rather than orphaned at a path that no longer exists.
        if syncLibrary {
            Task {
                await self.syncLibrary(with: out)
                await self.refreshLibraryFacts()
            }
        }
    }
}

extension Item {
    var wasTrashed: Bool { carriedOut && status == .trashed }
}

// MARK: - Rule labels

extension NameRules.Casing {
    var label: String {
        switch self {
        case .lowercase: return "lowercase"
        case .uppercase: return "UPPERCASE"
        case .unchanged: return "Leave as is"
        }
    }
}

extension NameRules.Separator {
    var label: String {
        switch self {
        case .keep: return "Keep as they are"
        case .dash: return "Dashes"
        case .underscore: return "Underscores"
        }
    }
}

// MARK: - Appearance
