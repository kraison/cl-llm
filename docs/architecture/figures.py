"""docs/architecture/figures.py -- draws the figures in
docs/architecture.md as standalone SVG files beside this script.

Every box and arrow is placed by hand: the coordinates below are the
layout.  After a change the figures show, edit the figure's function,
then run

    python3 docs/architecture/figures.py

and look at the result before committing it.  Python 3, standard
library only, with the shared helpers in svgfig.py (vendored)."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.dont_write_bytecode = True  # no __pycache__ beside the figures
from svgfig import Fig, write_figures  # noqa: E402  (vendored beside us)

# Four columns, 210 wide with 70 between, for the two system figures.
C = [60, 340, 620, 900]
CW = 210
RH = 84


def mid(x, w=CW):
    return x + w // 2


# ================================================================ FIG 1
# The language-model side.  Rows: R0 the systems that use the others,
# R1 rag and harness, R2 the core and the conversation store, R3 what
# lies outside.  The left channel (x 30) carries rag/vivace to the
# engine past conversation/vivace.
def fig_llm():
    R0, R1, R2, R3 = 60, 200, 340, 480
    f = Fig("f1", 1140, 650,
            "the language-model side: rag, its graph store, the chat "
            "turn, the harness and eval all reach a model through the "
            "core, the only system that makes an HTTP call")
    f.box(C[0], R0, CW, RH, "rag/eval",
          ["scorers over evidence bundles,", "and golden files"], "live")
    f.box(C[1], R0, CW, RH, "rag/chat",
          ["one grounded chat turn: compact,",
           "rewrite, retrieve, answer"], "live")
    f.box(C[2], R0, CW, RH, "eval",
          ["suites over dataset × variants;",
           "scorers and model judges"], "live")
    f.box(C[0], R1, CW, RH, "rag/vivace",
          ["chunks as graph vertices,", "searched by vector segment"],
          "live")
    f.box(C[1], R1, CW, RH, "rag",
          ["chunk, embed, store, search;", "fuse evidence, plan bounds"],
          "live")
    f.box(C[2], R1, CW, RH, "harness",
          ["a persona's bounded run:", "budgets, deadline, admission"],
          "live")
    f.box(C[0], R2, CW, RH, "conversation/vivace",
          ["stored conversations as graph", "vertices, one JSON each"],
          "live")
    f.box(C[1], R2, 490, RH, "cl-llm",
          ["conversations, tools and the tool loop, streaming;",
           "providers: Anthropic, OpenAI-compatible, mock;",
           "retry, then HTTP: the library's one way out"], "live")
    f.box(C[0], R3, CW, RH, "vivace-graph",
          ["graph-db/core: vertices,", "transactions, vector segments"],
          "open")
    f.box(C[2], R3, 490, RH, "model services",
          ["the Anthropic Messages API, or any OpenAI-compatible",
           "server: chat completions and embeddings"], "virt")
    # rag/eval: scorers on eval (over the top), bundles from rag
    f.edge([(mid(C[0]), R0), (mid(C[0]), 36), (mid(C[2]), 36),
            (mid(C[2]), R0)])
    f.label(445, 30, "scorers, by defscorer", "middle")
    f.edge([(230, R0 + RH), (230, 172), (400, 172), (400, R1)])
    f.label(300, 166, "bundles", "middle")
    # rag/chat
    f.edge([(480, R0 + RH), (480, R1)])
    f.label(488, 184, "hits")
    f.edge([(550, 124), (600, 124), (600, 242), (C[2], 242)])
    f.label(606, 176, "three runs a turn")
    # eval reaches the core down the right
    f.edge([(830, 100), (865, 100), (865, 382), (830, 382)])
    f.label(871, 250, "ask")
    # into the core
    f.edge([(mid(C[1]), R1 + RH), (mid(C[1]), R2)])
    f.label(453, 316, "ask; embeddings by retry")
    f.edge([(mid(C[2]), R1 + RH), (mid(C[2]), R2)])
    f.label(733, 316, "send, guarded")
    f.edge([(C[0] + CW, R2 + 42), (C[1], R2 + 42)])
    f.label(305, R2 + 36, "protocol", "middle")
    # the stores on the engine
    f.edge([(C[0] + CW, R1 + 42), (C[1], R1 + 42)])
    f.label(305, R1 + 36, "a store", "middle")
    f.edge([(C[0], R1 + 42), (30, R1 + 42), (30, R3 + 42), (C[0], R3 + 42)])
    f.label(24, 382, "chunks, vector search", "middle", rotate=-90)
    f.edge([(mid(C[0]), R2 + RH), (mid(C[0]), R3)])
    f.label(173, 456, "one vertex each")
    # out to the models
    f.edge([(mid(C[2]), R2 + RH), (mid(C[2]), R3)])
    f.label(733, 456, "HTTPS · JSON, SSE")
    f.text(30, 596, "Each box is an ASDF system, cl-llm/<name>, and each "
           "arrow points from a system to what it calls. Only the core "
           "makes HTTP calls: an embedder's request goes through its "
           "retry.", "t3")
    f.text(30, 610, "rag/chat's retrieve is a function the caller passes "
           "in, so it needs no store. Left out: rag/eval also uses eval's "
           "report, and the test, live and bench systems.", "t3")
    f.text(30, 624, "Teal: this library's systems. Amber: another library. "
           "Purple: the model side.", "t3")
    return f.svg()


# ================================================================ FIG 2
# The agent side.  Same grid.  The left channel (x 30) carries the
# Prolog tool to the engine; the top route (y 172) carries agent to the
# core over harness.
def fig_agent():
    R0, R1, R2, R3 = 60, 200, 340, 480
    f = Fig("f2", 1140, 650,
            "the agent side: a model calls the agent's tools, directly "
            "or over MCP; they read and write the memory, and retrieve "
            "evidence through rag and the claims source")
    f.box(C[0], R0, CW, RH, "agent/prolog",
          ["one read-only, bounded Prolog", "query tool over a store"],
          "live")
    f.box(C[1], R0, CW, RH, "agent/mcp",
          ["the agent tools as an MCP", "server, over stdio or TCP"],
          "live")
    f.box(C[2], R0, CW, RH, "an MCP client",
          ["a coding agent, which recalls", "and concludes through it"],
          "virt")
    f.box(C[0], R1, 490, RH, "agent",
          ["nine tools for a model: recall, trace, decisions-citing,",
           "conclude, conclude-absence, retract, list-taxonomy,",
           "retrieve, plan-bounds; each a cl-llm tool"], "live")
    f.box(C[2], R1, CW, RH, "harness",
          ["a persona's bounded run; the", "agent records runs as beliefs"])
    f.box(C[0], R2, CW, RH, "memory",
          ["beliefs, notes and decisions as",
           "temporal claims; a semantic index"], "live")
    f.box(C[1], R2, CW, RH, "rag/claims",
          ["a store's claims as rag evidence;",
           ":searched-empty when none"], "live")
    f.box(C[2], R2, CW, RH, "rag",
          ["fuse, plan-bounds, embed"])
    f.box(C[3], R2, CW, RH, "cl-llm",
          ["tools, ask, send;", "retry and HTTP"])
    f.box(C[0], R3, 490, RH, "vivace-graph",
          ["graph-db/spacetime: temporal claims and sources;",
           "graph-db/core: transactions, vector segments;",
           "graph-db/query: guarded Prolog"], "open")
    f.box(C[2], R3, 490, RH, "model services",
          ["embeddings for the semantic index and retrieve;",
           "chat for annotate-banners"], "virt")
    # the MCP side
    f.edge([(C[2], 100), (C[1] + CW, 100)])
    f.label(585, 94, "JSON-RPC", "middle")
    f.edge([(mid(C[1]), R0 + RH), (mid(C[1]), R1)])
    f.label(437, 176, "serves its tools", "end")
    f.edge([(C[1], 100), (C[0] + CW, 100)], "soft")
    f.label(305, 94, "if loaded", "middle")
    f.edge([(mid(C[0]), R0 + RH), (mid(C[0]), R1)])
    f.label(173, 176, "adds query")
    f.edge([(C[0], 100), (30, 100), (30, R3 + 42), (C[0], R3 + 42)])
    f.label(24, 300, "guarded Prolog", "middle", rotate=-90)
    # agent's calls
    f.edge([(mid(C[0]), R1 + RH), (mid(C[0]), R2)])
    f.label(173, 316, "recall, conclude, retract")
    f.edge([(mid(C[1]), R1 + RH), (mid(C[1]), R2)])
    f.label(453, 316, "claim sources")
    f.edge([(C[1] + CW, 230), (C[2], 230)])
    f.label(585, 224, "record-run", "middle")
    f.edge([(550, 262), (585, 262), (585, 370), (C[2], 370)])
    f.label(591, 316, "fuse, embed")
    f.edge([(520, R1), (520, 172), (1005, 172), (1005, R2)])
    f.label(760, 166, "tools, ask", "middle")
    # into rag and the core
    f.edge([(C[1] + CW, 400), (C[2], 400)])
    f.label(585, 394, "evidence", "middle")
    f.edge([(830, 262), (865, 262), (865, 370), (C[3], 370)])
    f.label(871, 316, "send")
    f.edge([(830, 400), (C[3], 400)])
    f.label(865, 416, "retry", "middle")
    # down to the engine and out to the models
    f.edge([(mid(C[0]), R2 + RH), (mid(C[0]), R3)])
    f.label(173, 456, "claims, transactions")
    f.edge([(mid(C[1]), R2 + RH), (mid(C[1]), R3)])
    f.label(453, 456, "claims-touching")
    f.edge([(mid(C[3]), R2 + RH), (mid(C[3]), R3)])
    f.label(1013, 456, "HTTPS · JSON")
    f.text(30, 596, "The memory does not load cl-llm or rag: its semantic "
           "index is handed an embedding function, by agent or by the "
           "MCP server's start-up. rag/claims serves any", "t3")
    f.text(30, 610, "store's claims; it sees the memory only because agent "
           "passes it the belief family. agent/mcp finds agent/prolog's "
           "tool by name at run time, not through ASDF.", "t3")
    f.text(30, 624, "Teal: this library's systems. Grey: systems drawn in "
           "full in the first figure. Amber: another library. Purple: "
           "the model side. Dashed: a lookup by name.", "t3")
    return f.svg()


# ================================================================ FIG 3
# One call, top to bottom.  Columns: A (x 60) the call, T (x 380) the
# tools, B (x 700) the streamed call, S (x 1020) reading the stream.
# Rows every 130 from y 60; the model service spans the foot.
def fig_request():
    A, T, B, S, W = 60, 380, 700, 1020, 240
    Y = [60, 190, 320, 450, 580]
    f = Fig("f3", 1300, 850,
            "a call: send runs the tool loop, each turn a provider "
            "request through retry and dexador; a streamed call takes "
            "the same request path and is read on the caller's thread")
    f.text(A, 46, "A CALL", "grp")
    f.text(B, 46, "A STREAMED CALL", "grp")
    f.box(A, Y[0], W, RH, "ask, send",
          ["send appends the user message",
           "and rolls it back on a failure"], "live")
    f.box(A, Y[1], W, RH, "run-tool-loop",
          ["one chat-request a turn, up to",
           "*max-tool-turns* (8) turns"], "live")
    f.box(A, Y[2], W, RH, "chat-request",
          ["a method per provider: Anthropic,",
           "OpenAI-compatible, mock; encodes",
           "the turn and decodes the reply"], "live")
    f.box(A, Y[3], W, RH, "request-with-retry",
          ["retries a 429 or 5xx up to 3 times,",
           "after 2^(n-1) s or Retry-After"], "live")
    f.box(A, Y[4], W, RH, "perform-request",
          ["dexador, keep-alive off; a socket",
           "error becomes an llm condition"], "live")
    f.box(T, Y[1], W, RH, "execute-tool-call",
          ["calls each tool-use part's tool",
           "in turn; an error becomes an",
           "errorp result"], "live")
    f.box(T, Y[2], W, RH, "a tool's function",
          ["the caller's Lisp code, on", "the caller's thread"])
    f.box(B, Y[0], W, RH, "open-streamed-response",
          ["with-streamed-response and",
           "do-deltas wrap it"], "live")
    f.box(B, Y[2], W, RH, "stream-request",
          ["the provider's method: the same",
           "encoding, with :stream t"], "live")
    f.box(B, Y[3], W, RH, "request-with-retry",
          ["the same retries, before", "the first event"], "live")
    f.box(B, Y[4], W, RH, "perform-stream-request",
          ["an open HTTP stream, owned", "by the streamed response"],
          "live")
    f.box(S, Y[4], W, RH, "next-event",
          ["sse:read-event, the provider's",
           "parse-stream-event, then",
           "accumulate-event"], "live")
    f.box(A, 710, 1200, 70, "model service",
          ["the Anthropic Messages API, /v1/messages, or an "
           "OpenAI-compatible server's <base-url>/chat/completions: "
           "HTTPS and JSON, SSE when streamed"], "virt")
    ca, cb = mid(A, W), mid(B, W)
    # the call
    f.edge([(ca, Y[0] + RH), (ca, Y[1])])
    f.label(ca + 8, Y[1] - 18, "with tools")
    f.edge([(A, 102), (36, 102), (36, Y[2] + 42), (A, Y[2] + 42)])
    f.label(30, 230, "without tools", "middle", rotate=-90)
    f.edge([(ca, Y[1] + RH), (ca, Y[2])])
    f.label(ca + 8, Y[2] - 18, "a turn")
    f.edge([(ca, Y[2] + RH), (ca, Y[3])])
    f.label(ca + 8, Y[3] - 18, "URL, headers, JSON")
    f.edge([(ca, Y[3] + RH), (ca, Y[4])])
    f.label(ca + 8, Y[4] - 18, "one attempt")
    f.edge([(ca, Y[4] + RH), (ca, 710)])
    f.label(ca + 8, 692, "HTTPS POST")
    # the tools
    f.edge([(A + W, 222), (T, 222)])
    f.label(340, 216, "tool-use", "middle")
    f.edge([(T, 252), (A + W, 252)])
    f.label(340, 268, "results", "middle")
    f.edge([(mid(T, W), Y[1] + RH), (mid(T, W), Y[2])])
    f.label(mid(T, W) + 8, Y[2] - 18, "arguments")
    # the streamed call
    f.edge([(cb, Y[0] + RH), (cb, Y[2])])
    f.label(cb + 8, 236, "the conversation")
    f.edge([(cb, Y[2] + RH), (cb, Y[3])])
    f.label(cb + 8, Y[3] - 18, "URL, headers, JSON")
    f.edge([(cb, Y[3] + RH), (cb, Y[4])])
    f.label(cb + 8, Y[4] - 18, "one attempt")
    f.edge([(cb, Y[4] + RH), (cb, 710)])
    f.label(cb + 8, 692, "HTTPS POST")
    f.edge([(B + W, 102), (1140, 102), (1140, Y[4])])
    f.label(1148, 330, "pulls each event")
    f.edge([(S, 622), (B + W, 622)])
    f.label(980, 616, "SSE", "middle")
    f.text(30, 808, "Everything runs on the caller's thread: the core "
           "starts no thread. A streamed call has no tool loop: its "
           "tool-use parts are collected and never run. Timeouts and "
           "socket", "t3")
    f.text(30, 822, "errors are not retried, only a 429 or 5xx status. "
           "Left out: the mock provider's request methods, which answer "
           "from a script without HTTP.", "t3")
    f.text(30, 836, "Teal: this library's functions. Purple: the model "
           "side.", "t3")
    return f.svg()


# ================================================================ FIG 4
# The memory server.  Left: the client, the solo server (top), the
# relay and a signal.  Middle: the image process (x 530..1020) with its
# threads in two columns (x 550, 790).  Right: the store and the
# embedding service (x 1080).
def fig_server():
    f = Fig("f4", 1300, 790,
            "the memory MCP server: a solo process per client over "
            "stdio, or one image whose listener starts a thread per "
            "client; an indexer thread embeds what the tools wrote")
    f.box(30, 330, 190, RH, "an MCP client",
          ["a coding agent; it starts", "the server, or the relay"],
          "virt")
    f.box(290, 40, 300, 100, "memory-mcp.lisp",
          ["solo: one process per client, on",
           "stdio; main runs each tool call;",
           "indexer and buffer pool as below"], "live")
    f.box(290, 330, 190, RH, "memory-mcp-client",
          ["a relay process: one thread", "each way, stdio and socket"],
          "sub")
    f.box(270, 600, 190, 64, "SIGTERM",
          ["from a supervisor or a shell"], "note")
    f.rect(530, 190, 490, 520, "hostbox")
    f.text(546, 212, "MEMORY-IMAGE.LISP · ONE PROCESS, MANY CLIENTS",
           "grp")
    f.box(550, 230, 210, RH, "listener",
          ["accepts, polling every 0.5 s;",
           "a thread per connection"], "live")
    f.box(790, 230, 210, RH, "swank",
          ["loopback port 4008, for",
           "inspection; its own threads"], "open")
    f.box(550, 360, 210, RH, "connection × N",
          ["one per client: a hello, then",
           "run-server; runs the tool calls"], "live")
    f.box(790, 480, 210, RH, "endpoint-indexer",
          ["embeds dirty endpoints with no",
           "lock held: the next figure"], "live")
    f.box(550, 600, 210, RH, "main",
          ["sleeps; on SIGTERM it unwinds",
           "and the exit hook runs stop"], "live")
    f.box(790, 600, 210, RH, "buffer-pool-thread",
          ["the engine's: refills buffers",
           "each second until the exit"], "open")
    f.cyl(1080, 330, 190, 110, "memory store",
          ["a graph-db directory for", "each scope store, and the",
           "system clock"], "store")
    f.box(1080, 520, 190, RH, "embedding service",
          ["<base>/embeddings: 30 s,", "no retries"], "virt")
    # clients in
    f.edge([(125, 330), (125, 90), (290, 90)])
    f.label(133, 210, "JSON-RPC · stdio")
    f.edge([(220, 372), (290, 372)])
    f.label(255, 366, "stdio", "middle")
    f.edge([(440, 330), (440, 272), (550, 272)])
    f.label(448, 264, "TCP 4009")
    f.edge([(655, 314), (655, 360)])
    f.label(663, 342, "starts")
    # the work
    f.edge([(760, 402), (1080, 402)])
    f.label(920, 396, "reads, writes", "middle")
    f.edge([(700, 444), (700, 522), (790, 522)])
    f.label(708, 470, "notify on write")
    f.edge([(1000, 500), (1175, 500), (1175, 440)])
    f.label(1183, 478, "vectors")
    f.edge([(1000, 545), (1080, 545)])
    f.label(1040, 539, "embed", "middle")
    f.edge([(460, 632), (550, 632)])
    f.label(495, 626, "forwarded", "middle")
    # the solo server's store
    f.edge([(590, 70), (1175, 70), (1175, 330)])
    f.label(880, 64, "the same store, never two processes at once",
            "middle")
    f.text(30, 742, "SWANK listens only on loopback, and so does the "
           "listener unless a principals file allows more. stop runs "
           "the indexer's stop (35 s bound), the listener's, then", "t3")
    f.text(30, 756, "closes each store without a snapshot and the clock; "
           "connection threads are not joined. A retrieve tool call "
           "embeds its query on its own thread.", "t3")
    f.text(30, 770, "Teal: this library's threads. Dashed: a process the "
           "client starts. Amber: another library's threads. Purple: "
           "the model side. Heavy ink: the store.", "t3")
    return f.svg()


# ================================================================ FIG 5
# The endpoint indexer.  Left column (x 40): start, prepare, off.
# Middle (x 380): await above, pass below.  Right (x 740): notify, stop
# and the waits a pass can choose.
def fig_indexer():
    f = Fig("f5", 1060, 560,
            "the endpoint indexer: it waits under its lock for a notify, "
            "a deadline or a stop, then drains with no lock held and "
            "chooses its next wait")
    f.box(40, 60, 230, RH, "start-endpoint-indexer",
          ["sets pending, so the worker",
           "sweeps at once"], "live")
    f.box(380, 60, 260, RH, "%indexer-await",
          ["under the lock: waits for a notify,",
           "a deadline or a stop; a hard",
           "deadline outlasts any notify"], "live")
    f.box(380, 260, 260, RH, "%indexer-pass",
          ["no lock held: embeds each dirty",
           "endpoint and stores its vector,",
           "then picks the next wait"], "live")
    f.box(40, 260, 230, RH, "%indexer-prepare",
          ["runs PREPARE, the embedder probe,",
           "when the start-up probe failed;",
           "retried on the hard backoff"], "live")
    f.box(40, 400, 230, RH, "off",
          ["10 failed probes, or a probe",
           "that says the index is off:",
           "the worker's thread returns"], "halt")
    f.box(740, 60, 280, RH, "notify-endpoint-indexer",
          ["sets pending under the lock; the",
           "conclude, conclude-absence and",
           "retract tools call it after a write"])
    f.box(740, 180, 280, 64, "stop-endpoint-indexer",
          ["sets stop-p; joins, or abandons"])
    f.box(740, 290, 280, 112, "the next wait",
          ["clean: idle, until a notify",
           "still dirty: 1 s, soft",
           "an error: the backoff, hard,",
           "doubling to 60 s; logged once",
           "an outage"], "note")
    f.edge([(270, 102), (380, 102)])
    f.label(325, 96, "pending", "middle")
    f.edge([(740, 102), (640, 102)])
    f.label(690, 96, "pending", "middle")
    f.edge([(740, 212), (700, 212), (700, 130), (640, 130)])
    f.label(706, 172, "stop-p")
    f.edge([(470, 144), (470, 260)])
    f.label(478, 206, "drain")
    f.edge([(560, 260), (560, 144)])
    f.label(568, 206, "next wait")
    f.edge([(640, 330), (740, 330)], "soft")
    f.label(690, 324, "one of", "middle")
    f.edge([(380, 118), (330, 118), (330, 300), (270, 300)])
    f.label(322, 220, "not ready", "end")
    f.edge([(270, 325), (355, 325), (355, 136), (380, 136)])
    f.label(361, 240, "ready")
    f.edge([(155, 344), (155, 400)])
    f.label(163, 376, "gives up")
    f.text(30, 516, "pending, idle, failing, off and stop-p live under "
           "the worker's lock; a notify is a flag, so many collapse "
           "into one drain. A hard wait is why a test that", "t3")
    f.text(30, 530, "retracts during an outage must hold the embedder "
           "until it has (#99). wait-endpoint-indexer polls idle; "
           "stop-endpoint-indexer's bound is the caller's.", "t3")
    f.text(30, 544, "Teal: the worker's steps. Red: it stops for good. "
           "Dotted: the choice a pass makes.", "t3")
    return f.svg()


# ================================================================ FIG 6
# The memory store.  Left (x 40): the two sources.  Middle (x 420): the
# belief family over the endpoint vector.  Right (x 840): the trace
# family.
def fig_memory():
    f = Fig("f6", 1180, 574,
            "the memory store: beliefs and decision traces are temporal "
            "claims about endpoints; notes and banners are the sources "
            "they can link to; an endpoint vector embeds an endpoint")
    D = "⇢"
    note = f.entity(40, 60, "SOURCE · memory/schema.lisp", "memory-note",
                    "note-name (:memory-note)",
                    ["description, type", "modified (RFC 3339)", "body"],
                    "capture-memory-dir", w=240, store=True)
    ban = f.entity(40, 280, "SOURCE · memory/schema.lisp", "memory-banner",
                   "bn-key: <note>#<position>",
                   ["bn-position, bn-kind",
                    "bn-date, bn-text"],
                   "scan-banners in capture", w=240, store=True)
    bel = f.entity(420, 60, "CLAIM FAMILY · graph-db/spacetime",
                   "belief (unary, binary, link)",
                   "producer, subject, relation, start",
                   ["subject: namespace . key",
                    "object: namespace . key (binary)",
                    "relation, producer, method",
                    "standing, confidence",
                    "extent: when it held",
                    "transaction extent: when stored"],
                   "record-belief, record-absence, conclude",
                   w=330, store=True)
    tr = f.entity(840, 60, "CLAIM FAMILY · graph-db/spacetime",
                  "trace (binary)", "subject (:decision . id)",
                  ["relation: concluded, attempted,",
                   "  refused or evidence",
                   f"object {D} (:claim . cite),",
                   "  (:rule . r), (:violation . v)",
                   "method: a store, a violation"],
                  "conclude", w=300, store=True)
    ev = f.entity(420, 330, "VERTEX · memory/schema.lisp",
                  "endpoint-vector", "none unique: ev-endpoint-index",
                  [f"ev-namespace, ev-key {D} endpoint",
                   "ev-model",
                   "embedding (vector segment)"],
                  "the endpoint indexer", w=330, store=True)
    # the engine's edges to registered sources
    y = bel["row"](0)
    f.edge([(bel["x"], y), (note["r"], y)])
    f.label(350, y - 6, "subject-of, object-of", "middle")
    y = bel["row"](1)
    f.edge([(bel["x"], y), (330, y), (330, ban["row"](0)),
            (ban["r"], ban["row"](0))])
    f.label(336, 250, "subject-of, object-of")
    # a vector's edge to its thing's node, any source (#111); the
    # elbow at x 300 lifts it into the banner box, inside the
    # subject-of line's x 330 (#112 made the box a row shorter)
    y = ev["row"](0)
    f.edge([(ev["x"], y), (300, y), (300, ban["row"](1)),
            (ban["r"], ban["row"](1))])
    f.label(360, y - 6, "vector-of", "middle")
    # links by value
    y = tr["row"](2)
    f.edge([(tr["x"], y), (bel["r"], y)], "soft")
    f.label(795, y - 6, "a cite", "middle")
    f.edge([(585, ev["y"]), (585, bel["b"])], "soft")
    f.label(593, 300, "the same namespace . key")
    f.text(30, 488, "A binary belief's key also holds its object. An "
           "absence is a unary belief with an absence standing; a "
           "decision is the trace claims sharing its subject. "
           "Superseded-by and outdated-by are worked out when recall",
           "t3")
    f.text(30, 502, "reads; a retraction closes the transaction extent "
           "and deletes nothing. Only sources (memory-note, "
           "memory-banner, a host's own) get edges; every other "
           "endpoint", "t3")
    f.text(30, 516, "is a namespace . key pair, such as :digest for a "
           "note's content hash. A banner's note and link are its "
           "annotates and links-to beliefs. Left out: the engine's "
           "indexes and constraints.", "t3")
    f.text(30, 530, "A belief of a relation a host declared a link "
           "(declare-link-relation), whose object is a thing with a "
           "node, is itself the edge from its subject's node to its "
           "object's (belief-link), with", "t3")
    f.text(30, 544, "every claim slot on the edge. No relation is a "
           "link until a host declares one. Solid: an edge; vector-of "
           "reaches any source's node. Dashed: a link by value.", "t3")
    return f.svg()


# ================================================================ FIG 7
# The values.  Top (y 60..400): a conversation and how it is stored.
# Bottom (y 480..): retrieval's documents, chunks, hits and stores.
def fig_values():
    f = Fig("f7", 1200, 850,
            "the library's values: a conversation holds messages of "
            "parts and is stored as JSON; a document is split into "
            "chunks, kept in a store, and found as hits")
    D = "⇢"
    f.text(40, 44, "CONVERSATIONS", "grp")
    conv = f.entity(40, 60, "CLASS · src/core.lisp", "conversation",
                    "none: an object",
                    ["messages", "system", "provider, model",
                     "parameters"], "make-conversation, send", w=230)
    msg = f.entity(320, 60, "CLASS · src/core.lisp", "message",
                   "none: an object",
                   ["role: :user or :assistant", "parts"],
                   "send, the tool loop", w=230)
    part = f.entity(600, 60, "CLASS · src/core.lisp", "content-part",
                    "a text, tool-use or tool-result part",
                    ["text-part: text",
                     "tool-use-part: id, name, arguments",
                     f"tool-result-part: tool-use-id {D} id,",
                     "  content, errorp"],
                    "decode-response, the tool loop", w=330)
    st = f.entity(40, 250, "CLASS · src/stored-conversation.lisp",
                  "stored-conversation", "id: c-<time>-<n>-<random>",
                  [f"conversation {D} one, wrapped",
                   "owner, title, created, updated",
                   "summary, summarized: a count",
                   "turns: annotations",
                   "current-p"], "save-conversation", w=260)
    f.cyl(360, 250, 230, 96, "<dir>/<id>.json",
          ["the file store, in the core:", "a temp file, then a rename"],
          "store")
    vx = f.entity(640, 250, "VERTEX · conversation-vivace/store.lisp",
                  "stored-conversation-vertex", "cv-id, indexed, not unique",
                  ["cv-owner, cv-updated, cv-current",
                   "cv-json: the whole record"],
                  "the graph store", w=330, store=True)
    f.edge([(conv["r"], conv["row"](0)), (msg["x"], conv["row"](0))])
    f.label(295, conv["row"](0) - 6, "list", "middle")
    f.edge([(msg["r"], msg["row"](1)), (part["x"], msg["row"](1))])
    f.label(575, msg["row"](1) - 6, "list", "middle")
    f.edge([(155, st["y"]), (155, conv["b"])])
    f.label(163, 230, "wraps one")
    f.edge([(st["r"], 300), (360, 300)])
    f.label(330, 294, "save", "middle")
    f.edge([(st["r"], 380), (615, 380), (615, 310), (vx["x"], 310)])
    f.label(450, 374, "or save, as JSON", "middle")
    f.text(40, 464, "RETRIEVAL", "grp")
    doc = f.entity(40, 480, "STRUCT · rag/document.lisp", "document",
                   "id", ["text", "metadata"], "the caller", w=230)
    ch = f.entity(320, 480, "STRUCT · rag/document.lisp", "chunk",
                  "none: a value",
                  ["text", f"document-id {D} id", "metadata",
                   "embedding"], "split-text, add-documents", w=230)
    hit = f.entity(600, 480, "STRUCT · rag/document.lisp", "hit",
                   "none: a value", ["chunk", "score"], "search",
                   w=230)
    f.box(900, 470, 260, 76, "memory-store",
          ["chunks in a vector; save-store", "writes one sexp file"],
          "store")
    f.box(900, 560, 260, 76, "sparse-store",
          ["BM25 postings, in memory", "only: it is never saved"])
    f.box(900, 650, 260, 76, "graph-store",
          ["rag-chunk vertices, rag/vivace:",
           ":segment, :cache or :scan"], "store")
    f.edge([(ch["x"], ch["row"](1)), (doc["r"], ch["row"](1))], "soft")
    f.label(295, ch["row"](1) - 6, "by id", "middle")
    f.edge([(hit["x"], hit["row"](0)), (ch["r"], hit["row"](0))])
    f.label(575, hit["row"](0) - 6, "one", "middle")
    # a bus joins the three stores: either edge means any one of them
    f.edge([(880, 508), (880, 688)], end=False)
    for y in (508, 598, 688):
        f.edge([(880, y), (900, y)], end=False)
    f.edge([(435, ch["b"]), (435, 760), (880, 760), (880, 688)])
    f.label(650, 754, "store-add, into any one store", "middle")
    f.edge([(880, 540), (hit["r"], 540)])
    f.label(855, 534, "search", "middle")
    f.text(30, 800, "A stored conversation keeps no provider. A "
           "tool-result part names its tool-use part by id. "
           "memory-store's file is read back by load-store; the graph "
           "store's save does nothing,", "t3")
    f.text(30, 814, "since the graph is its own file. Left out: the "
           "harness's persona and run, the evidence bundle and its "
           "bounds, and the streamed response.", "t3")
    f.text(30, 828, "Heavy ink: kept on disk. Plain: in memory only. "
           "Dashed: a link by value.", "t3")
    return f.svg()


FIGURES = [("llm", fig_llm), ("agent", fig_agent),
           ("request", fig_request), ("server", fig_server),
           ("indexer", fig_indexer), ("memory", fig_memory),
           ("values", fig_values)]

if __name__ == "__main__":
    write_figures(FIGURES, os.path.dirname(os.path.abspath(__file__)))
