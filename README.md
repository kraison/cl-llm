# cl-llm

A Common Lisp library for interacting with and tuning LLMs.

Supports **Anthropic** and **local / OpenAI-compatible** endpoints (llama.cpp,
Ollama, vLLM, LM Studio). SBCL is the primary target; ECL and Clozure are
supported by construction — the library uses no threads.

How the systems fit together, in figures:
[`docs/architecture.md`](docs/architecture.md).

## Install

cl-llm is not in the Quicklisp dist, and neither are the libraries its
larger systems build on. Clone what you need into Quicklisp's
`local-projects`; every other dependency comes from the dist.

```sh
cd ~/quicklisp/local-projects
git clone https://github.com/kraison/cl-llm.git
```

```lisp
(ql:quickload :cl-llm)
```

| To load | Also clone |
|---|---|
| `cl-llm/rag` | [cl-temporal-extent](https://github.com/kraison/cl-temporal-extent) |
| `cl-llm/rag/vivace`, `cl-llm/rag/claims`, `cl-llm/memory`, `cl-llm/conversation/vivace`, `cl-llm/agent`, `cl-llm/agent/prolog` | cl-temporal-extent, and [vivace-graph](https://github.com/kraison/vivace-graph) on its `experiment` branch (`git clone -b experiment`): its default branch trails `experiment` until the next release |
| `cl-llm/agent/mcp`, the memory as an MCP server | all of the above, plus [cl-mcp](https://github.com/kraison/cl-mcp) and [opsis](https://github.com/kraison/opsis) |

Set `ANTHROPIC_API_KEY` in your environment for the default provider.

## Examples

Runnable howtos live in [`examples/`](examples/) — quickstart, streaming,
conversations, tools, error handling, Ollama Cloud (remote models), the
evaluation harness, and testing your own code with the mock provider. The
`evaluation` and `testing-with-mock` examples run offline with no API key. See
[`examples/README.md`](examples/README.md) for the catalog.

## Use

```lisp
(cl-llm:ask "Explain CLOS in one sentence")
;; => "CLOS is Common Lisp's object system, built on generic functions..."
```

Every keyword has a matching special variable, so a one-liner and a fully
specified call are the same API:

```lisp
(let ((cl-llm:*model* "claude-opus-4-8"))
  (cl-llm:ask "..." :temperature 0.2 :system "Be terse."))
```

### Conversations

```lisp
(let ((c (cl-llm:make-conversation :system "You are terse.")))
  (cl-llm:send c "hi")
  (cl-llm:send c "and again"))
```

### Streaming

Streaming is pull-based and thread-free — `next-delta` reads one event in your
own thread. The stream is a live resource, so scope it:

```lisp
(cl-llm:with-streamed-response (r "Write a haiku")
  (cl-llm:do-deltas (d r)
    (write-string d)
    (force-output)))
```

A streamed response is single-consumer and not restartable.

### Tools

`deftool` defines the whole tool surface in Lisp. It expands to a plain `defun`
plus a registration form, and the tool loop calls your function **in-process** —
so a tool body closes over live database handles, open transactions, and
whatever else an ordinary function would:

```lisp
(cl-llm:deftool find-related (node-id (depth :type integer :default 1))
  "Find nodes related to the given node in the knowledge graph."
  (vivace-graph:with-graph (*graph*)
    (vivace-graph:lookup-related node-id :depth depth)))

(cl-llm:ask "What connects to node n42?" :tools '(find-related))
```

The JSON schema is derived from the lambda list:

| Form                                | Schema                       |
|-------------------------------------|------------------------------|
| `city`                              | required string              |
| `(units :celsius :fahrenheit)`      | required enum                |
| `(depth :type integer)`             | required integer             |
| `(limit :type integer :default 10)` | optional integer, default 10 |
| `(ids :type (list string))`         | required array of strings    |
| `(note :type string :optional t)`   | optional string              |

Types: `string`, `integer`, `number`, `boolean`, `(list <type>)`.

`make-tool` builds the same kind of tool from a closure, unregistered.
For arguments a lambda list cannot say (an array of objects, an object
inside an object), `make-schema-tool` takes the JSON Schema itself, as
a hash table, and a function of one argument, the decoded arguments:

```lisp
(cl-llm:make-schema-tool
 'record-lines "Record the order's lines."
 (cl-llm.json:parse "{\"type\":\"object\",\"required\":[\"lines\"],
   \"properties\":{\"lines\":{\"type\":\"array\",\"items\":
     {\"type\":\"object\",\"required\":[\"item\",\"count\"],
      \"properties\":{\"item\":{\"type\":\"string\"},
                      \"count\":{\"type\":\"integer\"}}}}}}")
 (lambda (arguments)
   (length (cl-llm.json:jget arguments "lines"))))
```

The provider holds the model to the schema; the function still treats
what it is handed as untrusted.

The tool loop runs automatically and is bounded by `*max-tool-turns*` (default
8), so a runaway loop is impossible rather than merely unlikely.

> **Security.** The *model* chooses the arguments. A narrow tool is bounded by
> its schema; a general escape hatch such as `(deftool run-query (sql) ...)`
> grants the model arbitrary execution against your store. Prefer narrow,
> purpose-specific tools, and treat every tool argument as untrusted input.

## Evaluation

`cl-llm/eval` is a separate ASDF system for evaluating prompts and models: a
dataset of cases run across a grid of variants and scored, with a text report
at the end. It has its own package, `cl-llm.eval` (conventionally
local-nicknamed `eval:`, as below), and its own offline test suite
(`cl-llm/eval/tests`), which — like the core suite — runs entirely against
`cl-llm:make-mock-provider` and needs no API key or network access.

```lisp
(eval:defsuite greeting-suite
  :dataset (list (eval:make-case "hi" :expected "hi")
                 (eval:make-case "yo" :expected "yo"))
  :variants ((:model "claude-haiku-4-5" :temperature 0.0 :label "cold")
             (:model "claude-haiku-4-5" :temperature 1.0 :label "warm"))
  :scorers (eval:exact-match))

(eval:report (eval:run-suite 'greeting-suite) :detail t)
```

`run-suite` runs every (case, variant) pair through `cl-llm:ask`, scores each
response with the suite's scorers, and returns a `suite-result`; a failed
`ask` call becomes an error cell rather than aborting the run. `report`
prints a summary table (one row per variant, one column per scorer, each cell
the mean score — `—` when a variant has no scoreable cells) and, with
`:detail t`, a per-case breakdown showing each scorer's value and
explanation. `suite-result` also has its own `print-object`, so evaluating a
result at the REPL shows the same summary table.

Beyond `exact-match`, `defscorer` defines custom scoring functions and
`defjudge` builds an LLM-as-judge scorer that prompts a model to grade a
response and parses back a numeric score.

### Local models

```lisp
(let ((cl-llm:*provider* (make-instance 'cl-llm:openai-compatible-provider
                                        :base-url "http://localhost:11434/v1"
                                        :model "llama3.1")))
  (cl-llm:ask "hi"))
```

Non-streaming tool use is fully supported against OpenAI-compatible endpoints,
which also take `:response-format` (a JSON schema), `:grammar` and
`:chat-template-kwargs` (such as `(:enable-thinking :false)`) as parameters.
A router additionally takes `:provider-routing` (such as `(:order
("deepinfra/fp8") :allow-fallbacks nil)`) and `:reasoning` (such as
`(:effort "none")`) as nested JSON objects, and `:usage-accounting t` to ask
for usage accounting. A response's serving provider and cost are available as
`response-provider` and `response-cost`.
Streaming tool calls are not: `parse-stream-event` terminates the stream
cleanly on a `tool_calls` delta but does not assemble it into a tool-use part,
so a streamed response that needs tool use should fall back to `chat-request`.

A local llama-server needs two settings a hosted model does not: a
timeout long enough for a cold model load, and max-tokens with room for
a reasoning model's thinking, which shares the budget. Its reasoning
output stays out of the answer text.
[`examples/local-llama.lisp`](examples/local-llama.lisp) shows both.

### Errors

Everything signals under `cl-llm:llm-error`: `llm-http-error`, `llm-api-error`,
`llm-rate-limit-error`, `llm-auth-error`, `llm-timeout-error`, `llm-parse-error`,
`llm-tool-error`. 429 and 5xx are retried with exponential backoff honoring
`Retry-After`, bounded by `*retries*`. A `retry-request` restart is established
around every request.

## Retrieval (RAG)

`cl-llm/rag` is a separate ASDF system: chunking, embedding, a vector store,
and grounded answering on top of `cl-llm`. It has its own package,
`cl-llm.rag` (conventionally local-nicknamed `rag:`, as below), and its own
offline test suite (`cl-llm/rag/tests`), which runs entirely against
`rag:make-mock-embedder` and `cl-llm:make-mock-provider` — no API key or
network access needed.

```lisp
(let ((index (rag:make-index
              :embedder (rag:make-openai-compatible-embedder
                         :base-url "http://localhost:11434/v1"
                         :model "nomic-embed-text"))))
  (rag:add-documents index
                     (list (rag:make-document
                            "The TM-62 is a Soviet anti-tank blast mine with a pressure fuze."
                            :id "tm62" :metadata (list :title "TM-62"))))
  (multiple-value-bind (answer hits) (rag:rag-ask index "What fuze does the TM-62 use?")
    (values answer hits)))
```

`make-fallback-embedder` wraps a list of embedders (most-preferred
first) into one that fails over on error and skips a dead embedder for
a cooldown window — e.g. a GPU host over the network first, the local
CPU instance as the spare. Every wrapped embedder must serve the same
model; vectors from different models are not comparable.

`make-index` combines an embedder, a chunker, and a vector store;
`add-documents` chunks, embeds (in a single batch call), and stores.
`rag-ask` retrieves the top `:k` chunks, assembles them into a numbered,
cited context block (`assemble-context`), and asks the model to answer using
ONLY that context — citing sources by number and saying "not in the provided
sources" instead of guessing when the retrieved passages don't support an
answer. That grounding instruction (`*grounding-instructions*`) is always
included, even when a caller supplies its own `:system` prompt; the two are
composed, never one replacing the other. `rag-ask` returns
`(values answer hits)`, so callers can show citations alongside the retrieved
sources. For agentic use, `make-retrieval-tool` wraps an index as a
`cl-llm:tool` the model can call to fetch its own cited context.

### Claim traversal (`cl-llm/rag/claims`)

`cl-llm/rag/claims` adds the third `collect-evidence` source (#13 unit 3):
claims from a `graph-db/spacetime` store become evidence, each carrying the
claim's own standing, confidence and validity extent — and a recognised
endpoint with **no** claims becomes a `:searched-empty` item, so "looked
and found nothing" survives into the bundle instead of reading as an
omission. What counts as an endpoint key in a query is supplied by the
caller (`key-extractor`); the source itself is tenant-neutral. See
`docs/evidence-bundle.md` §10.

### Agent memory (`cl-llm/memory`)

`cl-llm/memory` is the third tenant of `graph-db/spacetime`: an agent's
**beliefs** as claims, with a standing and a validity extent
(kraison/cl-llm#16). "I looked and there was nothing" is a write, not a
missing row; a belief that stopped being true is recalled *as
superseded*, naming its successor; a belief that was wrong is retracted
and stays readable as "believed from t1 to t2". Where several agent
instances share a store, a belief another instance's later belief has
overtaken is recalled as `outdated-by` it — derived on read, so no
agent ever rewrites another's claim (kraison/cl-llm#82). A belief
between two things, of a relation declared a link, is stored as the
edge between their nodes and read like any other
(kraison/cl-llm#110; `docs/agent-memory.md`, "Links").

```lisp
;; mem = cl-llm.memory
(gdb:with-transaction (:graph g)
  (mem:record-belief g '(:repo . "cl-llm") "ci-status" '(:verdict . "green")
                     :producer "claude-code/linux-xen-1" :standing :observed))
(mem:recall g '(:repo . "cl-llm") :relation "ci-status")
;; => (#S(belief-record :current-p t :superseded-by nil ...))
```

`capture-memory-dir` turns a directory of memory notes into one source
node and one content belief per note; a second capture after an edit
supersedes rather than overwrites. See
[`docs/agent-memory.md`](docs/agent-memory.md). The memory also serves
any MCP client directly, with no cl-mcp-server or blackboard needed;
see `docs/agent-memory.md`, "The memory as an MCP server".

`conclude` records a **decision** — a belief written from cited evidence
under a named rule, or a structurally recorded refusal — and `trace`
reads it back as of its own instant, each cite resolved to the version
believed then and flagged if it has moved since (kraison/cl-llm#14 unit
1; `docs/agent-memory.md`).

### Agent tools (`cl-llm/agent`)

`make-agent-tools` builds the tools a model uses to read and write the
agent memory: `recall`, `trace` and `decisions-citing` across a scope
of stores; `conclude` and `conclude-absence` into one writable store,
each a validated decision with a trace, and `retract` to say a belief
was wrong; `list-taxonomy` to discover what the memory names before
reading it; `retrieve` and `plan-bounds` over the retrieval planner.
The scope and every bound are the operator's at construction; the
model names subjects, never stores. `cl-llm/agent/prolog` adds
`query`, guarded free-text Prolog with effects off and budgets over
the engine's web-free `graph-db/query`. `annotate-banners`
is the first consumer — a model reads a note's hand-written banner and
concludes what it overturns, live-tested under `cl-llm/agent/live`
(`CL_LLM_LIVE=1`). Guide: [`docs/agent-tools.md`](docs/agent-tools.md).
`scripts/run-memory.sh` runs one long-lived image over the store,
reached from a session over SWANK (`docs/agent-memory.md`, "Running a
memory image").

### Conversations

A conversation can be kept: `stored-conversation` adds an id, owner,
title and per-turn notes to a conversation, with a JSON form, a store
protocol (a file store ships in core, a graph store in
`cl-llm/conversation/vivace`), and compaction for long histories.
Guide: [`docs/conversations.md`](docs/conversations.md).

`cl-llm/rag/chat` makes a RAG answer conversational: a follow-up such
as "how is it powered?" is rewritten into a standalone question before
retrieval, and each model call (rewrite, answer, compaction) is a
harness run. By default the answer model sees earlier questions, never
earlier answers. Same guide.

### The agent harness (`cl-llm/harness`)

A persona is data: a system prompt, tools by name, a provider (with
the path of its API-key file, never the key) and budgets, loadable
from a file that is read, never evaluated. `run-persona` runs one as
a bounded, attributed run and returns a record of it. Guide:
[`docs/agent-harness.md`](docs/agent-harness.md).

### Graph-backed stores (`cl-llm/rag/vivace`)

`cl-llm/rag/vivace` lets a persistent [vivace-graph](https://github.com/kraison/vivace-graph)
(`graph-db`) graph *be* the vector store, so the retrieval corpus lives in the
same graph as your other data. Chunks become vertices of a self-declared
`rag-chunk` vertex type; the store satisfies the same protocol a `memory-store`
does, so nothing else in the pipeline changes:

```lisp
;; v = cl-llm.rag.vivace, rag = cl-llm.rag, gdb = graph-db
(let* ((embedder (rag:make-openai-compatible-embedder
                  :base-url "http://localhost:11434/v1" :model "nomic-embed-text"))
       ;; open-graph-store opens (and hands you) its own graph.  :name defaults
       ;; to the last directory component upcased -- :KB here.
       (store (v:open-graph-store #p"/var/tmp/kb/" :name :kb))
       (index (rag:make-index :embedder embedder :store store)))
  (rag:add-documents index documents)
  (multiple-value-prog1 (rag:rag-ask index "What fuze does the TM-62 use?")
    ;; the caller owns the graph: close it to release the mmaps and clear .dirty
    (gdb:close-graph (v:graph-store-graph store))))
```

`open-graph-store` is for the RAG-only case. When you already have a graph open
— field data and retrieval corpus in one place — use `make-graph-store` over it
instead; it borrows the graph and never opens or closes it:

```lisp
(rag:make-index :embedder embedder
                :store (v:make-graph-store graph :type 'my-chunk :dimension 1024))
```

`:type` names the chunk vertex type (default `rag-chunk`) — give it your own
name if the graph holds more than one corpus. `:dimension` is optional; a store
otherwise learns its dimension from the first chunk written or hydrated, and
rejects a later mismatch either way.

`examples/rag-vivace.lisp` is a runnable end-to-end walkthrough (mock embedder,
real on-disk graph, index → ask → close → reopen).

#### Choosing a strategy

Both constructors take `:strategy`. The three are **trades, not a progression** —
all of them are supported:

| strategy | dense search @20k | corpus in the Lisp heap | what it is |
| --- | --- | --- | --- |
| `:segment` (**default**) | ~35 ms | no | embeddings live in graph-db's mmap vector segment; search never materialises a chunk vertex it will not return |
| `:cache` | **~15 ms** | **yes** | an in-RAM index over the same graph. The **fastest** option and **not deprecated** |
| `:scan` | ~2.3 s | no | no index; rescans every chunk vertex per query. Fallback and correctness reference |

`:cache` is faster than `:segment`, and that is not a defect: the corpus is
already in the heap, so there is nothing to decode. `:segment`'s advantage is
that the corpus **does not have to be** in the heap, and that the embeddings are
queryable alongside ordinary graph queries. If your corpus fits comfortably in
the heap and latency matters, `:cache` is still the right answer — pass it
explicitly.

**The default changed from `:cache` to `:segment`.** A caller that never passed
`:strategy` now gets a segment-backed store. Pass `:strategy :cache` to keep the
previous behaviour. Passing `:strategy` explicitly is worth doing either way: it
is self-documenting and immune to future default changes.

#### Declare the chunk class before you open the graph

If you open your own graph with `gdb:open-graph`, call `ensure-chunk-class`
**first**:

```lisp
(v:ensure-chunk-class 'my-chunk :my-graph)          ; type, then graph name
(let ((graph (gdb:open-graph :my-graph #p"/var/tmp/kb/")))
  (v:make-graph-store graph :type 'my-chunk :dimension 1024))
```

`open-graph` instantiates the persisted chunk vertices, which requires the class
to already exist — in a fresh image (any process restart) it does not. Letting
`make-graph-store` declare it is too late, because that runs *after* the open.
Under `:segment` the ordering is load-bearing for a second reason: re-registering
an existing vector segment at open needs the owning class defined *and*
finalized. `ensure-chunk-class` is idempotent, so it is a no-op in a warm image.
`open-graph-store` does this for you.

#### First open of an existing store

Under `:segment`, `hydrate` fills the vector segment with any chunk not already
in it. The sweep is batched and resumable — the segment itself records which ids
it holds, so an interrupted migration is finished by the next open — and it
reports progress on `*error-output*`, because a multi-minute silent migration
looks hung. Legacy embeddings that are not already normalised
`(simple-array single-float (*))` vectors are rewritten in place first, honouring
`cl-llm.rag.vivace:*embedding-migration-policy*` (`:migrate` by default;
`:error` refuses to open). That step is not optional: the segment silently skips
non-conforming vectors, so without it those chunks would be missing from every
search result with no error at all.

**Expect the first open of an existing corpus to be slow, once.** Later opens
still walk the chunk vertices to find anything unindexed, but skip what is
already there.

Sizing: the vector block is `chunks × dimension × 4` bytes — **4 KB per chunk at
dimension 1024**, so 20k chunks ≈ 80 MB and 1M ≈ 4 GB, on disk inside the graph
directory.

For an existing deployment moving to `:segment` — rollout, rollback, and the
gotchas that come with a real corpus — see
[`docs/2026-07-21-segment-store-transition-guide.md`](docs/2026-07-21-segment-store-transition-guide.md).

#### Results are the same across strategies

`store-search` returns a list of `rag:hit` (`rag:hit-chunk` / `rag:hit-score`)
whichever strategy you use, and the **ranking is identical, ties included** —
`:segment` over-fetches from the engine and re-ranks through cl-llm's own
collector, because the engine's tiebreak is by node id and cl-llm's is by
document id. Deleted chunks are filtered out on every strategy.

Scores match too for the unit-norm query vectors `rag:embed` produces. On a query
vector that is *not* unit-norm, `:segment` returns `:cache`'s score divided by the
query norm — the engine computes a full cosine, `:cache` a bare dot product.
Ordering is unaffected, so this is only visible to a caller that hand-builds an
unnormalised query and compares absolute scores across strategies.

A separate live suite (`cl-llm/rag/live`) exercises a real embeddings
endpoint (e.g. Ollama with `nomic-embed-text`) and skips cleanly with
`CL_LLM_LIVE` unset — the same gating convention as `cl-llm/live`.

### Evidence bundles (`cl-llm/rag` and `cl-llm/rag/eval`)

`cl-llm/rag` fuses dense and sparse retrieval (`rag:fuse`) into one
ordered `bundle` of `evidence` — ranked, attributed to the mode that
produced it, and carrying a non-`NIL` standing so absence always has a
reason. A caller who wants bundles has them already, with no dependency
beyond `cl-llm/rag` itself. `cl-llm/rag/eval` adds four deterministic
scorers over a bundle plus a capture-and-diff harness that treats
ordering as the regression contract; it depends on both `cl-llm/rag` and
`cl-llm/eval`, and, like `cl-llm/rag` itself, adds no graph dependency.

A retrieval **planner** (`rag:plan-bounds`, `rag:temporal-bound`,
`rag:spatial-bound`) derives a **scope** — a region and a window, each
carrying its own standing — from the evidence at hand or from a
caller-supplied value, and `dense-source`/`sparse-source` honour it via
`rag:bounded-evidence`, excluding only evidence *known* to lie outside
it. `rag:fuse` takes `:bounds` too and hands it to every source, so a
hybrid query is scoped the same way a single-source one is. A bounded
query **fills `k` from in-bounds candidates** (`rag:fill-bounded`): the
bound is still applied to what a store returns, but the source asks for
more until `k` survive or the store is exhausted, so a bounded query
returns fewer than `k` only when fewer exist. Pushing the bound into the
store's own scan is the engine's seam (kraison/vivace-graph#293). The
planner lives in `cl-llm/rag` with no graph dependency,
same as the bundle itself. See
[`docs/evidence-bundle.md`](docs/evidence-bundle.md) for the records, the
scorers, the planner, and what each unit does and does not do.

## Testing

```sh
sbcl --eval '(asdf:test-system :cl-llm)'                    # offline, no key needed
CL_LLM_LIVE=1 sbcl --eval '(asdf:test-system :cl-llm/live)' # real endpoints
```

The offline suite (`cl-llm/tests`) is several hundred checks, sub-second, and
needs no network access or API key. It is what CI runs on every push and pull
request. The separate `cl-llm/eval` system has its own offline suite
(`sbcl --eval '(asdf:test-system :cl-llm/eval)'`).

`cl-llm/rag/vivace`'s offline suite runs inside SBCL's default 1GB heap
(it peaks around 65MB). Its fixtures bind graph-db's mandatory
`*system-directory*` to a fresh `/tmp` directory per test and start the
engine's buffer pool small before the first graph: the pool is one
process-wide resource, sized by whichever graph opens first and held for
the life of the image, and at `make-graph`'s default of 100000 it alone
pins ~300MB (cl-llm#11). Two tests at the end of the suite
(`tests-vivace/heap.lisp`) fail if a graph lifetime starts retaining heap
again, if the pool is not the small one, or if the run leaves more than
512MB live:

```sh
sbcl --non-interactive --eval '(asdf:test-system :cl-llm/rag/vivace/tests)'
```

The same suite also runs on ECL (`ecl --load ~/quicklisp/setup.lisp
--eval '(asdf:test-system :cl-llm/rag/vivace/tests)'`).

`cl-llm/rag/claims` and `cl-llm/memory` need `graph-db/spacetime` (from
vivace-graph `experiment` at or after the 2026-09-04 merge of #329,
which the memory tenant's cite, store and capture code and the query
tool rely on)
and run each test on a real on-disk graph
under `/tmp`; CI refreshes the engine to `experiment` HEAD on every run
(`docs/ci.md`):

```sh
sbcl --dynamic-space-size 4096 --non-interactive \
     --eval '(asdf:test-system :cl-llm/memory)'
```

The live suite (`cl-llm/live`) is a separate ASDF system that hits real
endpoints: Anthropic (needs `ANTHROPIC_API_KEY`) and, optionally, a local
OpenAI-compatible server (`CL_LLM_LOCAL_BASE_URL` / `CL_LLM_LOCAL_MODEL`,
defaulting to an Ollama instance at `http://localhost:11434/v1`), and a
local llama-server (`CL_LLM_LLAMA_BASE_URL`, `CL_LLM_LLAMA_MODEL`,
`CL_LLM_LLAMA_KEY_FILE`): ask, a conversation, a tool call and
streaming, skipped unless the base URL is set. With
`CL_LLM_LIVE` unset or `0`, every live test skips via FiveAM's `skip` — no
network call is attempted and no key is required, so contributors without
credentials are never blocked.

### Coverage

Before handing over a change, read its coverage: which of the lines it
changed no test ran, and which branches went one way only (#102).
`tests/coverage.sh` runs the offline suites under SBCL's sb-cover, in
three images: `ci` (the ten suites CI runs), `eval` (`cl-llm/eval`
and `cl-llm/rag/eval`) and `vivace` (`cl-llm/rag/vivace`, alone, so
its buffer pool is the first graph's). Name the dependency trees as
CI does (`docs/ci.md`); the script puts this checkout first and
switches Quicklisp's `local-projects` off:

```sh
CL_LLM_ASDF_REGISTRY=<engine>:<cl-temporal-extent>:<cl-mcp>:<opsis> \
  tests/coverage.sh [ci|eval|vivace]...
tests/coverage-report.py summary DIR
tests/coverage-report.py changed DIR BASE [--forms]
```

On a 30-core Linux server the three took 6 minutes, 8 the first
time, when the dependencies are compiled into the cache. Reports go
to `$COVER_DIR` (default `${TMPDIR:-/tmp}/cl-llm-coverage`), one
directory a group, each with `cover-index.html` at its top. `summary`
prints each group's table, worst branch coverage first. `changed`
lists, on the lines this branch changed in the library's source
directories since it left BASE, the forms no suite ran and the
branches taken one way only, reading the three reports together. Each
line it lists gets a test, or a reason in the handoff. A branch mark's
text is the part of its form no inner mark covers, so it may be a
comment or a piece of a string: read the form around it. Two runs can
differ where a test's timing picks the path: two runs on 2026-12-11
differed only in one sort's tie-break (#105). This repository's
systems are compiled afresh in every run, into a FASL cache of their
own (`$COVER_CACHE`, default `~/.cache/cl-llm-coverage`). CI
publishes the report nightly (`docs/ci.md`, "Coverage").

What it cannot see:

- **A path that has no code.** For a fix, list every way into the
  behaviour (each provider, store, strategy and tool) and test each.
- **The live suites**, which need real endpoints.
- **Code run in a child process:** the MCP suite's solo-server tests
  run the server in a child SBCL, which is not measured.
- **Some marks are not read.** sb-cover marks some forms not run
  whether or not a test used them, so `changed` does not list: in a
  top-level form other than a function definition (`defun`,
  `defmethod`, `eval:defscorer`), any outside the body of a closure in
  it, since the form ran when its file loaded (`defvar`, `defstruct`,
  `define-condition`, `in-package`); in a `defmacro`, any; and in a
  lambda list, any but on a default that calls a function, so not a
  binding spec or a constant default, `(key :error)`. A closure's body
  (a `lambda`'s, a `:method`'s) is read, and so is a default call no
  caller needed. A macro, a slot's initform or a constant default is
  tested through the code that uses it.

## Status and limitations

Under development. Currently **not** implemented:

- Hosted fine-tuning jobs
- Local training / LoRA (planned; see the design doc)
- Multimodal input — the content model supports it, the providers do not yet
- Streamed tool calls on OpenAI-compatible endpoints (non-streaming tool use
  works; Anthropic streams tool calls fine)
- Approximate nearest-neighbour search. **Every strategy — `:segment` included —
  is a brute-force exact scan**, so dense-search latency is linear in corpus
  size: roughly 1.85 ms per 1000 chunks at dimension 1024 while the vector block
  fits in page cache, and considerably worse once it does not. At a scale where
  that hurts, the answer is an ANN index, and there isn't one yet.

Two things worth knowing about the graph-backed store:

- **`:segment` has been developed and tested on SBCL only.** `:segment` is
  now the default, so an ECL user gets a less-travelled path unless they pass
  `:strategy :cache` or `:scan`. The vivace suite does run on ECL: the
  ECL-only scan/cache disagreement
  ([cl-llm#9](https://github.com/kraison/cl-llm/issues/9)) was a `LENGTH`
  read from a list a destructive sort had already relinked, so each query
  returned a correct-order prefix of random length. The top-k collector
  removed it from search and the same slip in `migrate-embeddings` (its
  return value) is fixed; both are pinned by tests. What remains
  ECL-specific is benign but worth knowing: the typed vertex scan visits
  chunks in a different order per graph on ECL (the engine's in-RAM type
  index is an `EQUALP` hash set of random ids), where SBCL yields insertion
  order. Ranking is order-independent (score, then document id), but two
  chunks of one document with identical embeddings tie completely and come
  back in scan order.
- Do not construct two `:segment` stores over the same graph from two threads at
  once — the engine requires that two migrations of one segment never overlap.
  Concurrent *readers* are safe.

See `docs/superpowers/specs/2026-07-17-cl-llm-design.md` for the design and the
reasoning behind each non-goal.

## License

MIT
