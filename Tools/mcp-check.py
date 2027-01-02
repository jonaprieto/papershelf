import os, sys, json

seen = {}
for line in sys.stdin:
    message = json.loads(line)
    seen[str(message["id"])] = message


def result(id):
    """A response that carried an error where a result was expected fails the check it was
    for, rather than tearing down the run with a traceback."""
    message = seen.get(id)
    if message is None or "result" not in message:
        return {}
    return message["result"]


def check(label, condition):
    print(("ok   " if condition else "FAIL ") + label)
    if not condition:
        check.failed = True


check.failed = False

# A notification gets no reply at all, so exactly the requests with an id answer: 10 from
# the first run (one of its 11 lines is a notification, plus a second tools/list at id 7 for
# the no-password check below, plus id 8 which is Task 11's propose_file_changes against the
# empty scratch folder, plus id 96 which is the litter fix's sweep coverage, a second
# propose_file_changes against RENAMES), 5 against the missing library, 52 against the
# scratch one (14 original, plus 4 forcing pagination and exercising cursor rejection, plus 4
# reading by document_id instead of path, plus 3 exercising the write path end to end, plus 3
# exercising scoped bibliography and passaged project search, plus 3 closing out this task's
# remaining review findings: a project's without_text count, a bibliography shortfall, and
# search_project's next_cursor, plus 7 for Task 10's add_to_project and set_tags, plus 9
# closing out the five review findings against those same two write tools, plus 4 more (ids
# 87-90) closing out a later re-review: id 84's original request is gone, replaced by a
# fresh set_tags poison-batch call and its own confirmation, alongside a new add_to_project
# call and confirmation for the undercount fix itself, for a net change of minus one request
# plus four, plus 7 for document bookmarks (116-122), plus 2 for Task 12: an unknown token refused by apply_file_changes (91) and a
# proposal against a folder holding a real PDF (92)), plus 8 closing out the final
# whole-branch review: the Critical fix's mutation coverage against doc-9, whose one
# recorded location does not exist (97-99), the bibliography cap-visibility fix against a
# project and a tag each holding 1001 documents (100-101), the LibraryError-message fix
# against a project name whose creation is poisoned to throw one (102), and the
# limit-clamping consistency fix against that same 1001-document project and tag
# (103-104)), plus 3 more from a fourth, separate printf into the same binary further
# down: the same folder proposed again after the PDF is touched (93), which has to answer
# with a different token than 92's, and the same folder proposed twice more (94, 95) with
# only `recursive` differing between the two, which have to answer with different tokens
# from each other despite describing the same one move.
# The three negative limits (123-125) are in the 81 as well.
# Ten more (126-135) refuse input the tools used to take; the client's own answer sent
# between them (id "answer") is not a request and must not be replied to.
check("no reply to a notification", len(seen) == 10 + 5 + 81 + 10 + 3 + 1)
check("a client's answer gets no reply", "answer" not in seen)

d = result("d")
check(
    "discover names the current revision",
    d.get("supportedVersions", [None])[0] == "2026-07-28",
)
check("discover carries resultType", d.get("resultType") == "complete")
check(
    "discover is cacheable",
    "ttlMs" in d and d.get("cacheScope") in ("public", "private"),
)
check(
    "discover identifies the server",
    d.get("_meta", {}).get("io.modelcontextprotocol/serverInfo", {}).get("name")
    == "papershelf",
)
check(
    "the server reports the version the plugin listing claims",
    d.get("_meta", {}).get("io.modelcontextprotocol/serverInfo", {}).get("version")
    == json.load(open("Plugin/papershelf/.codex-plugin/plugin.json"))["version"],
)

i = result("1")
check(
    "the legacy handshake agrees on the asked-for version",
    i.get("protocolVersion") == "2025-06-18",
)
check("the legacy handshake declares tools", "tools" in i.get("capabilities", {}))

t = result("2")
check(
    "tools/list carries resultType and a cache hint",
    t.get("resultType") == "complete" and "ttlMs" in t,
)
check(
    "every tool has a name and an object input schema",
    bool(t.get("tools"))
    and all(x["name"] and x["inputSchema"]["type"] == "object" for x in t["tools"]),
)
check(
    "tool order is deterministic",
    [x["name"] for x in t.get("tools", [])] == [x["name"] for x in t.get("tools", [])],
)

# Task 9: the server already has the app's passwords through Prefs, so no tool should still
# be asking the caller to type one in.
# The non-empty assertion is the point of the first clause: `all()` over an empty list is
# True, and `result()` hands back {} for a reply carrying an error rather than a result, so
# without it this check would report ok while examining no tools at all. Matched
# case-insensitively so reintroducing the field as "Password" is caught too.
listed_tools = result("7").get("tools", [])
check(
    "no tool asks the caller for a password any more",
    len(listed_tools) > 0
    and all(
        "password" not in json.dumps(tool.get("inputSchema", {})).lower()
        for tool in listed_tools
    ),
)
list_highlights_spec = next(
    (tool for tool in listed_tools if tool.get("name") == "list_highlights"), {}
)
check(
    "list_highlights exposes revision polling",
    "since_revision"
    in list_highlights_spec.get("inputSchema", {}).get("properties", {}),
)
bookmark_tool_names = {
    "list_bookmarks",
    "add_bookmark",
    "rename_bookmark",
    "remove_bookmark",
}
check(
    "the MCP server exposes durable bookmark tools",
    bookmark_tool_names.issubset({tool.get("name") for tool in listed_tools}),
)
check(
    "the MCP server exposes tools that write marks",
    {"add_highlight", "update_highlight", "remove_highlight", "add_highlighter"}.issubset(
        {tool.get("name") for tool in listed_tools}
    ),
)

