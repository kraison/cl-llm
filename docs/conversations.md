# Conversations: kept, compacted, and asked about

A conversation that outlives the image, and a RAG turn that understands
a follow-up (kraison/cl-llm#89, #90). Design:
`docs/superpowers/specs/2026-11-02-agent-harness-and-conversational-rag-design.md`,
§7 and §8; this page is the user's view of it.

## Stored conversations (core `cl-llm`)

A `stored-conversation` is an `llm:conversation` plus what a store
needs to keep it:

| Accessor | Holds |
|---|---|
| `stored-conversation-id` | `c-<time>-<counter>-<salt>`, canonical `[a-z0-9-]+`; unique within an image, and with high probability across images |
| `stored-conversation-owner`, `-title` | strings, or NIL |
| `stored-conversation-created`, `-updated` | universal times |
| `stored-conversation-conversation` | the `llm:conversation`: system, model, parameters, messages |
| `stored-conversation-summary`, `-summarized` | the running summary, and how many leading messages it covers (Compaction, below) |
| `stored-conversation-turns` | one annotation per turn, oldest first: an `equal` hash-table with string keys |
| `stored-conversation-current-p` | whether this is its owner's current conversation |

```lisp
(let ((sc (llm:make-stored-conversation :owner "ada" :system "Be terse.")))
  (llm:record-turn sc "What is CLOS?" "Common Lisp's object system.")
  (llm:stored-conversation-to-json sc))
```

`record-turn` appends a user question and an assistant answer, and the
turn's annotation, and sets `updated`. A consumer puts whatever it
wants to remember about a turn in the annotation; the conversational
turn (below) records the standalone question and the sources there.

### The JSON

`stored-conversation-to-json` and `stored-conversation-from-json`
convert to and from one JSON object:

```json
{"version": 1, "id": "c-...", "owner": "ada", "title": null,
 "created": 3971000000, "updated": 3971000060, "current": true,
 "system": "Be terse.", "model": null,
 "parameters": {"temperature": 0.2, "max-tokens": 4000},
 "summary": null, "summarized": 0,
 "messages": [
   {"role": "user", "content": [{"type": "text", "text": "..."}]},
   {"role": "assistant", "content": [
     {"type": "text", "text": "..."},
     {"type": "tool-use", "id": "t1", "name": "add",
      "arguments": {"a": 1, "b": 2}}]},
   {"role": "user", "content": [
     {"type": "tool-result", "tool-use-id": "t1", "content": "3",
      "error": false}]}],
 "turns": [{"standalone": "..."}]}
```

- **The provider is never stored,** nor any key: a conversation names
  no connection. The caller supplies one when it continues the
  conversation.
- **Reading interns nothing** but the four parameter keys
  (`:temperature`, `:max-tokens`, `:top-p`, `:stop`). Annotations stay
  string-keyed hash-tables. Those four are all that's stored:
  `:response-format`, `:grammar` and `:chat-template-kwargs` belong to a
  request, and a caller sets them again after loading.
- **Unknown keys are ignored** and missing optional ones default, so an
  older reader takes a newer record.
- **An id that is not `[a-z0-9-]+` is refused** with `llm-parse-error`:
  an id becomes a file name and an index key. So is a field of the
  wrong type (a non-integer `updated`, a `messages` that is not an
  array), rather than failing later in a sort or a compaction.
- A float parameter comes back as a double-float.

### Opaque parts

A message part is text, a tool call, a tool result, or an
`opaque-part`: a provider's own block that the library does not read.
Its `part-payload` is the block's decoded JSON, and it goes back to
the provider that made it as it came (#107).

The Anthropic provider makes one from each `thinking` and
`redacted_thinking` block of a reply. A model that thinks signs those
blocks, and the Messages API expects them back unchanged when the
assistant's turn is sent again, as a tool loop does. Other block
types the library does not know are still dropped. The
OpenAI-compatible provider sends no opaque part.

- **Stored** as `{"type": "opaque", "payload": {...}}`. A reader from
  before #107 refuses a record that has one: an unknown part type is
  an `llm-parse-error`, unlike an unknown key.
- **A JSON null in a payload reads back as false,** as everywhere in
  the library (`json:parse`). No thinking block carries one.
- **Left out under a summary.** A thinking block is bound to the
  system prompt and the messages that came before it, and a summary
  changes both, so `conversation-for-model` leaves opaque parts out
  once a summary stands for earlier turns, and leaves out a message
  that was nothing else. With no summary they go as they are.
- **A streamed reply has none yet** (#108).

## Stores

A store keeps an owner's conversations. The protocol is eight generic
functions; a store implements the first three, `list-conversations`
and `delete-conversation`, and inherits the rest:

| Function | Does |
|---|---|
| `(save-conversation store sc)` | write SC, replacing any earlier version |
| `(load-conversation store id &key owner)` | SC, or NIL when absent **or when OWNER differs** |
| `(list-conversations store owner)` | OWNER's conversations, newest `updated` first |
| `(current-conversation store owner)` | OWNER's current one, or NIL |
| `(make-conversation-current store sc)` | SC current, the owner's others not |
| `(new-conversation store owner &key title system parameters model)` | a fresh one, saved and made current |
| `(conversation-summaries store owner)` | OWNER's conversations as `conversation-summary`s, with no messages (#103) |
| `(delete-conversation store id &key owner)` | remove one; T when it was removed (#103) |

**A summary** is what a list of conversations shows: `conversation-summary-id`,
`-title`, `-created`, `-updated`, `-current-p` and `-turns`, the count
of turn annotations. They come newest `updated` first; a tie goes to
the newest `created`, then to the id
(`conversation-summary-before-p`). Every store answers it; by default
from `list-conversations`, which reads each conversation whole. The
per-save graph store answers it without reading a message.

**`delete-conversation`** answers NIL when there is no such
conversation, or when `:owner` is given and differs: pass `:owner`
whenever the id comes from outside, as for `load-conversation`. The
file store never takes a path from outside: an id that is not
canonical finds nothing. It removes a file that does not parse only
when no owner is asked, since it cannot say whose it is.

**Concurrency.** The file store and the one-vertex graph store do
not serialise writers. A server that may save one owner's
conversations from two threads at once must hold its own lock per
owner around `new-conversation`, `save-conversation` and
`make-conversation-current`; otherwise two current conversations, or
two records for one id, are possible. Reads need no lock. The
per-save graph store takes a lock of its own around each write and
each load (below); `new-conversation` there is still two steps, so
two threads starting afresh for one owner at once leave one current
conversation, either's.

Starting afresh never deletes anything: the previous conversation is
kept, no longer current, and can be loaded and continued. Pass
`:owner` to `load-conversation` whenever the id comes from outside, so
someone else's conversation answers as not found.

### The file store (core)

```lisp
(defvar *store* (llm:make-file-conversation-store "~/conversations/"))
(llm:new-conversation *store* "ada" :system "Be terse.")
```

One `<id>.json` per conversation in one directory, written through a
temporary file and a rename so a crash never leaves half a record.
Listing reads every `*.json`; a file that does not parse is skipped
with a `warning`. It reads every file to list one owner's, so it suits
scripts and tests. A server wants the graph store.

## Compaction

A conversation kept for weeks outgrows what a model can read.
`compact-conversation` keeps it within a budget without touching the
record:

```lisp
(llm:compact-conversation sc :summarize fn :budget 6000
                             :keep-recent 4 :block 4)
;; => SC, COMPACTED-P
```

While what a model would read (the summary plus the messages after it)
estimates over `budget` tokens, the oldest `block` turns that are not
among the last `keep-recent` are folded into the running summary:
`(funcall summarize previous-summary messages)` returns the new
summary, which is stored with the count of messages it covers
(`stored-conversation-summarized`). Folding moves in blocks, so the
summary is made once per block, not on every turn, and a server's
prompt cache stays useful. A turn is never split: a user message of
tool results belongs to the turn before it. When nothing outside the
kept turns is left to fold, it stops, even over budget. A `summarize`
that returns something other than a string signals `llm-parse-error`.

- **The estimate** is `estimate-tokens`: characters divided by
  `*chars-per-token*` (4), rounded up. It is model-free and rough.
- **The record is never changed by compaction.** Every message stays in
  the stored conversation; only the summary and its count are added.
- **What a model reads** is `(conversation-for-model sc &key system)`:
  a fresh conversation of the messages after the summarized ones, with
  the system prompt (default the stored one) followed by
  `Summary of the earlier conversation:` and the summary. The summary
  goes in the system prompt, not a message, so the user and assistant
  turns still alternate.

`summarize` is the caller's: the conversational turn (below) runs a
harness persona for it, so the summary call has its own time and token
limits.

### The graph stores (`cl-llm/conversation/vivace`)

Conversations in a graph-db graph the caller owns, beside its other
data. The system depends on `cl-llm`, `graph-db/core` and
`bordeaux-threads`. It has two stores behind the one protocol:

| Store | A conversation is | Use it when |
|---|---|---|
| `graph-conversation-store` | one vertex holding its JSON | it is saved once, or seldom |
| `turn-conversation-store` (#103) | a small vertex and a vertex for each save's new messages | it is saved after every turn, or listed often |

#### One vertex

```lisp
;; Before the graph is opened, as with mem:define-memory-store:
(cv:define-conversation-store :my-conversations)

(defvar *graph* (gdb:open-graph :my-conversations "/data/conversations/"))
(defvar *store* (cv:make-graph-conversation-store *graph*))
(llm:new-conversation *store* "ada")
```

- **One vertex per conversation,** of type `stored-conversation-vertex`:
  its id, owner, updated time and current flag, and the whole
  conversation as its JSON. Lookups by id and by owner go through two
  `def-index`es, never a scan. An update is `gdb:copy` and `gdb:save`
  in a transaction.
- **It borrows the graph.** The store never opens or closes it. Every
  operation binds `graph-db:*graph*` to the store's graph and restores
  the caller's afterwards, so an application holding several graphs in
  one image never reads a node under the wrong one.
- **Declare before opening.** `define-conversation-store` defines the
  vertex class; a reopened graph needs the class before its vertices
  can be read.
- A conversation with no owner is indexed under the empty string.

#### A vertex for each save

```lisp
(cv:define-turn-conversation-store :my-conversations)

(defvar *graph* (gdb:open-graph :my-conversations "/data/conversations/"))
(defvar *store* (cv:make-turn-conversation-store *graph*))
(let ((sc (llm:new-conversation *store* "ada")))
  (llm:record-turn sc "What is CLOS?" "Common Lisp's object system.")
  (llm:save-conversation *store* sc))      ; writes that turn, no more
```

- **What is stored.** A small vertex for the conversation: its id,
  owner, title, times, current flag, and its JSON without messages
  and turns (the system, the parameters, the running summary). A
  vertex for each save's new messages and turn annotations, reached
  from it by an edge and kept in order. Lookups by id and by owner go
  through two indexes on the small vertex.
- **What a save writes.** The small vertex, and one new vertex holding
  what the conversation gained since this store last saved or loaded
  *this object*. Every save gives the conversation a new token and
  leaves it on the object (`stored-conversation-store-mark`, which is
  never written to JSON); a save appends only when the object still
  carries the stored token. A save with nothing new writes no part.
- **Another object replaces; it is never mixed in.** An object the
  store has not seen (one read from JSON, or loaded before someone
  else's save, of any length) that carries a stored id is written
  whole, and the old parts are removed. So is a conversation that got
  shorter. The last save wins, as in the other stores.
- **Summaries read no message.** `conversation-summaries` and
  `current-conversation` read the small vertices; the second then
  loads the one conversation. `list-conversations` loads every one
  whole: correct, and the slow way.
- **Writes and loads are serialised** by a lock in the store object,
  so make one store for a graph and share it. Two threads saving one
  new id make one conversation, and a load is never overtaken by a
  delete or a replace. (The one-vertex store takes no lock: #92.)
- **Compaction costs the small vertex only:** the summary and its
  count live there.
- It borrows the graph and is declared before opening, as above.

**Measured** (2026-12-11, 200 turns of about 570 characters each,
saved after every turn; JSON characters handed to the graph, not
bytes on disk): the per-save store wrote 117,980 characters of
messages in 200 parts, the largest 591, besides its small vertex at
each save. The one-vertex store would have written 11,407,290: the
whole conversation, 113,403 characters at the end, again at each
save.

## The conversational turn (`cl-llm/rag/chat`)

A RAG answer that understands a follow-up. Ask "tell me about device
X", then "how is it powered?": the second question is rewritten into
"How is device X powered?" before anything is searched. The system
depends on `cl-llm/rag` and `cl-llm/harness`.

```lisp
(defvar *chat*
  (chat:make-rag-chat
   :answer-persona (harness:make-persona :name "kb" :system "You are terse."
                                         :provider provider)
   :retrieve (lambda (query k) (rag:retrieve index query :k k))))

(chat:rag-chat-turn *chat* sc "how is it powered?" :store store)
;; => a RAG-TURN
```

`rag-chat-turn` also takes `:stop-when`, which goes to each of the
turn's runs, and `:on-run`, a function of the kind (`:compaction`,
`:rewrite` or `:answer`) and the run, called as each starts
(`docs/agent-harness.md`, "Running a persona"). A turn stopped in any
of the three has the stop reason `:stopped` and leaves the stored
conversation, its summary included, as it was.

### A turn, step by step

1. **Rewrite.** When the conversation has earlier turns, the rewrite
   persona reads them (the summary, then the recent questions and
   answers, as text) and the new question, and replies with one
   standalone search query. The first question of a conversation is
   used as asked. An empty or failed rewrite fails the turn; it never
   falls back to the raw question.
2. **Retrieve.** `retrieve`, a function of `(query k)`, is called with
   the standalone question and returns `rag:hit`s. A consumer passes
   its own retrieval, gates and all.
3. **Answer.** The answer persona's system prompt is its own, composed
   with `rag:*grounding-instructions*`, never replaced by them. Its
   input is the earlier questions (each with the query it was searched
   as), then `SOURCES:` and the context `assemble` builds from the hits
   (`rag:assemble-context` unless given), then `QUESTION:` as asked
   and, when it differs, `STANDALONE:`.
4. **Record.** Only a completed answer is recorded: `record-turn` with
   an annotation holding the standalone question, the sources' document
   ids and titles, and the answer run's id, stop reason, tokens and
   elapsed seconds. With
   `:store`, the conversation is saved.

**The answer model never sees an earlier answer** under the default
history, `:questions`, nor the summary, which condenses answers. An
unsupported claim in one answer cannot become a source for the next.
History helps the rewrite understand the question; it is not grounding.

### Three personas

Each model call is a harness run, with its own limits and run record:

| Persona | Default |
|---|---|
| answer | the caller's `:answer-persona` |
| rewrite | the answer persona's provider and budgets, named `<answer>-rewrite`, system `*rewrite-instructions*`, no tools |
| compaction | likewise, `<answer>-compact`, system `*summary-instructions*` |

Rewriting and summarising are small tasks, so a deployment can give
them a small local model with `:rewrite-persona` and
`:compaction-persona`, and keep them off a hosted one.

### The result

`rag-turn-answer`, `rag-turn-hits`, `rag-turn-standalone` (show it:
"Searched for: …" makes a wrong rewrite visible), `rag-turn-stop-reason`
(`:end-turn` on success, else the failing run's own stop reason, or
`:error`), `rag-turn-error`, and `rag-turn-runs`, a plist of the
`:rewrite`, `:answer` and `:compaction` runs. A turn never signals. A
turn that fails or stops leaves the stored conversation exactly as it
was.

### What the answer model sees of history

- **`:history :questions`** (the default) gives the answer model the
  earlier questions only, as text in its input, each with the query it
  was searched as: those of the turns compaction has not folded, so the
  prompt stays bounded. Folded questions live in the summary, which
  this model never sees.
- **`:history :turns`** gives it the earlier questions and answers as
  messages, compacted: the messages after the summary, with the summary
  after its system prompt. The stored conversation is never handed to
  the run, only a copy of what a model reads.

### Carry-forward

`:carry-forward t` lets a turn reuse the previous turn's sources:
`:carry-filter`, a function of `(standalone-question hits)`, chooses
which of them join the new hits (default: none). They follow the new
hits, each source once. To carry them, each turn's annotation stores
its sources' text as well as their ids and titles, so conversations
grow. A consumer whose retrieval gates sources against the query (for
example, by a designation it names) should apply the same gate in the
filter, or a change of subject brings the old subject's passages along.

### Compaction in the turn

Each turn first compacts the conversation (`:history-budget`, default
6000 tokens, and `:keep-recent`, default 4) with the compaction
persona as `summarize`. The rewrite reads the summary; under
`:questions` the answer model does not. A failed compaction run fails
the turn, and the conversation's summary is put back as it was.
