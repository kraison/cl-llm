# cl-llm architecture

Drawn from main at 3a672e2, 2026-12-04; the memory store's figure
was brought up to 1be6801 on 2026-12-15 (#110: a belief that is a
link), to the `memory-key-slots-111` branch on 2026-12-16 (#111: an
endpoint vector's `vector-of` edge; a banner's note and link as
beliefs), and to the `store-migration-112` branch on 2026-12-18
(#112: the banner's `bn-note` and `bn-link` slots gone). Each figure
names the files it rests on. The figures are SVG files drawn by
`docs/architecture/figures.py`, with every box placed by hand, using
the shared helpers in `svgfig.py` (vendored). When a change alters what
a figure shows, edit that figure's function, run
`python3 docs/architecture/figures.py`, look at the result, and update
this page's date and commit.

cl-llm is a library of fourteen ASDF systems, not counting the test
and live ones, so there is no single process to draw. The core, `cl-llm`, sends a conversation to a model
and starts no thread. The other systems are built on it, apart from the
agent memory, which deliberately does not load it. Only the memory's
MCP server runs as a process of its own.

- [The language-model side](#the-language-model-side)
- [The agent side](#the-agent-side)
- [A call, step by step](#a-call-step-by-step)
- [The memory server](#the-memory-server)
- [The endpoint indexer](#the-endpoint-indexer)
- [The memory store](#the-memory-store)
- [Conversations and retrieval](#conversations-and-retrieval)
- [Files on disk](#files-on-disk)

## The language-model side

Everything that talks to a model goes through the core. `rag` chunks,
embeds, stores and searches documents, and its embedder posts through
the core's retry layer. `rag/vivace` keeps those chunks in a graph
store. `harness` runs a named persona as a bounded, guarded call.
`rag/chat` builds one grounded chat turn from three harness runs. The
conversation store protocol is in the core, which also has a file
store; `conversation/vivace` adds two graph ones. `eval` and `rag/eval`
score answers and evidence.

![The language-model side](architecture/llm.svg)

Left out: rag/eval's use of eval's report; the test, live and bench
systems.

*Drawn from:* `cl-llm.asd` (each `:depends-on`), `src/facade.lisp`,
`src/retry.lisp`, `rag/embed.lisp`, `rag/answer.lisp`,
`rag-chat/turn.lisp`, `harness/guard.lisp`, `harness/run-persona.lisp`,
`vivace/store.lisp`, `conversation-vivace/store.lisp`,
`conversation-vivace/turn-store.lisp`, `eval/run.lisp`,
`rag-eval/scorers.lisp`.

## The agent side

`agent` gives a model nine tools over the agent memory and its
evidence. They are ordinary cl-llm tools, so `send` and the tool loop
run them; `agent/mcp` serves the same tools to an MCP client.
Retrieval fuses evidence from rag's sources and from `rag/claims`,
which turns a store's claims into rag evidence. The memory is built on
vivace-graph's temporal claims. It is handed an embedding function
rather than loading rag, which keeps it free of the core.

![The agent side](architecture/agent.svg)

Left out: the agent's `annotate-banners`, which calls the core's `ask`
with three of the tools; and the identity check a TCP client passes
before it is served, which the memory server figure shows.

*Drawn from:* `cl-llm.asd`, `agent/agent.lisp`,
`agent/memory-tools.lisp`, `agent/planner-tools.lisp`,
`agent/extract.lisp`, `agent/accounting.lisp`,
`agent/prolog/query.lisp`, `agent/mcp/adapter.lisp`,
`claims/source.lisp`, `memory/index.lisp`.

## A call, step by step

`send` appends the user's message, then either makes one
`chat-request` or, with tools, runs the tool loop: a request per turn,
each tool-use part run in turn, the results sent back as one message,
for at most eight turns. A provider is a class with one method per
step, encoding the turn and decoding the reply; there is no registry,
the caller passes the provider. Every request goes through
`request-with-retry` and then `perform-request`, the only code that
knows about dexador. A streamed call takes the same path to an open
stream, which the caller reads one event at a time.

![A call, step by step](architecture/request.svg)

Left out: the mock provider, which answers from a script without HTTP;
and the error translation, which the caption summarises.

*Drawn from:* `src/facade.lisp`, `src/tool-loop.lisp`,
`src/tools.lisp`, `src/protocol.lisp`, `src/providers/anthropic.lisp`,
`src/providers/openai.lisp`, `src/retry.lisp`, `src/http.lisp`,
`src/streaming.lisp`, `src/sse.lisp`.

## The memory server

The agent memory runs as an MCP server in one of two ways. The solo
server, `scripts/memory-mcp.lisp`, is one process per client on stdio,
and its main thread runs every tool call. The image,
`scripts/memory-image.lisp`, is one long-lived process: a listener
thread accepts TCP connections and starts a thread for each, and a
client that speaks only stdio reaches it through the relay,
`scripts/memory-mcp-client.lisp`. Both open the same store, but never
at the same time: the store's clock lock and `.dirty` marker refuse a
second process. In both, a SIGTERM is forwarded to the main thread,
whose exit hook stops the indexer, then the listener, then closes each
store and the clock.

![The memory server](architecture/server.svg)

Left out: the identity check on a connection's first line (a secret
from a principals file, or a peer lookup); and SWANK's own threads.

*Drawn from:* `scripts/memory-mcp.lisp`, `scripts/memory-image.lisp`,
`scripts/memory-mcp-client.lisp`, `scripts/run-memory-mcp.sh`,
`scripts/run-memory.sh`, `agent/mcp/listener.lisp`,
`agent/mcp/identity.lisp`, `agent/mcp/config.lisp`,
`memory/index.lisp`.

## The endpoint indexer

The memory tools write and then notify. One worker thread keeps the
semantic index behind them. It waits under its lock, then drains with
no lock held: it embeds each dirty endpoint outside any transaction and
stores the vector in one. Each pass chooses the next wait. After an
error the wait is hard, and a notify cannot cut it short: so an
embedder outage costs one failed round trip per backoff, not one per
write.

![The endpoint indexer](architecture/indexer.svg)

Left out: `materialise-endpoint-vectors` and the passes an endpoint
gets when its profile changes while it is being embedded
(`*embed-passes*`).

*Drawn from:* `memory/index.lisp` (the struct, `%indexer-loop`,
`%indexer-await`, `%indexer-pass`, `%indexer-prepare`, `notify-`,
`wait-` and `stop-endpoint-indexer`), `agent/memory-tools.lisp`.

## The memory store

The store is one vivace-graph graph. A belief is a temporal claim:
a subject and, for a binary belief, an object, each a namespace and a
key, with a producer, a standing and two extents, when it held and
when it was stored. A decision is not a record of its own: it is the
trace claims that share a decision id. Notes and their banners are
sources, so a claim about one gets the engine's edge to it; every
other endpoint is only a namespace and key. A host can declare a
relation a link (`declare-link-relation`): a belief of it whose
object is a thing with a node is then stored as the edge between the
two things' nodes, a `belief-link`, and read like any other belief.
An endpoint vector holds one endpoint's embedding for one model, and
when the endpoint is a source, a `vector-of` edge to its node (#111).
A banner names its note and its link only through its `annotates` and
`links-to` beliefs; its `bn-note` and `bn-link` slots are no longer
written. A store written before #112 opens with `:if-migration-pending
:migrate` and a `:migration-backup` directory, then
`(gdb:migrate-store graph)` on a thread of its own links the vectors; a
fresh store needs nothing.

![The memory store](architecture/memory.svg)

Left out: the engine's indexes and unique constraints on the claim
families; the vocabularies (`docs/agent-memory.md` lists them).

*Drawn from:* `memory/schema.lisp`, `memory/links.lisp`,
`memory/write.lisp`,
`memory/trace.lisp`, `memory/capture.lisp`, `memory/banners.lisp`,
`memory/cite.lisp`, `memory/recall.lisp`, `memory/profile.lisp`
(`touch-endpoints`, `link-endpoint-vectors`), and vivace-graph's
`spacetime/claim.lisp` and `spacetime/link.lisp` (`source-node`).

## Conversations and retrieval

A conversation is a list of messages, each a list of parts. A stored
conversation wraps one with an owner, a title, a summary and turn
annotations, and is saved as JSON: to a file, or into one graph
vertex. In retrieval, a document is split into chunks that name it by
id. A chunk goes into one of three stores, and a search comes back as
hits.

![Conversations and retrieval](architecture/values.svg)

Left out: the harness's persona and run, the evidence bundle and its
bounds, and the streamed response.

*Drawn from:* `src/core.lisp`, `src/stored-conversation.lisp`,
`src/conversation-store.lisp`, `conversation-vivace/store.lisp`,
`conversation-vivace/turn-store.lisp`,
`rag/document.lisp`, `rag/store.lisp`, `rag/sparse.lisp`,
`vivace/schema.lisp`, `vivace/store.lisp`.

## Files on disk

| What | Where | Written by |
|---|---|---|
| A stored conversation | `<dir>/<id>.json`, through `<id>.tmp` and a rename | the core's file store |
| A memory-store's chunks | one s-expression file at the caller's path | `save-store`, `save-index` |
| A graph store (memory, conversations, chunks) | a vivace-graph directory: `heap.dat`, `indexes.dat`, `schema.dat`, a `.dirty` marker while open, and a `vseg-*.dat` per vector slot | vivace-graph, opened by the caller or the memory server |
| The memory server's stores and clock | `~/.cl-llm-memory/` by default | `scripts/run-memory.sh`, `agent/mcp/config.lisp` |
| Principals | `principals.sexp` beside the stores | the operator |
| A persona | `<name>.persona`, read only | the operator |
| Golden files | the caller's path | `rag/eval`'s `write-golden` |

*Drawn from:* `src/conversation-store.lisp`, `rag/store.lisp`,
`rag/index.lisp`, `scripts/run-memory.sh`, `agent/mcp/config.lisp`,
`harness/persona.lisp`, `rag-eval/golden.lisp`.