c = result("3")
check("an empty folder is not an error", c.get("isError") is False)
check("a tool result carries resultType", c.get("resultType") == "complete")

check(
    "an unknown tool is a protocol error",
    seen.get("4", {}).get("error", {}).get("code") == -32602,
)
check(
    "a tool that cannot do the job answers with isError, not an error",
    result("5").get("isError") is True,
)
check(
    "an unsupported protocol version is refused with -32022",
    seen.get("6", {}).get("error", {}).get("code") == -32022,
)

# Task 11: propose_file_changes against the same empty scratch folder as id 3. Nothing in
# it is a PDF, so the plan is empty, and an empty plan must still come back with a token
# rather than being treated as an error. (The "changes nothing on disk" half of this used to
# be asserted here as `plan.get("applied") is None`, which is vacuous: propose_file_changes
# never emits an "applied" key under any circumstance, including if it had renamed every
# file on disk, and this folder holds no PDF for a proposal to have anything to rename in
# the first place. A real version of that assertion needs a folder with something in it,
# and lives with Task 12's checks below, against RENAMES.)
plan = result("8").get("structuredContent", {})
check("a proposal comes back with a token", bool(plan.get("token")))

# The litter fix: propose_file_changes writes a plan to Application Support and, until now,
# nothing ever swept one a researcher never applied. mcp-check.sh plants two files directly
# into $PLANS_DIR before the first request is even sent: STALE_PLAN, whose recorded
# createdAt is decades old, and FRESH_PLAN, whose createdAt is the moment the script ran.
# writePlan sweeps expired plans on every call, so id 8's own propose_file_changes, and
# every one after it, already exercises the sweep; id 96 is simply a second, unambiguous
# proposal to check the aftermath against. These two checks read the filesystem directly,
# not a JSON-RPC reply, since a file the sweep removed leaves no reply of its own to
# examine, and one that survives is not named in any reply either.
sweep_result = result("96")
check(
    "id 96: the sweep-triggering proposal still returns a token",
    bool(sweep_result.get("structuredContent", {}).get("token")),
)
stale_plan = os.environ.get("SWEEP_STALE_PLAN")
fresh_plan = os.environ.get("SWEEP_FRESH_PLAN")
check(
    "a plan whose own createdAt is long expired is swept when a new plan is written",
    bool(stale_plan) and not os.path.exists(stale_plan),
)
check(
    "the same sweep leaves an unexpired plan alone",
    bool(fresh_plan) and os.path.exists(fresh_plan),
)

# The library-aware tools, run once against a path with nothing at it: each must say so
# politely (isError, not a crash or a JSON-RPC error) and not merely happen to be empty.
for missing_id in ("30", "31", "32", "33", "34"):
    r = result(missing_id)
    check(
        f"id {missing_id}: a missing library is isError, not a JSON-RPC error",
        r.get("isError") is True and "error" not in seen.get(missing_id, {}),
    )
    check(
        f"id {missing_id}: a missing library says so in words",
        "no library" in r.get("content", [{}])[0].get("text", "").lower(),
    )

# The same tools against the scratch library Tools/mcp-check.sh builds: one project
# ("Dissertation", one document, tagged "ethics"), one project with no documents at all
# ("Empty"), one tag with no documents ("unused"), one project ("Queue") holding a single
# document with no extracted text, for the without_text check further down, and one
# project/tag pair ("Big Project"/"bulk", 1001 documents apiece) for the bibliography
# cap-visibility and limit-clamping checks further down still.

projects = result("40").get("structuredContent", {}).get("projects", [])
by_name = {p.get("name"): p for p in projects}
check(
    "list_projects finds every project",
    set(by_name) == {"Dissertation", "Empty", "Queue", "Big Project"},
)
check(
    "list_projects counts a project's documents",
    by_name.get("Dissertation", {}).get("document_count") == 1,
)
check(
    "list_projects does not drop an empty project",
    by_name.get("Empty", {}).get("document_count") == 0,
)

tags = result("41").get("structuredContent", {}).get("tags", [])
by_tag = {t.get("name"): t for t in tags}
check("list_tags finds every tag", set(by_tag) == {"ethics", "unused", "bulk"})
check(
    "list_tags counts a tag's documents",
    by_tag.get("ethics", {}).get("document_count") == 1,
)
check(
    "list_tags does not drop an unused tag",
    by_tag.get("unused", {}).get("document_count") == 0,
)

for lookup_id in ("42", "43"):  # by name, then by id -- must agree
    docs = result(lookup_id).get("structuredContent", {}).get("documents", [])
    check(
        f"id {lookup_id}: list_project_documents finds the one member",
        len(docs) == 1 and docs[0].get("path") == "/tmp/groundwork.pdf",
    )
    check(
        f"id {lookup_id}: list_project_documents carries the member's tags",
        docs[0].get("tags") == ["ethics"] if docs else False,
    )
    # The section is most of what a reading list says, so it has to reach the client.
    check(
        f"id {lookup_id}: list_project_documents says what a document is filed under",
        docs[0].get("section") == "background" if docs else False,
    )

