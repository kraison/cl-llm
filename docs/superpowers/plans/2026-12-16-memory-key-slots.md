# An endpoint vector's edge and a banner's beliefs: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. The coding tasks went to `local-agent` workers.

**Goal:** an endpoint vector gets a `vector-of` edge to its thing's node,
and a banner's note and link stop being key slots (#111).

**Architecture:** `touch-endpoints` writes the edge when it makes a
vector, finding the node with the engine's
`graph-db.spacetime:source-node` (kraison/vivace-graph#647); a sweep
links the rest. Capture writes a banner's link as a `links-to` belief,
as it writes `annotates`.

**Tech stack:** Common Lisp (SBCL), FiveAM, vivace-graph's spacetime.

**Spec:** `docs/superpowers/specs/2026-12-16-memory-key-slots-design.md`.

## Global constraints

- Lisp: spaces only, 80 columns at most, terse comments pointing at
  #111 or the design.
- This repo is public: no host names, no private project names.
- A belief write never fails because a thing has no node or an
  ambiguous one; a store written before this still opens;
  `nearest-endpoints` and `banner-listing` answer as before (the
  banner golden `tests-memory/golden/banners.sexp` does not change).
- `bn-note` and `bn-link` stay in `define-memory-store`'s schema.
- Names, exactly: `vector-of`, `make-vector-of`, `links-to`,
  `link-endpoint-vectors`, `endpoint-vector-node`.

## Review focus

1. A belief on a value endpoint (a namespace with no source): no edge,
   no lookup error. Test in Task 1.
2. The thing's node made earlier in the same transaction (the
   application's `*ensure-endpoint*` hook runs first): linked. Test in
   Task 1.
3. A recapture that changes a banner's link to another note: one
   current `links-to`, to the new note. Test in Task 2.
4. A banner whose `[[name]]` names a note not in the store: the belief
   is written (key only), the capture succeeds. Test in Task 2.
5. Duplicate vectors of one endpoint (R-a): the sweep links each.
   Test in Task 1.

---

### Task 1: the vector's edge, its sweep and its reader

**Files:** modify `memory/schema.lisp`, `memory/profile.lisp`,
`memory/packages.lisp`; create `tests-memory/vector-edge-tests.lisp`,
last in `cl-llm/memory/tests`' components in `cl-llm.asd`.

**Interfaces (produces):**
- `define-memory-store` declares `(gdb:def-edge vector-of () () ,graph-name)`.
- `touch-endpoints`: after `make-endpoint-vector`, when
  `(st:source-node graph namespace key)` returns a node, `(make-vector-of
  :graph graph :from ev :to node)`. Not for a vector it only clears.
- `(link-endpoint-vectors graph &key limit) => (values linked more-p)`
  in `memory/profile.lisp`: every live `endpoint-vector` with no live
  outgoing `vector-of` edge whose endpoint `source-node` finds, at most
  LIMIT, edges written in one transaction per call; an endpoint with no
  node is not collected, so MORE-P is true only when a further linkable
  vector exists.
- `(endpoint-vector-node vertex &key (graph (gdb::node-graph vertex)))`:
  the node at the end of VERTEX's live `vector-of` edge, or NIL.
- Exported from `cl-llm.memory`: `vector-of`, `link-endpoint-vectors`,
  `endpoint-vector-node`.

- [ ] **Step 1: failing tests** (fixture: copy the store and a source of
  a thing namespace from an existing memory test; grep `tests-memory/`
  for names first; prefix `ve-`):
  - `ve-a-new-vector-has-its-thing`: `record-belief` on a thing with a
    node: its vector has one `vector-of` edge; `endpoint-vector-node`
    is the node.
  - `ve-a-value-endpoint-has-none`: a belief whose object is a value:
    the object's vector has no edge; the write succeeds.
  - `ve-the-node-made-in-the-same-transaction`: the node and the belief
    in one transaction (bind `*ensure-endpoint*` to a maker, as the
    write tests do): linked.
  - `ve-an-ambiguous-endpoint-has-none`: two sources of the namespace
    with the key: no edge, the belief written.
  - `ve-the-sweep-links-a-vector-made-before-its-node`, and a second
    call links nothing.
  - `ve-the-sweep-does-not-stall`: more than `:limit` vectors with no
    node, then one with a node: a loop that stops when a call links
    nothing links it.
  - `ve-duplicate-vectors-each-linked`.
- [ ] **Step 2:** run; they fail.
- [ ] **Step 3:** implement.
- [ ] **Step 4:** verify: `~/.cache/cl111/run-memory.sh` exits 0.
- [ ] **Step 5:** commit: `memory: an endpoint vector's edge to its
  thing (#111)`.

### Task 2: a banner's link as a belief

**Files:** modify `memory/capture.lisp`, `memory/banners.lisp`; tests in
`tests-memory/banner-tests.lisp`.

**Interfaces:** `%capture-banner` stops setting `bn-note` and `bn-link`
(new and copied banners alike) and, when the banner has a link, calls
`%assert-from-file graph (cons :banner key) "links-to" (cons
:memory-note link) :producer producer :method kind :extent extent`;
without a link, retracts PRODUCER's current open `links-to` on the
banner (as `%retract-stale-superseded-by` does). A banner the file no
longer carries has its `links-to` retracted with its `annotates`
(`%retract-removed-banners`). `banner-listing` reads the link as the
object key of the banner's current `links-to` belief
(`st:claims-touching graph 'belief :banner key :role :subject
:relation "links-to" :current t`), NIL without one.

- [ ] **Step 1: failing tests** (prefix `bl-`; the fixtures in
  `tests-memory/fixtures/banners/`):
  - `bl-a-link-is-a-belief`: after capture, a banner with a link has one
    current `links-to` belief to the note; one without has none.
  - `bl-the-link-changed`: recapture with the link changed: one current
    `links-to`, to the new note.
  - `bl-the-link-removed`, `bl-the-banner-removed`: retracted.
  - `bl-a-link-to-a-missing-note`: the belief is written; the capture
    succeeds.
  - `bl-the-slots-are-not-written`: a new banner's `bn-note` and
    `bn-link` are unbound.
  - The existing banner golden test passes unchanged.
- [ ] **Step 2:** run; they fail.
- [ ] **Step 3:** implement.
- [ ] **Step 4:** verify: `~/.cache/cl111/run-memory.sh` exits 0.
- [ ] **Step 5:** commit: `memory: a banner's link is a belief; its note
  and link slots are not written (#111)`.

### Task 3: documents and the branch (session)

- [ ] `docs/agent-memory.md`: the endpoint index (the edge, the sweep,
  the reader) and banners (the `links-to` belief, the two slots left for
  the migration); `docs/architecture.md`'s memory figure.
- [ ] Coverage of the change read; deletion mutations on the edge write,
  the sweep's guard and the link belief.
- [ ] `Ready for review:` on #111, after vivace-graph#647 lands.
