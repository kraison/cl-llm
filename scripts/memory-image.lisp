;;;; One long-lived image holding one cl-llm memory store, served over
;;;; SWANK on loopback so cl-mcp-server's remote-* tools can run Lisp
;;;; and Prolog against it.  Run through scripts/run-memory.sh; the
;;;; how-to, including the cl-mcp-server side, is docs/agent-memory.md
;;;; "Running a memory image".  graph-db stores are single-process:
;;;; nothing else may hold the store while this runs.
;;;;
;;;; Configuration is the environment (defaults in run-memory.sh):
;;;;   CL_LLM_MEMORY_STORE        store directory
;;;;   CL_LLM_MEMORY_SYSTEM       graph-db system directory
;;;;   CL_LLM_MEMORY_GRAPH        graph name, read as a keyword
;;;;   CL_LLM_MEMORY_SWANK_PORT   SWANK port, loopback only
;;;;   CL_LLM_MEMORY_PRODUCER     producer for decisions written here
;;;;   CL_LLM_MEMORY_BUFFER_POOL  graph-db buffer-pool pages
;;;;   CL_LLM_MEMORY_CLOCK        system-clock directory
;;;;   CL_LLM_MEMORY_MCP_PORT     MCP listener port; empty turns it off
;;;;   CL_LLM_MEMORY_MCP_BIND     MCP listener address
;;;;   CL_LLM_MEMORY_PRINCIPALS   principals file for the hello
;;;;   CL_LLM_MEMORY_IDENTITY     identity provider: secret or tailscale
;;;;   CL_LLM_MEMORY_QUERY_TOOL   1 adds the guarded Prolog tool
;;;;   CL_LLM_MEMORY_K            retrieval cap for MCP connections
;;;;   CL_LLM_MEMORY_MAX_ROWS     row cap for MCP connections
;;;;   CL_LLM_MEMORY_EMBED_URL    semantic index: OpenAI-compatible
;;;;                              embeddings base URL; empty is off
;;;;   CL_LLM_MEMORY_EMBED_MODEL  its model, required with a URL
;;;;   CL_LLM_MEMORY_EMBED_KEY    its API key, when it needs one
;;;;   CL_LLM_MEMORY_EMBED_FLOOR  cosine floor, required with a URL
;;;;   CL_LLM_ASDF_REGISTRY       colon-separated trees ahead of
;;;;                              Quicklisp's search; the banner names
;;;;                              the graph-db it resolved (#72)

(require :asdf)
;; Before the quickload, so the engine is the one asked for (#72).
(load (merge-pathnames "registry.lisp" *load-truename*))
(ql:quickload '(:cl-llm/agent/mcp :swank) :silent t)
;; Loaded only when asked for: the query tool pulls in graph-db/query
;; (#44), which nothing else in the image needs.
(when (equal (sb-ext:posix-getenv "CL_LLM_MEMORY_QUERY_TOOL") "1")
  (ql:quickload :cl-llm/agent/prolog :silent t))

(defpackage #:cl-llm.memory-image
  (:use #:cl)
  (:local-nicknames (#:mem #:cl-llm.memory)
                    (#:gdb #:graph-db)
                    (#:st #:graph-db.spacetime)
                    (#:agent #:cl-llm.agent)
                    (#:mcp #:cl-llm.agent.mcp))
  (:export #:*graph* #:*producer* #:start #:stop))

(in-package #:cl-llm.memory-image)

(defvar *graph* nil "The open store; also bound as GDB:*GRAPH*.")
(defvar *producer* nil "Producer string for decisions written here.")
(defvar *clock* nil
  "The image's system clock.  A property of the image, not of the store
on disk: a store reopened without it silently resumes its own counter
(S6b recon C1), so every open here passes it.")
(defvar *listener* nil
  "The MCP listener, or NIL when CL_LLM_MEMORY_MCP_PORT is empty.")
(defvar *embedder* nil
  "The semantic index's embedder, or NIL when the index is off for this
run -- unconfigured, misconfigured, or the probe failed (#78 SS5).")
(defvar *indexer* nil
  "The endpoint indexer worker; NIL whenever *EMBEDDER* is.")
(defvar *exiting* nil
  "T once a stop has begun, by STOP or by the SIGTERM handler, which
then does nothing more (#84).")

(defun %env (name &optional default)
  (let ((v (sb-ext:posix-getenv name)))
    (if (and v (plusp (length v))) v default)))

(defun %home (relative)
  (namestring (merge-pathnames relative (user-homedir-pathname))))

(defun %dir (s)
  (if (char= (char s (1- (length s))) #\/) s (concatenate 'string s "/")))

(defun %note (control &rest args)
  "One line to stderr, guarded: a broken stream must not cost the image
its start."
  (ignore-errors
   (format *error-output* "~&memory image: ~?~%" control args)
   (finish-output *error-output*)))

(defun start ()
  "Open the store (make it when absent), bind it as the current graph,
reset the semantic index's vector segment, start SWANK, then the MCP
listener unless CL_LLM_MEMORY_MCP_PORT is empty, then the endpoint
indexer; return the graph.  A listener that will not start is reported
and skipped, and so is an embedder that will not answer (the banner
reads \"mcp off\" / \"index off\"); the store's own refusals are not:
it lets GDB:STORE-NOT-CLOSED-CLEANLY-ERROR through rather than open a
store another image left dirty."
  (let* ((store (%dir (%env "CL_LLM_MEMORY_STORE"
                            (%home ".cl-llm-memory/working/"))))
         (system (%dir (%env "CL_LLM_MEMORY_SYSTEM"
                             (%home ".cl-llm-memory/system/"))))
         (clock-dir (%dir (%env "CL_LLM_MEMORY_CLOCK"
                                (%home ".cl-llm-memory/clock/"))))
         (name (intern (string-upcase
                        (%env "CL_LLM_MEMORY_GRAPH" "cl-llm-memory"))
                       :keyword))
         (port (parse-integer (%env "CL_LLM_MEMORY_SWANK_PORT" "4008")))
         (pool (parse-integer (%env "CL_LLM_MEMORY_BUFFER_POOL" "2000"))))
    (setf *producer*
          (%env "CL_LLM_MEMORY_PRODUCER"
                (format nil "claude-code/~(~A~)" (machine-instance))))
    (setf gdb:*system-directory* system)
    ;; A store that holds a link does not open without its class (#110).
    (cl-llm.memory:restore-link-relations)
    (setf *clock* (gdb:open-system-clock clock-dir))
    (setf *graph*
          (if (probe-file (concatenate 'string store "schema.dat"))
              (gdb:open-graph name store :buffer-pool-size pool
                              :system-clock *clock*)
              (gdb:make-graph name store :buffer-pool-size pool
                              :system-clock *clock*)))
    (setf gdb:*graph* *graph*)
    ;; Before the listener and the worker when the probe answers: the
    ;; dimension is known only from an embedding (#78 SS4.3 step 4).
    ;; Guarded like the listener below -- a misconfigured embedder
    ;; costs this run its index, never the image's store or its REPL.
    (handler-case
        (let ((ee (mcp:embedder-from-env)))
          (when ee
            (handler-case
                (mcp:prepare-endpoint-index ee (list *graph*) #'%note)
              ;; An embedder that does not answer is a cold start as
              ;; often as an outage: the index is off, lexical, until
              ;; the worker's retry of the probe succeeds (#80 item 3)
              ;; -- for what can recover (transport, a timeout, a
              ;; 5xx).  An auth error or another 4xx is a
              ;; misconfiguration and an engine error is not the
              ;; embedder's: those fall through to OFF, now.
              (error (c)
                (unless (mcp:probe-retry-p c) (error c))
                (setf (agent:endpoint-embedder-ready ee) nil)
                (%note "semantic index: probe failed: ~a; lexical ~
until the worker's retry succeeds" c)))
            (setf *embedder* ee)))
      (error (c)
        (%note "semantic index off: ~a" (mcp:index-off-reason c))
        (setf *embedder* nil)))
    ;; Raw, not %ENV: empty means off, only unset defaults (#75).
    (let ((mcp-port (or (sb-ext:posix-getenv "CL_LLM_MEMORY_MCP_PORT")
                        "4009"))
          (mcp-bind (%env "CL_LLM_MEMORY_MCP_BIND" "127.0.0.1")))
      (swank:create-server :port port :dont-close t :interface "127.0.0.1")
      ;; SWANK first, and the listener guarded: a taken port, a bad
      ;; bind, an unparsable port or cap, or a malformed principals file
      ;; must cost the image its listener, not its REPL (the banner then
      ;; reads "mcp off").
      (when (plusp (length mcp-port))
        (handler-case
            (setf *listener*
                  (mcp:start-listener
                   :bind mcp-bind
                   :port (parse-integer mcp-port)
                   :stores (list *graph*) :write-store *graph*
                   :provider (intern
                              (string-upcase
                               (%env "CL_LLM_MEMORY_IDENTITY" "secret"))
                              :keyword)
                   :principals-path
                   (%env "CL_LLM_MEMORY_PRINCIPALS"
                         (%home ".cl-llm-memory/principals.sexp"))
                   :default-producer *producer*
                   :query-tool (equal (%env "CL_LLM_MEMORY_QUERY_TOOL")
                                      "1")
                   ;; The connection's caps are the image's (#58).
                   :k (parse-integer (%env "CL_LLM_MEMORY_K" "5"))
                   :max-rows (parse-integer
                              (%env "CL_LLM_MEMORY_MAX_ROWS" "50"))
                   :embedder *embedder*))
          (error (c)
            (%note "mcp listener disabled: ~a" (type-of c))
            (setf *listener* nil))))
      ;; One worker per image, logging to this call's *ERROR-OUTPUT*
      ;; (stderr here) -- a new thread sees only the global stream.
      (when *embedder*
        (setf *indexer*
              (mem:start-endpoint-indexer
               (list *graph*)
               :embed (agent:endpoint-embedder-embed *embedder*)
               :model (agent:endpoint-embedder-model *embedder*)
               ;; Only after a failed probe: the worker retries it
               ;; before its sweep, bounded (#80 item 3).
               :prepare (let ((ee *embedder*) (g *graph*))
                          (unless (agent:endpoint-embedder-ready ee)
                            (lambda ()
                              (mcp:retry-endpoint-index
                               ee (list g) #'%note)))))))
      ;; graph-db's source directory: a mismatched engine shows here,
      ;; not at the first missing symbol (#72).
      (format t "~&memory image: ~(~S~) at ~A as ~A; clock ~A; ~
swank 127.0.0.1:~D; ~A; ~A; graph-db ~A~%"
              name store *producer* clock-dir port
              (if *listener*
                  (format nil "mcp ~A:~A" mcp-bind
                          (mcp:listener-port *listener*))
                  "mcp off")
              (if *embedder*
                  (format nil "index ~A floor ~A (key: ~A)~:[, probe ~
pending~;~]"
                          (agent:endpoint-embedder-model *embedder*)
                          (agent:endpoint-embedder-floor *embedder*)
                          (mcp:embed-key-source)
                          (agent:endpoint-embedder-ready *embedder*))
                  "index off")
              (asdf:system-source-directory
               (asdf:find-system :graph-db))))
    (finish-output)
    *graph*))

(defun stop ()
  "Stop the indexer, then the listener, then close the store without a
snapshot (unbounded work before the .dirty marker clears; a backup is a
separate operation), then the clock; never signals, but a close that
fails says so on stderr.  The worker writes to the store, so it is
joined first -- under a bound, so a hung embedder cannot hold the exit.
The exit hook; a SIGTERM reaches it on the main thread through
%EXIT-FROM-THE-MAIN-THREAD (#84), so a stop from the shell or systemd
leaves no .dirty marker; one stderr line says it began, when there was
anything to stop, and from then on a SIGTERM is ignored (*EXITING*)."
  (setf *exiting* t)
  (when (or *indexer* *listener* *graph* *clock*)
    (%note "stopping"))
  (when *indexer*
    ;; The embedder's own bound (MCP:%BOUNDED-EMBED, 30 s) plus a
    ;; margin: past that the worker is abandoned rather than allowed to
    ;; hold SIGTERM until the supervisor's SIGKILL (#78 I2).
    (mem:stop-endpoint-indexer *indexer* :timeout 35)
    (setf *indexer* nil))
  (when *listener*
    (mcp:stop-listener *listener*)
    (setf *listener* nil))
  (when *graph*
    ;; Reported, not swallowed: the one parked .dirty marker had no
    ;; diagnostics because this was IGNORE-ERRORS.  %NOTE never signals.
    (handler-case (let ((gdb:*graph* *graph*))
                    (gdb:close-graph *graph* :snapshot-p nil))
      (serious-condition (c) (%note "close-graph failed: ~a" c)))
    (setf *graph* nil gdb:*graph* nil))
  (when *clock*
    (handler-case (gdb:close-system-clock *clock*)
      (serious-condition (c) (%note "close-system-clock failed: ~a" c)))
    (setf *clock* nil)))

;; Before START, not after: an unhandled failure inside START escapes
;; with the store already open, and the unhandled-condition quit under
;; --disable-debugger runs *EXIT-HOOKS*, so the hook clears the .dirty
;; marker.  The two handled refusals below open nothing and keep
;; :abort t, which skips the hooks.  The listener's own failures never
;; reach here: START reports and skips it.
(push #'stop sb-ext:*exit-hooks*)

(defun %exit-from-the-main-thread (signal info context)
  "The SIGTERM handler: EXIT on the main thread, whichever thread the
kernel delivered the signal to.  SBCL's own handler EXITs on the
receiving thread, whose unwind then runs *EXIT-HOOKS* -- so a SIGTERM
landing on the listener or the indexer ran STOP on the very thread it
joins (#84; the E5 measurement in docs/superpowers/notes/
2026-09-06-memory-mcp-engine-api-facts.md was single-threaded).
Interrupting the main thread makes every delivery the one measured:
its unwind runs the hook once, with every other thread still up.  A
main thread already gone falls back to exiting here.  Once a stop has
begun, by this handler or by STOP, a SIGTERM does nothing: a second
EXIT on the main thread is an abort to SBCL, and two signals a moment
apart -- systemd's, timeout(1)'s -- would cut CLOSE-GRAPH short and
leave the .dirty marker."
  (declare (ignore signal info context))
  ;; The old value: NIL means this signal begins the stop; anything
  ;; else, one is already under way.
  (unless (sb-ext:compare-and-swap (symbol-value '*exiting*) nil t)
    (let ((main (sb-thread:main-thread)))
      (if (eq main sb-thread:*current-thread*)
          (sb-ext:exit)
          (handler-case (sb-thread:interrupt-thread main #'sb-ext:exit)
            (sb-thread:interrupt-thread-error () (sb-ext:exit)))))))
;; With the hook, before START: the store is never open without both.
(sb-sys:enable-interrupt sb-unix:sigterm #'%exit-from-the-main-thread)

(handler-case (start)
  (gdb:store-not-closed-cleanly-error (c)
    (format *error-output* "~&memory image: ~A~%Another image may hold ~
the store.  If none does, delete its .dirty marker and start again.~%" c)
    (finish-output *error-output*)
    (sb-ext:exit :code 1 :abort t))
  (gdb:system-clock-in-use (c)
    (format *error-output* "~&memory image: ~A~%Another image holds the ~
clock at that location.  Stop it, or point CL_LLM_MEMORY_CLOCK ~
elsewhere.~%" c)
    (finish-output *error-output*)
    (sb-ext:exit :code 1 :abort t)))
(loop (sleep 86400))