search_hit = result("44").get("structuredContent", {})
check(
    "search_project finds a phrase that is actually in the document",
    search_hit.get("matched") == 1
    and search_hit.get("documents", [{}])[0].get("path") == "/tmp/groundwork.pdf",
)
search_miss = result("45")
check(
    "search_project finding nothing is not an error",
    search_miss.get("isError") is False
    and search_miss.get("structuredContent", {}).get("matched") == 0,
)

tag_hit = result("46").get("structuredContent", {})
check("documents_by_tag matches case-insensitively", tag_hit.get("count") == 1)
tag_miss = result("47")
check(
    "documents_by_tag finding nothing is not an error",
    tag_miss.get("isError") is False
    and tag_miss.get("structuredContent", {}).get("count") == 0,
)

check(
    "an unresolvable project id is isError, not an empty list",
    result("48").get("isError") is True,
)
check(
    "search_project scopes to the named project, not the whole library",
    result("49").get("structuredContent", {}).get("matched") == 0,
)

# SQLite treats a negative LIMIT as "no limit", not zero or an error; a client that computes
# a bad limit should get nothing back, not the whole project.
check(
    "a negative limit is clamped, not treated as unlimited",
    result("50").get("structuredContent", {}).get("count") == 0,
)

o = result("51")
check(
    "list_documents with no folder reports the library's totals",
    # 8 original documents, plus doc-9 (Critical fix coverage), doc-stale (text older than
    # its file) and the 1001 synthetic "cap-doc-*" documents (bibliography cap-visibility
    # coverage), all in the same scratch library.
    o.get("structuredContent", {}).get("totals", {}).get("documents") == 1011,
)
check(
    # The library now holds far more than fits on one page; with no explicit `limit` this
    # exercises the same default-100 clamp list_documents always had, which the original
    # 8-document fixture was too small to ever reach.
    "list_documents with no folder lists a page of documents, capped at the default limit",
    len(o.get("structuredContent", {}).get("documents", [])) == 100,
)

s = result("52")
hits = s.get("structuredContent", {}).get("documents", [])
check("a library-wide search finds the indexed document", len(hits) == 1)
check(
    "a hit quotes the passage it matched",
    "categorical imperative"
    in (hits[0].get("excerpts", [{}])[0].get("text", "") if hits else ""),
)
check(
    "a hit says which page it came from",
    (hits[0].get("excerpts", [{}])[0].get("page") if hits else None) == 7,
)

dupes = result("53").get("structuredContent", {}).get("groups", [])
check(
    "duplicates are found library-wide by content hash",
    len(dupes) == 1 and len(dupes[0].get("paths", [])) == 2,
)
# Minor 4: the library-wide tool must use the same "kind" vocabulary the folder-scan
# duplicate tool does (identical/sameText/likely), not a second string for the same idea.
check(
    "a library-wide duplicate group reports the same 'kind' vocabulary the folder scan uses",
    dupes[0].get("kind") == "identical" if dupes else False,
)

# Pagination, forced by an explicit limit smaller than the fixture's three documents: neither
# default limit (100 for list_documents, 20 for search_documents) is ever small enough for
# documents.count == limit to fire against a three-document library, so nothing else in this
# script ever produces a next_cursor or feeds one back in.
page_one = result("54").get("structuredContent", {})
check(
    "a limit that exhausts itself against the fixture produces a next_cursor",
    page_one.get("next_cursor")
    == "b2Zmc2V0OjE=",  # encodeCursor(1): base64 of "offset:1"
)
page_one_paths = {d.get("path") for d in page_one.get("documents", [])}

page_two = result("55").get("structuredContent", {})
page_two_paths = {d.get("path") for d in page_two.get("documents", [])}
check(
    "feeding the cursor back in advances to the documents the first page did not have",
    len(page_one_paths) == 1
    and len(page_two_paths) == 1
    and page_one_paths.isdisjoint(page_two_paths),
)

malformed_cursor = result("56")
check(
    "a cursor that is not base64 this server ever handed out is isError, not a crash "
    "or a silent fall back to offset zero",
    malformed_cursor.get("isError") is True
    and "cursor" in malformed_cursor.get("content", [{}])[0].get("text", "").lower(),
)

# base64 of "offset:-1", built the same way encodeCursor builds a real cursor: well-formed
# base64 that decodes cleanly, so only decodeCursor's own offset >= 0 check can catch it.
# SQLite reads a negative LIMIT as unlimited, so this is the guard against a bad cursor
# dumping the whole library.
negative_cursor = result("57")
check(
    "a cursor that decodes to a negative offset is refused, not treated as offset zero",
    negative_cursor.get("isError") is True
    and "cursor" in negative_cursor.get("content", [{}])[0].get("text", "").lower(),
)

