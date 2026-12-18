;;;; cl-llm.asd

(defsystem "cl-llm"
  :description "Common Lisp library for interacting with and tuning LLMs"
  :author "Kevin Raison"
  :license "MIT"
  :version "0.1.0"
  :depends-on ("dexador" "com.inuoe.jzon" "uiop")
  :serial t
  :components ((:module "src"
                :serial t
                :components ((:file "packages")
                             (:file "conditions")
                             (:file "json")
                             (:file "sse")
                             (:file "http")
                             (:file "retry")
                             (:file "core")
                             (:file "tools")
                             (:file "protocol")
                             (:module "providers"
                              :serial t
                              :components ((:file "anthropic")
                                           (:file "openai")))
                             (:file "tool-loop")
                             (:file "facade")
                             (:file "streaming")
                             (:file "mock")
                             (:file "stored-conversation")
                             (:file "conversation-store")
                             (:file "compaction"))))
  :in-order-to ((test-op (test-op "cl-llm/tests"))))

(defsystem "cl-llm/tests"
  :description "Offline test suite for cl-llm"
  :license "MIT"
  :depends-on ("cl-llm" "fiveam")
  :serial t
  :components ((:module "tests"
                :serial t
                :components ((:file "packages")
                             (:file "suite")
                             (:file "json")
                             (:file "conditions")
                             (:file "sse")
                             (:file "fake-driver")
                             (:file "http")
                             (:file "retry")
                             (:file "core")
                             (:file "protocol")
                             (:file "anthropic")
                             (:file "tools")
                             (:file "facade")
                             (:file "tool-loop")
                             (:file "streaming")
                             (:file "openai")
                             (:file "mock")
                             (:file "stored-conversation")
                             (:file "conversation-store")
                             (:file "compaction"))))
  :perform (test-op (op c)
             (unless (symbol-call :cl-llm.test :run-offline-suite)
               (error "cl-llm test suite failed."))))

(defsystem "cl-llm/live"
  :description "Live-endpoint tests for cl-llm. Requires CL_LLM_LIVE=1."
  :license "MIT"
  :depends-on ("cl-llm" "cl-llm/harness" "cl-llm/rag/chat" "fiveam")
  :serial t
  :components ((:module "live"
                :serial t
                :components ((:file "packages")
                             (:file "live"))))
  :perform (test-op (op c)
             (unless (symbol-call :fiveam :run! (find-symbol* :cl-llm-live-suite :cl-llm.live))
               (error "cl-llm live suite failed."))))

(defsystem "cl-llm/eval"
  :description "Evaluation harness for cl-llm: dataset x variants x scorers."
  :license "MIT"
  :depends-on ("cl-llm")
  :serial t
  :components ((:module "eval"
                :serial t
                :components ((:file "packages")
                             (:file "score")
                             (:file "case")
                             (:file "scorer")
                             (:file "judge")
                             (:file "suite")
                             (:file "run")
                             (:file "report"))))
  :in-order-to ((test-op (test-op "cl-llm/eval/tests"))))

(defsystem "cl-llm/eval/tests"
  :description "Offline test suite for cl-llm/eval."
  :license "MIT"
  :depends-on ("cl-llm/eval" "fiveam")
  :serial t
  :components ((:module "tests-eval"
                :serial t
                :components ((:file "packages")
                             (:file "suite")
                             (:file "score")
                             (:file "scorer")
                             (:file "judge")
                             (:file "run")
                             (:file "report"))))
  :perform (test-op (op c)
             (unless (symbol-call :fiveam :run!
                                  (find-symbol* :cl-llm-eval-suite :cl-llm.eval.test))
               (error "cl-llm/eval test suite failed."))))

(defsystem "cl-llm/rag"
  :description "Retrieval-augmented generation for cl-llm."
  :license "MIT"
  :depends-on ("cl-llm" "cl-temporal-extent")
  :serial t
  :components ((:module "rag"
                :serial t
                :components ((:file "packages")
                             (:file "embed")
                             (:file "document")
                             (:file "chunk")
                             (:file "store")
                             (:file "retrieve")
                             (:file "index")
                             (:file "sparse")
                             (:file "hybrid")
                             (:file "bundle")
                             (:file "answer"))))
  :in-order-to ((test-op (test-op "cl-llm/rag/tests"))))

