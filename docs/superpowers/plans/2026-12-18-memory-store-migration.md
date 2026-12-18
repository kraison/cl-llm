# The memory store's migration steps: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. The coding tasks go to `local-agent` workers.

**Goal:** a memory store written before #111 moves to #111's forms
through the engine's store migration, and `bn-note` and `bn-link`
leave the schema (#112).

**Architecture:** two steps declared with
`graph-db:def-store-migration` in a new `memory/migrate.lisp`. The
banner step, before serving, writes each banner's `links-to` belief
as capture writes it and drops the two stored slot values; the vector
step, after serving, loops `link-endpoint-vectors`. A two-image script
writes a store with the library before #111 and migrates it with this
one.

**Tech stack:** Common Lisp (SBCL), FiveAM, vivace-graph's spacetime
and store migration.

**Spec:** kraison/cl-llm#112; the engine's design,
kraison/vivace-graph `docs/superpowers/specs/2026-12-17-store-migration-design.md`
sections 4 and 8 (a copy at `~/.cache/cl112/engine/`).

## Global constraints

- Lisp: spaces only, 80 columns at most, terse comments that point at
  #112 or this plan.
- This repo is public: no host names, no private project names.
- Names, exactly: steps `"cl-llm.memory/banner-links"` and
  `"cl-llm.memory/endpoint-vectors"`; functions
  `banner-links-pending-p`, `move-banner-links`,
  `endpoint-vectors-pending-p`, `link-all-endpoint-vectors`. Not
  exported.
- No engine change. If the engine refuses something (an old store
  whose banner type lost two slots will not open, say), stop and
  report it with the error; do not work around it here.
- `tests-memory/golden/banners.sexp` does not change. No existing
  test changes except the four slot assertions Task 1 names.
- Do not commit a report or scratch file.

## Calls made in this plan (for Kevin's review)

- **A banner's link comes from its stored text,** `%first-link` of
  `bn-text`, as capture finds it, not from the stored `bn-link`. A
  banner recaptured by #111's code carries its old `bn-link` along
  (a save keeps a stored value), so copying it could revive a link the
  note no longer has. For a banner #111 never touched the two agree.
- **The belief's producer is the banner's own `annotates` belief's,**
  its method `bn-kind`, its extent `memory-banner-validity-extent` of
  the node: what capture wrote it with. A banner with no current, open
  `annotates` (no longer in its note) gets no `links-to`; its slots
  are still dropped.
- **The banner step runs `:after "graph-db.spacetime/link-claims"`,**
  so the library writes into a store already in the engine's forms.
- **The two-image test's old side** is the engine at c2a61ca (the
  engine's own migration test's base) and this library at 4d5c4c3
  (main before #111's merge).

## Review focus

1. Any store an image opens once `cl-llm/memory` is loaded is asked
   both checks: one with no memory types answers false, without an
   error. Test `mig-a-graph-without-memory-types-is-not-pending`.
2. A stale stored `bn-link`: the belief follows the text. Test
   `mig-stale-link-follows-the-text`.
3. A banner no longer in its note: slots dropped, no `links-to`. Test
   `mig-a-removed-banner-gets-no-link`.
4. A second run writes nothing: no new belief version. Test
   `mig-old-banner-moves`.
5. A vector whose endpoint has no node: no edge, and the run ends.
   Test `mig-unlinked-vectors-are-linked`.

---

### Task 1: the two steps, the schema, the in-image tests, the note

**Files:**
- Create: `memory/migrate.lisp` (last in `cl-llm/memory`'s components)
- Modify: `memory/schema.lisp` (drop `bn-note`, `bn-link` from
  `memory-banner`), `memory/packages.lisp` (drop their exports),
  `cl-llm.asd`, `tests-memory/harness.lisp`,
  `tests-memory/banner-tests.lisp:119,123,461-462`,
  `docs/agent-memory.md` (around line 664), `docs/architecture.md:156`
- Create: `tests-memory/migrate-tests.lisp` (last in
  `cl-llm/memory/tests`)

**Interfaces:**
- Produces: `(banner-links-pending-p graph)` → generalized boolean;
  `(move-banner-links graph &key (limit 500))` → `(values t (list
  :banners N :links M))`; `(endpoint-vectors-pending-p graph)` →
  generalized boolean; `(link-all-endpoint-vectors graph &key (limit
  500))` → `(values t (list :vectors N))`. Contracts: the engine's
  design 4.1 and `store-migration.lisp`.
- Consumes: `gdb:lookup-node-type-by-name` (false when the graph has
  no such type), `gdb:data` (a node's stored alist; match entries by
  `symbol-name`, as `gdb:drop-stored-slots` does),
  `gdb:drop-stored-slots`, `%first-link`, `%assert-from-file`,
  `memory-banner-validity-extent`, `%open-p`, `%sweep-candidates`,
  `link-endpoint-vectors`. How the engine's own tests open with
  `:if-migration-pending :migrate` (lines 425-520) and edit a store's
  record (72-83): `~/.cache/cl112/engine/tests/store-migration-tests.lisp`.

- [ ] **Step 1: Tests.** In `harness.lisp`, `(%stored-entry node
  name)`: the entry of `(gdb:data node)` whose car's `symbol-name` is
  NAME, or NIL (grep `tests-memory/` first: the name must be new). In
  `banner-tests.lisp`, the four `(is-false (slot-boundp node
  'mem:bn-...))` become `(is (null (%stored-entry node "BN-...")))`,
  and `bl-the-slots-are-not-written`'s docstring says "stores no
  BN-NOTE or BN-LINK entry (#111, #112)". In `migrate-tests.lisp`,
  with a helper that writes stored entries `cl-llm.memory::bn-note`
  and `cl-llm.memory::bn-link` onto a banner (copy, push onto
  `gdb:data`, save), as a store written before #111 holds them:
  - `mig-steps-are-declared-in-order`: `gdb:store-migration-order`
    puts `"graph-db.spacetime/link-claims"` before
    `"cl-llm.memory/banner-links"`; the banner step is
    `:before-serving`, the vector step `:after-serving`.
  - `mig-a-graph-without-memory-types-is-not-pending`: a graph made
    with no `define-memory-store`: both checks false, no error.
  - `mig-a-fresh-store-records-both-steps`: a new memory store's
    record names both steps; close and a plain open signal nothing.
  - `mig-old-banner-moves`: the banners fixture captured; the entries
    written on `"stale#1"` (`"stale"`, `"hosts-now"`) and
    `"update#1"` (`"update"`, `""`); the banner check is true;
    `move-banner-links`; no banner has either entry; the check is
    false; `banner-listing` equals the golden; `"stale#1"` has one
    current `links-to`, to `"hosts-now"`, and the count of its
    `links-to` versions is what it was before the run; a second run
    changes neither.
  - `mig-stale-link-follows-the-text`: the entry `bn-link`
    `"no-such-note"` on `"stale#1"`, whose text links `[[hosts-now]]`:
    after the run its one open `links-to` is to `"hosts-now"`.
  - `mig-a-removed-banner-gets-no-link`: a banner removed from its
    note by a recapture, the entries then written on its node: after
    the run, no entry and no open `links-to` on it.
  - `mig-open-refuses-then-migrates`: entries written, the two
    cl-llm steps removed from the store's record (a store made before
    them), closed; a plain `open-graph` signals
    `gdb:store-migration-pending`; with `:if-migration-pending
    :migrate` it opens, with no entry left and `banner-listing` as
    the golden; a plain reopen signals nothing.
  - `mig-unlinked-vectors-are-linked`: a vector touched before its
    note's node exists (as
    `ve-the-sweep-links-a-vector-made-before-its-node` makes one) and a
    value endpoint's vector; the vector check is true;
    `gdb:migrate-store`; the note's vector has one `vector-of` edge to
    its node, the value one none; the check is false; a second
    `migrate-store` leaves one edge.
- [ ] **Step 2:** run `~/.cache/cl112/run-memory.sh` as written: the
  new tests fail (undefined functions, unknown steps).
- [ ] **Step 3: Code.** `migrate.lisp`: the two `def-store-migration`
  forms (`:after '("graph-db.spacetime/link-claims")` on the banner
  step) and the four functions. Both checks return false first when
  the graph lacks the type. The banner check and the banner run's
  scan read under `gdb:with-read-snapshot`; the run then works LIMIT
  banners to a `gdb:with-transaction`, re-reading each node: when the
  banner has a current `annotates` belief with an open validity and
  `(%first-link (bn-text node))` is non-NIL, `%assert-from-file` its
  `links-to`, `(cons :memory-note link)`, with the calls above; then
  `drop-stored-slots` both names. The vector check is
  `%sweep-candidates` with LIMIT 1 finding a pair; its run loops
  `link-endpoint-vectors` until it links 0 or answers no MORE-P.
  Drop the two slots and exports.
- [ ] **Step 4: Docs.** `docs/agent-memory.md`: the "stay in the
  schema until" sentence becomes the upgrade note: a store written
  before #112 opens with `:if-migration-pending :migrate` (the banner
  step), then `(gdb:migrate-store graph)` on a thread of its own links
  the vectors; a fresh store needs nothing. `docs/architecture.md:156`
  likewise. Leave `docs/architecture/memory.svg` alone.