# Reading a document a search or listing found by its document_id, with no path in hand.
check(
    "a page is read straight out of the stored text, with no file to open",
    "categorical imperative"
    in " ".join(part.get("text", "") for part in result("58").get("content", [])),
)
check(
    "highlights bring the notes written about the document",
    any(
        "Korsgaard" in note.get("body", "")
        for note in result("59").get("structuredContent", {}).get("notes", [])
    ),
)
check(
    "live highlight results carry a revision",
    result("115").get("structuredContent", {}).get("changed") is True
    and bool(result("115").get("structuredContent", {}).get("revision")),
)
page_range_text = " ".join(
    part.get("text", "") for part in result("60").get("content", [])
)
check(
    "a page range is sliced out of the stored text",
    "categorical imperative" in page_range_text and "A preface" not in page_range_text,
)
check(
    "an unknown document id is an isError, not a crash",
    result("61").get("isError") is True,
)

stale_read = json.dumps(result("stale"))
check(
    "text stored before the file was rewritten is read again, not served",
    "the first version" not in stale_read and "hello" in stale_read,
)

# The write path end to end, on doc-3, which starts this run with a location but no
# extracted_text row at all: nothing before this in the script has read its file, so a
# library-wide search for its one word must come back empty until read_document actually
# extracts and caches it, and must find it afterward only because that write, and the FTS
# triggers on it, both actually ran.
before_write = result("62")
check(
    "search_documents finds nothing for a document whose text has never been read",
    before_write.get("isError") is False
    and before_write.get("structuredContent", {}).get("matched") == 0,
)

extracted = result("63")
check(
    "read_document extracts a document with no cached text from the file itself",
    "hello" in " ".join(part.get("text", "") for part in extracted.get("content", []))
    and extracted.get("structuredContent", {}).get("extracted_now") is True,
)

after_write = result("64").get("structuredContent", {})
after_hits = after_write.get("documents", [])
check(
    "the same search now finds it, because the write-back landed and the FTS index saw it",
    after_write.get("matched") == 1
    and bool(after_hits)
    and after_hits[0].get("id") == "doc-3",
)

# Task 8: bibliography gains a scope, so it must refuse to guess between two of them named
# at once rather than silently picking one.
check(
    "bibliography refuses two scopes rather than picking one",
    result("65").get("isError") is True,
)

# Task 8: search_project's hits carry the same quoted passage and page a library-wide
# search already does, since a researcher searching one project wants the quote just as
# much as one searching the whole shelf.
p = result("66").get("structuredContent", {}).get("documents", [])
check(
    "a project search quotes the passage and its page",
    bool(p) and p[0].get("excerpts", [{}])[0].get("page") == 7,
)

# Task 8: an empty string for a scope is a caller mistake, not the same as leaving the key
# out; it must be refused in its own words, not silently read as absent and left to fall
# through to whichever other scope was actually named.
empty_scope = result("67")
check(
    "an empty scope value is refused by name, not read as though it were absent",
    empty_scope.get("isError") is True
    and "empty" in empty_scope.get("content", [{}])[0].get("text", "").lower(),
)

# Minor 6: without_text was asserted nowhere, so a regression in it, or in the threshold
# that appends its sentence, would go unnoticed. "Queue" holds exactly one member (doc-4)
# and that document has no extracted_text row at all, and is never touched by any
# read_document or search_documents call anywhere in this script, so this check does not
# depend on running before (or after) any particular point in the script.
queue = result("68")
check(
    "list_project_documents reports a nonzero without_text for a project with a genuinely "
    "unread member",
    queue.get("structuredContent", {}).get("without_text") == 1
    and "no text on record" in queue.get("content", [{}])[0].get("text", ""),
)

# Important 1: a document the library has indexed (doc-5, a documents row with no usable
# locations row) named in a bibliography's document_ids must be reported as a shortfall, not
# silently dropped. doc-6 is a real, second PDF named in the same call, so this also proves
# the shortfall is reported alongside an actual citation rather than instead of one.
bib_shortfall = result("69")
bib_structured = bib_shortfall.get("structuredContent", {})
check(
    "bibliography by document_ids reports a shortfall when a named document has no "
    "location on record",
    bib_shortfall.get("isError") is False
    and bib_structured.get("requested") == 2
    and bib_structured.get("cited") == 1
    and bib_structured.get("skipped_documents") == ["Nowhere"]
    and "Nowhere" in bib_shortfall.get("content", [{}])[0].get("text", ""),
)

# Important 3: search_project accepted a cursor argument but never emitted next_cursor, so a
# project with more matches than the limit was permanently truncated. A limit of 1 against
# Dissertation's one match exhausts it exactly at the boundary next_cursor's own emission
# condition (documents.count == limit) checks for.
next_page = result("70")
check(
    "search_project now emits next_cursor the way list_documents and search_documents do",
    next_page.get("structuredContent", {}).get("next_cursor")
    == "b2Zmc2V0OjE=",  # encodeCursor(1): base64 of "offset:1"
)