(defsystem "cl-llm/rag/tests"
  :description "Offline test suite for cl-llm/rag."
  :license "MIT"
  :depends-on ("cl-llm/rag" "fiveam")
  :serial t
  :components ((:module "tests-rag"
                :serial t
                :components ((:file "packages")
                             (:file "suite")
                             (:file "embed")
                             (:file "document")
                             (:file "store")
                             (:file "retrieve")
                             (:file "index")
                             (:file "sparse")
                             (:file "hybrid")
                             (:file "bundle")
                             (:file "answer"))))
  :perform (test-op (op c)
             (unless (symbol-call :fiveam :run!
                                  (find-symbol* :cl-llm-rag-suite :cl-llm.rag.test))
               (error "cl-llm/rag test suite failed."))))

(defsystem "cl-llm/rag/live"
  :description "Live embeddings tests for cl-llm/rag. Requires CL_LLM_LIVE=1."
  :license "MIT"
  :depends-on ("cl-llm/rag" "fiveam")
  :serial t
  :components ((:module "live-rag"
                :serial t
                :components ((:file "packages")
                             (:file "live"))))
  :perform (test-op (op c)
             (unless (symbol-call :fiveam :run!
                                  (find-symbol* :cl-llm-rag-live-suite :cl-llm.rag.live))
               (error "cl-llm/rag live suite failed."))))

(defsystem "cl-llm/rag/vivace"
  :description "vivace-graph (graph-db) backed vector store for cl-llm/rag."
  :license "MIT"
  ;; graph-db/CORE, not the full graph-db: the chunk store is embedded
  ;; and needs no HTTP server or replication transport, and the full
  ;; system's :ningle/:clack web stack should not be the price of a
  ;; vector store -- a headless service host found it exactly that way.
  :depends-on ("cl-llm/rag" "graph-db/core")
  :serial t
  :pathname "vivace/"
  :components ((:file "packages")
               (:file "schema")
               (:file "store"))
  ;; Without this, (asdf:test-system :cl-llm/rag/vivace) is a silent no-op
  ;; and the heap canary of #11 never runs (the #26 trap).
  :in-order-to ((test-op (test-op "cl-llm/rag/vivace/tests"))))