- [ ] **Step 5:** run `~/.cache/cl112/run-memory.sh` as written
  (about 2.5 minutes): every check passes.
- [ ] **Step 6:** commit: `memory: the store's migration steps for
  banners and endpoint vectors (#112)`.

### Task 2: the two-image test and its CI step

**Files:**
- Create: `tests-memory/migrate-across-versions.sh` (executable),
  `tests-memory/migrate/old.lisp`, `tests-memory/migrate/new.lisp`
- Modify: `.github/workflows/test.yml` (checkout `fetch-depth: 0`; a
  step after link-restart), `docs/agent-memory.md`, `docs/ci.md`

**Interfaces:**
- Consumes: Task 1's steps. Pattern: `tests-memory/link-restart.sh`.
- Produces: `MIGRATE_REGISTRY="<new engine>:<deps>"
  [MIGRATE_ENGINE_GIT=<a vivace-graph clone>]
  tests-memory/migrate-across-versions.sh`, exit 0 when every check
  passed. `MIGRATE_ENGINE_GIT` defaults to the registry's first entry.

- [ ] **Step 1: The script.** Constants `OLD_ENGINE=c2a61ca2a076895e77d047f5032a44af65040ce1`,
  `OLD_CL_LLM=4d5c4c3d8db054cf0f14ddf325cddea93457ea41`. A scratch
  directory from `mktemp -d`; `git archive` each old commit into it
  (no worktree); `XDG_CACHE_HOME` inside it; removal guarded with
  `${DIR:?}`. Image one runs the old library on the old engine, image
  two this tree on the registry's engine. Each image prints where
  ASDF found `graph-db` and `cl-llm` and fails unless those are the
  trees the script named (Quicklisp's local-projects may hold other
  checkouts).