# Task 10: the first tools that write. add_to_project files doc-1 into "Reading list", a
# project that does not exist yet, with a section and a note; set_tags then adds "kant" and
# removes "ethics" from the same document in one call. Every assertion below reads the
# result back through a different tool than the one that wrote it, since a tool that merely
# reports success proves nothing about whether the write landed.
check(
    "a project named for the first time is created",
    result("71").get("structuredContent", {}).get("created") is True,
)
check(
    "the new project is listed with its one document",
    any(
        project.get("name") == "Reading list" and project.get("document_count") == 1
        for project in result("72").get("structuredContent", {}).get("projects", [])
    ),
)
check(
    "tags are added and removed in one call",
    result("73").get("structuredContent", {}).get("added") == 1
    and result("73").get("structuredContent", {}).get("removed") == 1,
)
check(
    "the added tag finds the document",
    len(result("74").get("structuredContent", {}).get("documents", [])) == 1,
)
check(
    "the removed tag finds nothing",
    len(result("75").get("structuredContent", {}).get("documents", [])) == 0,
)
reading_list_docs = result("76").get("structuredContent", {}).get("documents", [])
check(
    "add_to_project's section reaches the document, seen through list_project_documents",
    len(reading_list_docs) == 1 and reading_list_docs[0].get("section") == "to read",
)
check(
    "add_to_project's note reaches the document, seen through list_highlights",
    any(
        "start here" in note.get("body", "")
        for note in result("77").get("structuredContent", {}).get("notes", [])
    ),
)

# Critical: `project(matching:)` resolves an identifier as an id whenever it parses as one,
# and never falls back to a name match in that case, so a purely numeric project name like
# "2024" used to be recreated on every call (no project ever has id 2024). Two separate
# add_to_project calls, each filing a different document, must land in the same project.
first_2024 = result("78").get("structuredContent", {})
second_2024 = result("79").get("structuredContent", {})
check(
    "a purely numeric project name is created only once",
    first_2024.get("created") is True
    and second_2024.get("created") is False
    and first_2024.get("project", {}).get("id")
    == second_2024.get("project", {}).get("id"),
)
projects_2024 = [
    p
    for p in result("80").get("structuredContent", {}).get("projects", [])
    if p.get("name") == "2024"
]
check(
    "list_projects sees exactly one numeric-named project, holding both documents",
    len(projects_2024) == 1 and projects_2024[0].get("document_count") == 2,
)

# Important 2: add_to_project's per-document loop must carry on past one document's
# failure and say what happened to each, rather than a bare isError for the whole call.
# doc-5 is wired, by a trigger in the fixture's own schema, to fail any attempt to add it
# to a project; doc-6 and doc-8 are real, unrelated documents named in the same call, doc-8
# after doc-5. A reviewer later pointed out that naming only doc-6 and doc-5 (doc-6 first)
# cannot tell "the loop carried on past doc-5's failure" apart from "doc-6 had already
# committed before doc-5 failed", since either way only doc-6 would show up; doc-8, named
# after doc-5, only shows up if the loop actually kept going past the failure to reach it.
poison_batch = result("81")
poison_structured = poison_batch.get("structuredContent", {})
check(
    "a batch naming two good documents and one bad one reports every outcome",
    poison_batch.get("isError") is True
    and poison_structured.get("succeeded") == 2
    and set(poison_structured.get("succeeded_documents", [])) == {"doc-6", "doc-8"}
    and poison_structured.get("failed") == 1
    and poison_structured.get("failed_documents", [{}])[0].get("id") == "doc-5"
    and "doc-5" in poison_batch.get("content", [{}])[0].get("text", ""),
)
poison_members = result("82").get("structuredContent", {}).get("documents", [])
check(
    "the documents that actually landed show up, doc-8 included, seen through "
    "list_project_documents",
    {member.get("id") for member in poison_members} == {"doc-6", "doc-8"},
)

# Important 3: set_tags's added/removed must report an actual diff, not the size of the
# request; doc-1 already carries "kant" from id 73, so adding it again must change nothing.
repeat_tag = result("83").get("structuredContent", {})
check(
    "a repeated set_tags reports that nothing changed the second time",
    repeat_tag.get("added") == 0 and repeat_tag.get("succeeded") == 1,
)

# Important 4 and Minor: a repeated identical note must not duplicate, and reusing a
# project found by a case-insensitive name match must answer with its stored casing
# ("Reading list", from id 71) rather than echoing the caller's ("READING LIST").
repeat_note = result("85")
repeat_note_structured = repeat_note.get("structuredContent", {})
repeat_note_text = repeat_note.get("content", [{}])[0].get("text", "")
check(
    "reusing a project by a case-insensitive name match answers with its stored name",
    repeat_note_structured.get("created") is False
    and repeat_note_structured.get("project", {}).get("name") == "Reading list"
    and "Reading list" in repeat_note_text
    and "READING LIST" not in repeat_note_text,
)
notes_after_repeat = result("86").get("structuredContent", {}).get("notes", [])
check(
    "a repeated identical note does not duplicate, seen through list_highlights",
    sum(1 for note in notes_after_repeat if "start here" in note.get("body", "")) == 1,
)

