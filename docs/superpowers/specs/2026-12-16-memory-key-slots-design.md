# Memory records that name a record by key: their edges

kraison/cl-llm#111. Decided 2026-12-16 (Kevin, on the issue): an
endpoint vector gets an edge to its thing's node, and a banner's note
and link stop being key slots. Short design: the change is small and
its choices are made.

## The problem

Two records in this library name another record by key strings in
slots, with no edge to it. An endpoint vector names its endpoint by
`ev-namespace` and `ev-key`; a banner names its note by `bn-note` and
the note its first `[[name]]` points at by `bn-link`. The engine's
model is that a relationship between records is an edge (the ruling of
2026-12-15; kraison/vivace-graph#630, #632, #646).

## Decided

- **The endpoint vector** gets a derived edge to its thing's node. The
  key slots stay the truth; a value endpoint (text, an instant, a
  score) has no node and keeps its key only.
- **The banner** drops `bn-note`, since the `annotates` belief already
  joins a banner to its note by edges, and its link becomes a belief
  from the banner to the note it names. The banner's text keeps the
  `[[name]]` as written.
- **The lookup** of a thing's node inside the writer's transaction is
  the engine's: kraison/vivace-graph#647 exports
  `graph-db.spacetime:source-node`, the same-store lookup write-time
  linking uses. Chosen over a copy of it built here from the engine's
  exported parts, which would have to keep the engine's rules (same
  store, ambiguity, deleted records) in step by hand.

## Goals, non-goals, anti-goals

- Goals: from a search hit's vector, the thing is one hop; every
  relationship a banner has is walkable.
- Non-goals: the embedding as a slot of the thing (a value endpoint has
  no node, so the index would have two homes); moving a stored store
  (kraison/vivace-graph#636 does that, once, for every such change).
- Anti-goals: a belief write that fails because a thing has no node; a
  store written before this that no longer opens; a change to what
  `nearest-endpoints` or `banner-listing` answers.

## The endpoint vector

- `define-memory-store` declares `(gdb:def-edge vector-of () () GRAPH)`:
  slotless, from a vector to its thing's node.
- `touch-endpoints`, when it makes a vector, finds the node with
  `st:source-node` in the writer's transaction and writes the edge. No
  node, or an ambiguous one: no edge, and the write goes on.
- A vector it only clears (`copy`, `save`) keeps its node id and so its
  edge; one without an edge is not linked there, which would add an
  adjacency probe to every belief write.
- `link-endpoint-vectors (graph &key limit) => (values linked more-p)`
  links every vector with no live `vector-of` edge whose endpoint now
  has a node, in short transactions. An endpoint with no node is not
  collected, so a loop that stops when a call links nothing cannot
  stall on it (as kraison/vivace-graph#646's sweep). For a vector made
  before its thing's node, a namespace given a source later, and the
  migration.
- `endpoint-vector-node (vertex &key graph)`: the vector's thing node
  along its edge, or NIL. `nearest-endpoints` is unchanged.
- Duplicate vectors of one endpoint (R-a) each get their edge.

## The banner

- Capture writes `(:banner . KEY) "links-to" (:memory-note . NAME)`
  through `%assert-from-file`, as it writes `annotates`, with the
  banner's kind as `method` and the same extent. A banner that no
  longer has a link has its producer's current `links-to` retracted; a
  banner the file no longer carries has it retracted with its
  `annotates`.
- `banner-listing` reads a banner's link from its current `links-to`
  belief.
- `bn-note` and `bn-link` are no longer written or read, and stay in
  the schema until the migration removes them, so a store written
  before this still opens. A new banner leaves them unbound; a stored
  one keeps its old values, which nothing reads.

## Tests

- A belief on a thing with a node: its new vector has one `vector-of`
  edge to the node; on a value endpoint: none; the node made earlier in
  the same transaction: linked; an ambiguous endpoint: none, the belief
  written.
- `link-endpoint-vectors`: links a vector made before its node; a
  second call links nothing; more vectors than `:limit` without a node
  ahead of one with a node: a stop-when-nothing-linked loop links it.
- `endpoint-vector-node`; duplicate vectors each linked.
- A banner with a link: one current `links-to` belief to the note; the
  link removed from the file: retracted; the banner removed: retracted;
  a correction of the link: the series' correction path.
- `banner-listing` gives the same rows as before: its golden
  (`tests-memory/golden/banners.sexp`) does not change, nor does the
  capture golden, which lists only `content` beliefs.

## Documents

`docs/agent-memory.md` (the endpoint index and banners),
`docs/architecture.md`'s memory figure, and the issue.

## Calls I made

- The relation name `links-to`, the edge class `vector-of`, and the two
  function names.
- The old banner slots stay in the schema until the migration.
- A cleared vector is not linked in `touch-endpoints`; the sweep links
  it.
- A reader for the vector's node, `endpoint-vector-node`, rather than a
  new shape for `nearest-endpoints`' answer.
