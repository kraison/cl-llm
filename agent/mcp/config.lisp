;;;; agent/mcp/config.lisp -- the environment to a scope on one clock,
;;;; and the bounded close.  Spec SS4, SS6; recon C2, C11.

(in-package #:cl-llm.agent.mcp)

(defun env (name &optional default)
  "The environment variable NAME, or DEFAULT when unset or empty."
  (let ((v (uiop:getenv name)))
    (if (and v (plusp (length v))) v default)))

(defun %dir (string)
  (namestring (uiop:ensure-directory-pathname string)))

(defun parse-scope (spec)
  "SPEC \"name=dir,name=dir\" -> ((keyword . dir) ...) in the given
order -- trust order, most trusted first (SS4).  Dirs get a trailing
slash.  Signals on an entry without a name or a dir."
  (loop for entry in (uiop:split-string spec :separator ",")
        for trimmed = (string-trim " " entry)
        unless (zerop (length trimmed))
          collect (let ((at (position #\= trimmed)))
                    (unless (and at (plusp at) (< (1+ at) (length trimmed)))
                      (error "malformed scope entry ~s; want name=dir"
                             trimmed))
                    (cons (intern (string-upcase (subseq trimmed 0 at))
                                  :keyword)
                          (%dir (subseq trimmed (1+ at)))))))

(defun declare-store-schemas (names)
  "DEFINE-MEMORY-STORE for each of NAMES.  The macro takes an
unevaluated name, so this is an EVAL per name; redeclaring a declared
name is the engine's idempotent case (vivace-graph#196; recon C11)."
  (dolist (name names names)
    (eval `(mem:define-memory-store ,name))))

(defun %open-store (name dir clock pool if-not-closed gc-heap-p)
  ;; The memory image's own rule: open when the schema file exists.
  ;; IF-NOT-CLOSED and GC-HEAP-P go to the open alone
  ;; (vivace-graph#518, #510).
  (if (probe-file (concatenate 'string dir "schema.dat"))
      (gdb:open-graph name dir :buffer-pool-size pool :system-clock clock
                               :if-not-closed if-not-closed
                               :gc-heap-p gc-heap-p)
      (gdb:make-graph name dir :buffer-pool-size pool :system-clock clock)))

(defun open-scope (&key spec write clock-dir system-dir (buffer-pool 2000)
                        (if-not-closed :error) (gc-heap-p :recovery))
  "Open the clock at CLOCK-DIR, then every store of SPEC (PARSE-SCOPE's
list) attached to it, under SYSTEM-DIR.  => (values STORES WRITE-STORE
CLOCK).  WRITE names the write store (a string, case-insensitive),
default the last entry.  STORE-NOT-CLOSED-CLEANLY-ERROR and
SYSTEM-CLOCK-IN-USE propagate for the caller to report (SS7); the
process exits on them, which releases the clock's lock.  With
IF-NOT-CLOSED :RECOVER a store left with its marker is opened and
recovered instead (vivace-graph#518).  That is sound only when every
store of the scope is opened by no process that has not taken this
clock first: the clock's lock is then the proof that no live process
holds them.  GC-HEAP-P is the engine's: :RECOVERY, its default,
collects a store's on-disk heap on an open that replays transactions,
which walks every node; NIL never does, so a recovery costs an open
and the space a crash leaked waits for an open with T.  Any failure
here -- including an unmatched WRITE, discovered only after every
store is already open -- closes whatever opened via CLOSE-SCOPE before
re-signalling, so a partial open never leaks a store into the image's
global id registry (GDB:STORE-ID-COLLISION-ERROR)."
  ;; Global and not restored: in CI's single image the memory and agent
  ;; suites run before this one, and nothing after reads the old value.
  (setf gdb:*system-directory* (%dir system-dir))
  (declare-store-schemas (mapcar #'car spec))
  ;; A store that holds a link does not open without its class (#110).
  (mem:restore-link-relations)
  (let (clock stores ok)
    (unwind-protect
         (progn
           (setf clock (gdb:open-system-clock (%dir clock-dir)))
           (dolist (e spec)
             (push (%open-store (car e) (cdr e) clock buffer-pool
                                if-not-closed gc-heap-p)
                   stores))
           (setf stores (nreverse stores))
           (let ((write-store
                   (if write
                       (or (find write stores :key #'gdb:graph-name
                                              :test #'string-equal)
                           (error "write store ~a is not in the scope"
                                  write))
                       (car (last stores)))))
             (setf ok t)
             (values stores write-store clock)))
      (unless ok (close-scope stores clock)))))

(defun %close-note (control &rest args)
  "One line to stderr about a close that failed, itself guarded: this
runs in a cleanup form and must not signal."
  (ignore-errors
   (format *error-output* "~&memory scope: ~?~%" control args)
   (finish-output *error-output*)))

(defun close-scope (stores clock)
  "Close every store, each with *GRAPH* bound to it and without the
snapshot -- unbounded work before the .dirty marker clears (recon C2)
-- then the clock.  Never signals; a failure is reported and the next
store still closes.  Reported rather than swallowed because a parked
.dirty marker with no diagnostics is what an IGNORE-ERRORS here
costs (#78 I2)."
  (dolist (g stores)
    (handler-case (let ((gdb:*graph* g))
                    (gdb:close-graph g :snapshot-p nil))
      (serious-condition (c)
        (%close-note "close-graph ~a failed: ~a" (gdb:graph-name g) c))))
  (when clock
    (handler-case (gdb:close-system-clock clock)
      (serious-condition (c)
        (%close-note "close-system-clock failed: ~a" c))))
  nil)

;;;; The semantic endpoint index's embedder (#78 SS5)
;;;;
;;;; The LLM layer's defaults (LLM:*TIMEOUT* 60, LLM:*RETRIES* 3) suit
;;;; a completion someone is waiting on.  Here they would stall the MCP
;;;; handshake for minutes on an unreachable endpoint, and hold SIGTERM
;;;; inside the worker's join on a hung one, so both round trips are
;;;; bounded and neither retries: the indexer's doubling backoff is the
;;;; retry policy (SS4.3).

(defun %embed-floor (string)
  "STRING as the cosine floor: read with *READ-EVAL* NIL, so a value
from the environment cannot evaluate, under WITH-STANDARD-IO-SYNTAX,
which makes \"0.42\" a single-float, and in the KEYWORD package, so a
word interns nothing anywhere else.  The read must consume the whole
trimmed string -- \"0.42 rm -rf\" is a typo, not a floor.  => the real;
signals naming the offending text otherwise."
  (let ((text (string-trim '(#\Space #\Tab #\Newline #\Return) string))
        (value nil)
        (end -1))
    (handler-case
        (with-standard-io-syntax
          (let ((*read-eval* nil) (*package* (find-package :keyword)))
            (multiple-value-setq (value end) (read-from-string text))))
      (error () (setf value nil end -1)))
    (unless (and (realp value) (= end (length text)))
      (error "CL_LLM_MEMORY_EMBED_FLOOR must be a real in [0, 1], not ~s"
             string))
    value))

(defun %bounded-embed (fn)
  "FN under the index's worker bound: 30 s, no retry (see above).  The
binding lives in the closure, not at the call site, because the worker
runs in its own thread and BT:*DEFAULT-SPECIAL-BINDINGS* is NIL -- a
binding made where the worker was started reaches nothing."
  (lambda (text)
    (let ((llm:*timeout* 30) (llm:*retries* 0))
      (funcall fn text))))

(defun embedder-from-env ()
  "The semantic index's embedder from CL_LLM_MEMORY_EMBED_URL / _MODEL /
_KEY / _FLOOR (#78 SS5), or NIL when the URL is empty -- the feature is
then inert.  A URL without a model or a floor is an error, as is a floor
outside [0, 1] (MAKE-ENDPOINT-EMBEDDER's own check).  Traps: nothing is
embedded here, so an endpoint nothing answers on is found only at
PROBE-EMBEDDING-DIMENSION; and an empty _KEY is not \"no credential\"
-- see EMBED-KEY-SOURCE."
  (let ((url (env "CL_LLM_MEMORY_EMBED_URL")))
    (when url
      (let ((model (env "CL_LLM_MEMORY_EMBED_MODEL"))
            (floor (env "CL_LLM_MEMORY_EMBED_FLOOR")))
        (unless model
          (error "CL_LLM_MEMORY_EMBED_MODEL is required with a URL"))
        (unless floor
          (error "CL_LLM_MEMORY_EMBED_FLOOR is required with a URL"))
        (let ((ee (agent:make-endpoint-embedder
                   (rag:make-openai-compatible-embedder
                    :base-url url :model model
                    :api-key (env "CL_LLM_MEMORY_EMBED_KEY"))
                   :floor (%embed-floor floor))))
          (setf (agent:endpoint-embedder-embed ee)
                (%bounded-embed (agent:endpoint-embedder-embed ee)))
          ee)))))

(defun probe-embedding-dimension (embedder)
  "EMBEDDER's vector dimension, from one embedding of \"probe\"; the
entry points reset the segment to it before anything can search (SS4.3
step 4).  Calls RAG:EMBED rather than ENDPOINT-EMBEDDER-EMBED so the
probe gets the short bound and not the worker's (see above).  Signals
whatever the HTTP layer signals."
  (let ((llm:*timeout* 5) (llm:*retries* 0))
    (length (rag:embed (agent:endpoint-embedder-embedder embedder)
                       "probe"))))

(defun prepare-endpoint-index (embedder stores note)
  "Make STORES ready for EMBEDDER: probe its dimension, reset each
store's segment to it and clear the vectors another model left, then
mark EMBEDDER ready; => T.  NOTE, a function of a format control and
arguments, gets one line per store changed.  Signals what the probe or
the engine signals, EMBEDDER left as it was.  Must run while nothing
searches: at start before the listener, or from the worker's PREPARE
while EMBEDDER is not ready and retrieve is therefore lexical -- a
cold start recovers that way without a restart (#80 item 3)."
  (let ((d (probe-embedding-dimension embedder))
        (model (agent:endpoint-embedder-model embedder)))
    (dolist (g stores)
      (when (mem:reset-endpoint-segment g d)
        (funcall note "semantic index: segment reset to dimension ~d ~
                       (~a)" d (mem:store-name g)))
      ;; Another model's vectors would crowd the top-k until the sweep
      ;; reached them (#80 item 2).
      (let ((n (mem:clear-foreign-endpoint-vectors g model)))
        (when (plusp n)
          (funcall note "semantic index: cleared ~d vector~:p of ~
                         another model (~a)" n (mem:store-name g)))))
    (setf (agent:endpoint-embedder-ready embedder) t)))

(defun probe-retry-p (condition)
  "T when CONDITION, signalled by the probe, is one a later attempt
can recover from: transport (an LLM-HTTP-ERROR with no status --
connection refused, no such host, a dropped socket), a timeout, a
STREAM-ERROR, a rate limit, a 408 or a 5xx.  NIL for the rest: an auth
error or any other 4xx is a misconfiguration no retry fixes, and an
engine error is not the embedder's (#80 review)."
  (typecase condition
    (c:llm-timeout-error t)
    (c:llm-rate-limit-error t)
    (c:llm-auth-error nil)
    (c:llm-http-error
     (let ((status (c:llm-error-status condition)))
       (or (null status) (= status 408) (>= status 500))))
    (stream-error t)
    (t nil)))

(defun retry-endpoint-index (embedder stores note)
  "PREPARE-ENDPOINT-INDEX as the worker's PREPARE; => T when ready.  A
failure the probe can recover from (PROBE-RETRY-P) propagates, so the
worker retries on its backoff; any other ends the retries at once with
a MEM:ENDPOINT-INDEX-OFF naming INDEX-OFF-REASON's line (#80 review)."
  (handler-case (prepare-endpoint-index embedder stores note)
    (error (c)
      (if (probe-retry-p c)
          (error c)
          (error 'mem:endpoint-index-off :reason (index-off-reason c))))))

(defun embed-key-source ()
  "Which credential the index's embedder will send, for the start line:
\"env CL_LLM_MEMORY_EMBED_KEY\", \"OPENAI_API_KEY fallback\", or
\"none\".  Trap: RAG falls back to OPENAI_API_KEY when the variable is
empty (rag/embed.lisp:91), so a CL_LLM_MEMORY_EMBED_URL on a host you
do not control is handed that token."
  (cond ((env "CL_LLM_MEMORY_EMBED_KEY") "env CL_LLM_MEMORY_EMBED_KEY")
        ((env "OPENAI_API_KEY") "OPENAI_API_KEY fallback")
        (t "none")))

(defun index-off-reason (condition)
  "CONDITION as the reason the semantic index is off, for one stderr
line: an embedder failure prints itself, anything else is named as the
engine's -- a store the segment reset cannot touch is not an outage,
and the two want different fixes."
  (if (typep condition 'c:llm-error)
      (princ-to-string condition)
      (format nil "engine error while resetting: ~a" condition)))