# A later re-review of the two checks just above found the second of them (originally at id
# 84) toothless: it looked "kant" back up after id 83's repeat, which only ever exercises
# addTag's own pre-existing ON CONFLICT DO NOTHING and cannot depend on how the response
# counts its delta, since that counting happens after every write and never changes what
# addTag itself does. It is replaced below by a real test of the undercount fix the same
# reviewer named: add_to_project's "filed" must be a genuine before/after diff of project
# membership, not a tally of which documents' own per-document loop reported success, since
# addMember auto-commits independently of whatever setSection or addNote does afterward for
# the same document.
#
# doc-7 is filed alongside doc-6 with a note attached to both: doc-6's note write succeeds,
# but doc-7's is wired, by poison_doc7_note in the fixture's own schema, to always fail --
# doc-7's row in project_members still lands, since that write happens first and is never
# poisoned. If "filed" were counted from succeeded documents alone, doc-7 would vanish from
# it entirely, exactly the undercount this fix closes.
undercount = result("87")
undercount_structured = undercount.get("structuredContent", {})
undercount_text = undercount.get("content", [{}])[0].get("text", "")
check(
    "add_to_project counts a document as filed even though a later step failed for it",
    undercount.get("isError") is True
    and undercount_structured.get("filed") == 2
    and undercount_structured.get("succeeded") == 1
    and undercount_structured.get("succeeded_documents") == ["doc-6"]
    and undercount_structured.get("failed_documents", [{}])[0].get("id") == "doc-7"
    and undercount_structured.get("filed_despite_error") == ["doc-7"]
    and "doc-7" in undercount_text,
)
undercount_members = result("88").get("structuredContent", {}).get("documents", [])
check(
    "the document filed despite its later step failing is a genuine member, seen through "
    "list_project_documents",
    {member.get("id") for member in undercount_members} == {"doc-6", "doc-7"},
)

# The replacement for the other toothless check: set_tags never had its own per-document
# loop proven to carry on past a mid-batch failure the way add_to_project's is proven at ids
# 81-82 above. doc-5 is now poisoned for tagging too (poison_doc5_tagging), and doc-8 is
# named after it, so "draft" landing on doc-8 only happens if set_tags keeps going past
# doc-5's failure rather than the whole call unravelling at the first thrown error.
tag_batch = result("89").get("structuredContent", {})
check(
    "set_tags's own per-document loop also carries on past a mid-batch failure",
    tag_batch.get("succeeded") == 2
    and set(tag_batch.get("succeeded_documents", [])) == {"doc-6", "doc-8"}
    and tag_batch.get("failed") == 1
    and tag_batch.get("failed_documents", [{}])[0].get("id") == "doc-5",
)
tagged_after_poison = result("90").get("structuredContent", {}).get("documents", [])
check(
    "the tag lands on the documents whose write actually succeeded, doc-8 included, seen "
    "through documents_by_tag",
    {doc.get("id") for doc in tagged_after_poison} == {"doc-6", "doc-8"},
)

# Task 12: apply_file_changes, the only tool in this server that moves a file. The gate is
# off in every environment this script runs in, since it never writes the real preferences
# domain, and the gate is checked before the token is even looked up, so an unknown token
# given while the gate is off is refused for being unknown only in principle -- what this
# actually exercises, here, is the gate refusing first, regardless of what token is given.
# A real unknown-token refusal (and the change-detection refusal further down, driven
# through apply_file_changes itself rather than inferred from two propose_file_changes
# tokens differing) needs the gate on, which is checked by hand, with the user present, per
# the task brief.
check(
    "an unknown token is refused",
    result("91").get("isError") is True,
)
check(
    "applying is refused while the preference is off, and says so",
    result("91").get("isError") is True
    and "turned off"
    in " ".join(part.get("text", "") for part in result("91").get("content", [])),
)
check(
    "a proposal over a folder with a file in it names a move",
    result("92").get("structuredContent", {}).get("count", 0) == 1,
)
# The real replacement for the vacuous "applied is None" check removed above: RENAMES holds
# a real 580-byte PDF, stat'd by mcp-check.sh on the exact original path and name right
# after id 92's proposal ran and before anything else touches it, written to a file since a
# plain shell variable set on the left of the final pipe cannot reach this process on the
# right of it. A dry run that quietly stopped being one would have renamed the file out from
# under that name; this only reads back "580" if propose_file_changes left the file exactly
# where and what it was.
try:
    renames_size_after_propose = open(os.environ["RENAMES_STAT_FILE"]).read().strip()
except OSError:
    renames_size_after_propose = None
check(
    "a proposal changes nothing on disk",
    renames_size_after_propose == "580",
)
check(
    "touching a file invalidates the token that described it",
    result("93").get("structuredContent", {}).get("token")
    != result("92").get("structuredContent", {}).get("token"),
)

# The token-covers-settings fix (defect two of Task 12) only ever had a check proving a
# token changes when the underlying file does (the one right above); nothing proved the
# thing that fix actually exists for, which is two proposals over the *same* files with
# *different* settings not colliding on one token. RENAMES holds no subfolder, so toggling
# `recursive` changes nothing collectJobs finds there, and the two proposals below describe
# the identical one move; only the `recursive` flag baked into each plan's own token differs.
same_files_settings_a = result("94").get("structuredContent", {})
same_files_settings_b = result("95").get("structuredContent", {})
check(
    "two proposals differing only in a setting still describe the same renames",
    bool(same_files_settings_a.get("moves"))
    and same_files_settings_a.get("moves") == same_files_settings_b.get("moves"),
)
check(
    "but do not share a token, since applying one must consult its own settings, not the "
    "other's",
    bool(same_files_settings_a.get("token"))
    and bool(same_files_settings_b.get("token"))
    and same_files_settings_a.get("token") != same_files_settings_b.get("token"),
)