- [ ] **Step 2: `old.lisp`.** The banners fixture captured with
  producer `"claude-code/test"`; vectors touched for
  `(:memory-note . "plain")` and one value endpoint; a belief of
  `"relates-to"` between two notes; `banner-listing` written readably
  to the scratch directory.
- [ ] **Step 3: `new.lisp`.** `"relates-to"` declared a link before
  the open, as an application would; a plain open signals
  `gdb:store-migration-pending` naming both
  `"graph-db.spacetime/link-claims"` and `"cl-llm.memory/banner-links"`;
  `:if-migration-pending :migrate` opens it; `banner-listing` equals
  image one's; no banner holds either entry; `recall` still answers
  the `"relates-to"` belief; `gdb:migrate-store` gives the `"plain"`
  vector its edge and the value one none; close, a plain reopen
  signals nothing, and both cl-llm checks are false.
- [ ] **Step 4: CI and docs.** The workflow step:
  `MIGRATE_REGISTRY="$D/vivace-graph:$D/cl-temporal-extent"
  tests-memory/migrate-across-versions.sh`. One line each in
  `docs/agent-memory.md` and `docs/ci.md`.
- [ ] **Step 5:** run `~/.cache/cl112/run-across.sh` as written:
  exit 0.
- [ ] **Step 6:** commit: `test: a store from before #111 migrated
  across versions (#112)`.

### After the tasks (the session)

Mutation checks (each test fails with its line removed: the drop, the
`links-to` write, the type guard, the `:after`, the text-over-slot
choice); `tests/coverage.sh` and `tests/coverage-report.py changed`;
`docs/architecture/memory.svg` loses the two slots (the diagrams
skill); the issue updated.