(defsystem "cl-llm/rag/claims"
  :description "Claim traversal as an evidence-bundle source (#13 unit 3)."
  :license "MIT"
  :depends-on ("cl-llm/rag" "graph-db/spacetime")
  :serial t
  :pathname "claims/"
  :components ((:file "packages")
               (:file "source"))
  ;; Without this, (asdf:test-system :cl-llm/rag/claims) is a silent
  ;; no-op -- CI's claims step ran nothing from ad0d2eb until this
  ;; landed (kraison/cl-llm#26).
  :in-order-to ((test-op (test-op "cl-llm/rag/claims/tests"))))

(defsystem "cl-llm/rag/claims/tests"
  :description "On-disk-graph tests for cl-llm/rag/claims."
  :license "MIT"
  :depends-on ("cl-llm/rag/claims" "fiveam")
  :serial t
  :pathname "tests-claims/"
  :components ((:file "packages")
               (:file "source-tests"))
  :perform (test-op (op c)
             (unless (symbol-call :fiveam :run! :cl-llm-rag-claims)
               (error "cl-llm/rag/claims suite failed."))))

(defsystem "cl-llm/memory"
  :description "Tenant three: an agent's beliefs as claims (#16)."
  :license "MIT"
  ;; graph-db/spacetime only -- never cl-llm core or cl-llm/rag: this
  ;; tenant needs no LLM (spec 2026-09-01-agent-memory-tenant SS8).
  ;; BORDEAUX-THREADS for the semantic index's worker (#78 SS4.3);
  ;; graph-db already loads it, so no new code arrives.
  :depends-on ("graph-db/spacetime" "ironclad" "babel"
               "bordeaux-threads")
  :serial t
  :pathname "memory/"
  :components ((:file "packages")
               (:file "schema")
               (:file "write")
               (:file "links")
               (:file "profile")
               (:file "scope")
               (:file "recall")
               (:file "vocabulary")
               (:file "index")
               (:file "capture")
               (:file "banners")
               (:file "cite")
               (:file "trace")
               (:file "migrate"))
  ;; The test-op link: without it TEST-SYSTEM is a silent no-op
  ;; (docs/ci.md, kraison/cl-llm#26).
  :in-order-to ((test-op (test-op "cl-llm/memory/tests"))))

(defsystem "cl-llm/memory/tests"
  :description "On-disk-graph tests for cl-llm/memory."
  :license "MIT"
  :depends-on ("cl-llm/memory" "fiveam")
  :serial t
  :pathname "tests-memory/"
  :components ((:file "packages")
               (:file "harness")
               (:file "schema-tests")
               (:file "write-tests")
               (:file "recall-tests")
               (:file "vocabulary-tests")
               (:file "profile-tests")
               (:file "index-tests")
               (:file "capture-tests")
               (:file "cite-tests")
               (:file "trace-tests")
               (:file "store-tests")
               (:file "scope-tests")
               (:file "banner-tests")
               (:file "link-tests")
               (:file "vector-edge-tests")
               (:file "migrate-tests"))
  :perform (test-op (op c)
             (unless (symbol-call :fiveam :run! :cl-llm-memory)
               (error "cl-llm/memory suite failed."))))

(defsystem "cl-llm/conversation/vivace"
  :description "Stored conversations in a caller-owned graph-db graph (#89)."
  :license "MIT"
  ;; graph-db/CORE: no web stack, as cl-llm/rag/vivace.
  :depends-on ("cl-llm" "graph-db/core" "bordeaux-threads")
  :serial t
  :pathname "conversation-vivace/"
  :components ((:file "packages")
               (:file "store")
               (:file "turn-store"))
  :in-order-to ((test-op (test-op "cl-llm/conversation/vivace/tests"))))

(defsystem "cl-llm/conversation/vivace/tests"
  :description "On-disk graph tests for cl-llm/conversation/vivace."
  :license "MIT"
  :depends-on ("cl-llm/conversation/vivace" "fiveam")
  :serial t
  :pathname "tests-conversation-vivace/"
  :components ((:file "packages")
               (:file "suite")
               (:file "store-tests")
               (:file "turn-store-tests"))
  :perform (test-op (op c)
             (unless (symbol-call :fiveam :run!
                                  (find-symbol* :cl-llm-conversation-vivace
                                                :keyword))
               (error "cl-llm/conversation/vivace test suite failed."))))

(defsystem "cl-llm/harness"
  :description "Run a named persona as a bounded, attributed, guarded run
(#85).  The one cl-llm system that uses threads: the per-persona
concurrency limit needs a lock."
  :license "MIT"
  :depends-on ("cl-llm" "bordeaux-threads")
  :serial t
  :pathname "harness/"
  :components ((:file "packages")
               (:file "persona")
               (:file "run")
               (:file "guard")
               (:file "state")
               (:file "run-persona"))
  :in-order-to ((test-op (test-op "cl-llm/harness/tests"))))

(defsystem "cl-llm/harness/tests"
  :description "Offline test suite for cl-llm/harness."
  :license "MIT"
  :depends-on ("cl-llm/harness" "fiveam")
  :serial t
  :pathname "tests-harness/"
  :components ((:file "packages")
               (:file "suite")
               (:file "persona-tests")
               (:file "run-tests")
               (:file "run-persona-tests")
               (:file "state-tests"))
  :perform (test-op (op c)
             (unless (symbol-call :fiveam :run!
                                  (find-symbol* :cl-llm-harness :keyword))
               (error "cl-llm/harness test suite failed."))))

(defsystem "cl-llm/rag/chat"
  :description "A RAG turn that understands follow-ups: rewrite, retrieve,
answer, each a harness run (#90)."
  :license "MIT"
  :depends-on ("cl-llm/rag" "cl-llm/harness")
  :serial t
  :pathname "rag-chat/"
  :components ((:file "packages")
               (:file "turn"))
  :in-order-to ((test-op (test-op "cl-llm/rag/chat/tests"))))

(defsystem "cl-llm/rag/chat/tests"
  :description "Offline test suite for cl-llm/rag/chat."
  :license "MIT"
  :depends-on ("cl-llm/rag/chat" "fiveam")
  :serial t
  :pathname "tests-rag-chat/"
  :components ((:file "packages")
               (:file "suite")
               (:file "turn-tests")
               (:file "options-tests"))
  :perform (test-op (op c)
             (unless (symbol-call :fiveam :run!
                                  (find-symbol* :cl-llm-rag-chat :keyword))
               (error "cl-llm/rag/chat test suite failed."))))

(defsystem "cl-llm/agent"
  :description "The agent tool surface over cl-llm/memory and the
retrieval planner (#14 unit 2)."
  :license "MIT"
  ;; No web stack: the guarded query tool lives in cl-llm/agent/prolog.
  :depends-on ("cl-llm" "cl-llm/memory" "cl-llm/rag/claims"
               "cl-llm/harness")
  :serial t
  :pathname "agent/"
  ;; EXTRACT before SCOPE: MAKE-SCOPE checks ENDPOINT-EMBEDDER-P (#78).
  :components ((:file "packages")
               (:file "render")
               (:file "extract")
               (:file "scope")
               (:file "memory-tools")
               (:file "taxonomy-tool")
               (:file "planner-tools")
               (:file "agent")
               (:file "annotate")
               (:file "accounting"))
  :in-order-to ((test-op (test-op "cl-llm/agent/tests"))))

(defsystem "cl-llm/agent/tests"
  :description "On-disk, two-store, scripted-model tests for cl-llm/agent."
  :license "MIT"
  ;; cl-llm/memory/tests for %REPLACE-ALL-IN-FILE, shared rather than
  ;; duplicated (#14 unit 3 residual).
  :depends-on ("cl-llm/agent" "cl-llm/memory/tests" "fiveam")
  :serial t
  :pathname "tests-agent/"
  :components ((:file "packages")
               (:file "harness")
               (:file "memory-tools-tests")
               (:file "taxonomy-tool-tests")
               (:file "extract-tests")
               (:file "planner-tools-tests")
               (:file "loop-tests")
               (:file "annotate-tests")
               (:file "accounting-tests"))
  :perform (test-op (op c)
             (unless (symbol-call :fiveam :run! :cl-llm-agent)
               (error "cl-llm/agent suite failed."))))

(defsystem "cl-llm/agent/prolog"
  :description "A guarded free-text Prolog tool for the agent (#14 unit 2)."
  :license "MIT"
  ;; graph-db/query is the web-free home of the #279 guard
  ;; (kraison/vivace-graph#322, since #329).
  :depends-on ("cl-llm/agent" "graph-db/query")
  :serial t
  :pathname "agent/prolog/"
  :components ((:file "packages") (:file "query"))
  :in-order-to ((test-op (test-op "cl-llm/agent/prolog/tests"))))

(defsystem "cl-llm/agent/prolog/tests"
  :description "Tests for the guarded query tool."
  :license "MIT"
  :depends-on ("cl-llm/agent/prolog" "cl-llm/agent/tests" "fiveam")
  :serial t
  :pathname "tests-agent-prolog/"
  :components ((:file "packages") (:file "query-tests"))
  :perform (test-op (op c)
             (unless (symbol-call :fiveam :run! :cl-llm-agent-prolog)
               (error "cl-llm/agent/prolog suite failed."))))

(defsystem "cl-llm/agent/mcp"
  :description "The agent memory as its own MCP server (#57)."
  :license "MIT"
  ;; cl-mcp and opsis/conditions are not in the Quicklisp dist
  ;; (docs/ci.md); yason and bordeaux-threads are used here directly.
  :depends-on ("cl-llm/agent" "cl-mcp" "usocket" "bordeaux-threads"
               "yason")
  :serial t
  :pathname "agent/mcp/"
  :components ((:file "packages")
               (:file "config")
               (:file "adapter")
               (:file "identity")
               (:file "listener"))
  :in-order-to ((test-op (test-op "cl-llm/agent/mcp/tests"))))

(defsystem "cl-llm/agent/mcp/tests"
  :description "The MCP adapter, the listener, and the solo process."
  :license "MIT"
  :depends-on ("cl-llm/agent/mcp" "cl-llm/agent/prolog"
               "cl-llm/agent/tests" "cl-mcp/client" "fiveam")
  :serial t
  :pathname "tests-agent-mcp/"
  :components ((:file "packages")
               (:file "harness")
               (:file "config-tests")
               (:file "adapter-tests")
               (:file "identity-tests")
               (:file "listener-tests")
               (:file "process-tests")
               (:file "client-tests"))
  :perform (test-op (op c)
             (unless (symbol-call :fiveam :run! :cl-llm-agent-mcp)
               (error "cl-llm/agent/mcp suite failed."))))

(defsystem "cl-llm/agent/live"
  :description "Live: annotate-banners against a real provider.
Requires CL_LLM_LIVE=1."
  :license "MIT"
  :depends-on ("cl-llm/agent" "cl-llm/agent/tests" "fiveam")
  :serial t
  :pathname "live-agent/"
  :components ((:file "packages") (:file "live"))
  :perform (test-op (op c)
             (unless (symbol-call :fiveam :run! :cl-llm-agent-live)
               (error "cl-llm/agent/live suite failed."))))

(defsystem "cl-llm/rag/vivace/tests"
  :description "Offline (in-memory-graph) tests for cl-llm/rag/vivace."
  :license "MIT"
  :depends-on ("cl-llm/rag/vivace" "cl-llm/rag" "fiveam")
  :serial t
  :pathname "tests-vivace/"
  :components ((:file "packages")
               (:file "suite")
               (:file "schema")
               (:file "store-scan")
               (:file "store-cache")
               (:file "store-segment")
               (:file "integration")
               ;; Last: its canary reads what the whole run left (#11).
               (:file "heap"))
  :perform (test-op (o c)
             (unless (uiop:symbol-call :fiveam :run! :cl-llm-rag-vivace)
               (error "cl-llm/rag/vivace tests failed."))))

(defsystem "cl-llm/rag/eval"
  :description "Deterministic scoring of retrieval bundles."
  :license "MIT"
  :depends-on ("cl-llm/rag" "cl-llm/eval")
  :serial t
  :pathname "rag-eval/"
  :components ((:file "packages")
               (:file "scorers")
               (:file "golden"))
  :in-order-to ((test-op (test-op "cl-llm/rag/eval/tests"))))

(defsystem "cl-llm/rag/eval/tests"
  :description "Offline test suite for cl-llm/rag/eval."
  :license "MIT"
  :depends-on ("cl-llm/rag/eval" "fiveam")
  :serial t
  :pathname "tests-rag-eval/"
  :components ((:file "packages")
               (:file "suite")
               (:file "scorers")
               (:file "golden"))
  :perform (test-op (op c)
             (unless (symbol-call :fiveam :run!
                                  (find-symbol* :cl-llm-rag-eval-suite
                                                :cl-llm.rag.eval.test))
               (error "cl-llm/rag/eval test suite failed."))))

(defsystem "cl-llm/bench"
  :description "Benchmarks for cl-llm/rag. Not loaded by the test suites."
  :license "MIT"
  :depends-on ("cl-llm/rag/vivace")
  :serial t
  :components ((:module "bench"
                :serial t
                :components ((:file "packages")
                             (:file "corpus")
                             (:file "attribution")))))