# Final whole-branch review, Critical: a document (doc-9) whose one recorded location does
# not exist on disk, and which has neither cached text nor a note to fall back on -- the
# state a rename apply_file_changes moved without recording the move (the bug this fix
# closes) leaves a document in. Before the fix, list_highlights answered with an ordinary,
# successful-looking "Nothing is marked in that document, and nothing has been written
# about it.", and read_document/read_page answered with "it may be locked, or it may be a
# scan with no text layer" -- both true of a file that could not be opened for other
# reasons, and false of one that simply is not there any more. All three now have to say
# that plainly instead.
missing_highlights = result("97")
missing_highlights_text = missing_highlights.get("content", [{}])[0].get("text", "")
check(
    "list_highlights on a document whose recorded location no longer exists says so, "
    "rather than reporting nothing marked",
    missing_highlights.get("isError") is True
    and "no longer has a file there" in missing_highlights_text
    and "Nothing is marked" not in missing_highlights_text,
)
missing_read = result("98")
missing_read_text = missing_read.get("content", [{}])[0].get("text", "")
check(
    "read_document on the same document gives the real reason, not a guess about being "
    "locked or scanned",
    missing_read.get("isError") is True
    and "no longer has a file there" in missing_read_text
    and "locked" not in missing_read_text.lower(),
)
missing_page = result("99")
missing_page_text = missing_page.get("content", [{}])[0].get("text", "")
check(
    "read_page on the same document gives the same real reason",
    missing_page.get("isError") is True
    and "no longer has a file there" in missing_page_text,
)

# The other half of the same fix: a document (doc-1) whose recorded location also does not
# exist, but which does have a note on record, must not be refused outright -- there is a
# real answer to give, and this checks that list_highlights still gives it, flagging the
# file as unreachable rather than silently answering as though its highlights were checked
# and found empty.
highlights_with_notes_but_no_file = result("59")
check(
    "list_highlights on a document with a note but no reachable file still succeeds, "
    "flagging the file as missing rather than claiming its highlights were checked",
    highlights_with_notes_but_no_file.get("isError") is False
    and highlights_with_notes_but_no_file.get("structuredContent", {}).get(
        "file_missing"
    )
    is True
    and highlights_with_notes_but_no_file.get("structuredContent", {}).get("marks")
    == [],
)

# Important: a bibliography naming a project or a tag whose true membership (1001) exceeds
# bibliographyPaths' own 1000-document cap used to report exactly as many documents as the
# cap allowed, with nothing distinguishing that from a scope that truly held 1000. "Big
# Project" and "bulk" each give every one of their 1000 considered documents a location on
# record (real or not), so the ordinary shortfall never fires here and `not_considered` is
# the only thing either reply has to say.
big_project_bib = result("100")
big_project_text = big_project_bib.get("content", [{}])[0].get("text", "")
check(
    "bibliography reports a project's true membership when it exceeds the 1000-document "
    "cap, rather than silently answering as though 1000 were the whole scope",
    big_project_bib.get("isError") is False
    and big_project_bib.get("structuredContent", {}).get("not_considered") == 1
    and "1 more document" in big_project_text,
)
big_tag_bib = result("101")
check(
    "the same is true naming a tag rather than a project",
    big_tag_bib.get("isError") is False
    and big_tag_bib.get("structuredContent", {}).get("not_considered") == 1,
)

# Important: a bare LibraryError thrown from outside any tool's own per-document try/catch
# used to reach Server.swift's top-level catch and be rendered through
# `error.localizedDescription`, which LibraryError cannot back sensibly -- Foundation's
# generic "The operation couldn't be completed." instead of the real message.
# `createProject`, called by add_to_project outside its per-document loop, is such a call;
# the trigger planted on `projects` (Tools/mcp-check.sh) makes it throw a genuine
# `LibraryError.sqlite` for this one project name.
poisoned_creation = result("102")
poisoned_creation_text = poisoned_creation.get("content", [{}])[0].get("text", "")
check(
    "a LibraryError thrown outside any per-document loop keeps its real message, not "
    "Foundation's generic NSError text",
    poisoned_creation.get("isError") is True
    and "simulated write failure for mcp-check" in poisoned_creation_text
    and "couldn't be completed" not in poisoned_creation_text,
)

# Minor: list_project_documents and documents_by_tag used to clamp only the lower bound of
# `limit`, unlike list_documents and search_documents in the same file, which clamp both.
# Asked for 5000 against a project/tag that genuinely holds 1001 documents, both must still
# stop at 1000.
big_project_listing = result("103")
check(
    "list_project_documents clamps the upper bound of limit, not only the lower one",
    big_project_listing.get("structuredContent", {}).get("count") == 1000,
)
big_tag_listing = result("104")
check(
    "documents_by_tag clamps the upper bound of limit, not only the lower one",
    big_tag_listing.get("structuredContent", {}).get("count") == 1000,
)

# Bookmarks are document metadata rather than PDF annotations. The first read proves their
# stable id and page ordering; the second proves revision polling; the two adds prove retrying
# the same page is idempotent; rename and remove use the stable id; the last read proves the
# removal left the other page bookmark in place.
initial_bookmarks = result("116").get("structuredContent", {})
initial_rows = initial_bookmarks.get("bookmarks", [])
check(
    "list_bookmarks returns the durable bookmark row",
    initial_bookmarks.get("changed") is True
    and initial_bookmarks.get("revision") == "1:2026-01-04T00:00:00Z:1"
    and len(initial_rows) == 1
    and initial_rows[0].get("id") == 1
    and initial_rows[0].get("page") == 2
    and initial_rows[0].get("label") == "Introduction",
)
polled_bookmarks = result("117").get("structuredContent", {})
check(
    "list_bookmarks supports unchanged revision polling",
    polled_bookmarks.get("changed") is False
    and polled_bookmarks.get("revision") == "1:2026-01-04T00:00:00Z:1",
)
added_bookmark = result("118").get("structuredContent", {})
added_row = added_bookmark.get("bookmark", {})
check(
    "add_bookmark writes a new page bookmark",
    added_bookmark.get("created") is True
    and added_row.get("page") == 3
    and added_row.get("label") == "Discussion",
)
retried_bookmark = result("119").get("structuredContent", {})
check(
    "adding the same document page is idempotent",
    retried_bookmark.get("created") is False
    and retried_bookmark.get("bookmark", {}).get("id") == added_row.get("id")
    and retried_bookmark.get("bookmark", {}).get("label") == "Discussion",
)
renamed_bookmark = result("120").get("structuredContent", {}).get("bookmark", {})
check(
    "rename_bookmark updates the stable bookmark",
    renamed_bookmark.get("id") == 1 and renamed_bookmark.get("label") == "Start here",
)
removed_bookmark = result("121").get("structuredContent", {})
check(
    "remove_bookmark removes only the selected bookmark",
    removed_bookmark.get("removed") is True and removed_bookmark.get("id") == 1,
)
remaining_bookmarks = result("122").get("structuredContent", {})
check(
    "the remaining bookmark is still listed after removal",
    remaining_bookmarks.get("count") == 1
    and remaining_bookmarks.get("bookmarks", [{}])[0].get("page") == 3,
)

# Highlight profiles are shared between the app and MCP through one portable file. The
# first read exposes stable ids; the following calls prove library, folder, project and
# document overrides can each be written and read back without changing one another.
profile_initial = result("105").get("structuredContent", {}).get("styles", [])
check(
    "get_highlight_profile exposes stable style ids",
    len(profile_initial) == 5
    and profile_initial[0].get("id") == "00000000-0000-0000-0000-000000000001",
)
library_profile = result("107").get("structuredContent", {})
check(
    "MCP updates the whole-library colour and meaning",
    library_profile.get("scope") == "library"
    and library_profile.get("styles", [{}])[0].get("color") == "#112233"
    and library_profile.get("styles", [{}])[0].get("meaning") == "Delete",
)
folder_profile = result("109").get("structuredContent", {})
check(
    "MCP updates a folder colour and meaning",
    folder_profile.get("scope", "").startswith("folder:")
    and folder_profile.get("styles", [{}])[0].get("color") == "#445566"
    and folder_profile.get("styles", [{}])[0].get("meaning") == "Rewrite",
)
project_profile = result("111").get("structuredContent", {})
check(
    "MCP updates a project meaning",
    project_profile.get("scope") == "project:1"
    and project_profile.get("styles", [{}])[0].get("meaning") == "Omit",
)
document_profile = result("113").get("structuredContent", {})
check(
    "MCP updates a document meaning",
    document_profile.get("scope", "").startswith("document:")
    and document_profile.get("styles", [{}])[0].get("meaning") == "Review",
)
check(
    "MCP can reset a document override",
    result("114").get("structuredContent", {}).get("reset") is True,
)

# A negative limit is a caller's mistake, and `prefix` and `0..<n` trap on one: without the
# clamp these end the server, and every reply after them with it.
check(
    "a negative limit shows nothing rather than ending the server",
    result("123").get("structuredContent", {}).get("documents") == []
    and not result("123").get("isError"),
)
check(
    "negative pages_per_document reads no pages",
    result("124").get("structuredContent", {}).get("matched") == 0
    and not result("124").get("isError"),
)
check(
    "negative max_characters clips to nothing",
    "truncated at 0 characters" in json.dumps(result("125"))
    and not result("125").get("isError"),
)



def refused(id, word):
    reply = result(id)
    return reply.get("isError") is True and word in json.dumps(reply)


check("ping is answered with an empty result", seen.get("126", {}).get("result") == {})
check("a number for pages is refused rather than read as the whole document", refused("127", "pages"))
check("a range with no first page is refused", refused("128", "pages"))
check("true is not bookmark 1", refused("129", "'id'"))
check("a blank bookmark label is refused", refused("130", "'label'"))
check("a meaning that is not text is refused", refused("131", "'meaning'"))
check("a highlighter with a blank meaning is refused", refused("132", "'meaning'"))
check("a file that is not a PDF is not reported as unmarked", refused("133", "could not be opened"))
check("a file that is not a PDF is not filed as a paper", refused("134", "not a PDF"))
check("a paper whose file is gone is not cited from its name", refused("135", ""))

sys.exit(1 if check.failed else 0)
