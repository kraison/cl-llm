;;;; memory/profile.lisp -- an endpoint's active profile: the text the
;;;; semantic index embeds, and the touch that clears its vector when a
;;;; write changes it (#78 SS2, SS4.2).

(in-package #:cl-llm.memory)

;; OUTDATED-BY is defined in recall.lisp, which loads after this file
;; (#82): a run-time call under :SERIAL T, quieted here.
(declaim (ftype function outdated-by))

(defparameter *profile-cap* 32
  "Belief lines a profile keeps, newest validity first (SS2.2).")

(defun %held-beliefs (graph namespace key)
  "Every belief on (NAMESPACE . KEY) in GRAPH that is not retracted and
whose validity is still open, newest validity first.  No leader
lookup: this is the cheap half of CURRENT-BELIEFS."
  (sort (remove-if-not #'%open-p
                       (st:claims-touching graph 'belief namespace key
                                           :role :either :current t))
        (lambda (a b) (local-time:timestamp> (%start-instant a)
                                             (%start-instant b)))))

(defun %role-ordered (claims namespace key)
  "CLAIMS with the endpoint's own beliefs as subject first, then as
object, each half keeping CLAIMS' order (SS2.2)."
  (flet ((subject-p (c)
           (and (eq namespace (st:claim-subject-namespace c))
                (string= key (st:claim-subject-key c)))))
    (append (remove-if-not #'subject-p claims)
            (remove-if #'subject-p claims))))

(defun current-beliefs (graph namespace key &key (cap *profile-cap*))
  "GRAPH's beliefs on (NAMESPACE . KEY) in either role that are
current in recall's sense -- not retracted, validity open, and not
outdated by a later belief another producer holds on the same subject
and relation (#82) -- at most CAP of them, the endpoint's own beliefs
as subject first and then as object, each newest validity first.
Trap: an absence is an instant and never open; and the outdated test
is one CLAIMS-TOUCHING per belief EXAMINED, so ordering and capping
come first and a capped profile pays for CAP of them, not for every
belief the endpoint has."
  (loop with kept = '()
        with n = 0
        for c in (%role-ordered (%held-beliefs graph namespace key)
                                namespace key)
        until (>= n cap)
        do (unless (outdated-by c graph)
             (push c kept)
             (incf n))
        finally (return (nreverse kept))))

(defun %endpoint-words (namespace key)
  (format nil "~(~a~) ~a" namespace (substitute #\Space #\- key)))

(defun %profile-line (claim)
  "CLAIM in RENDER-CLAIM's shape (the memory does not depend on
cl-llm/rag): ns:key relation [ns:key] (producer, standing, valid from
DATE)."
  (let* ((start (%start-instant claim))
         (date (local-time:format-timestring
                nil start :format '(:year "-" (:month 2) "-" (:day 2))))
         (object (and (typep claim 'belief-object)
                      (format nil " ~(~a~):~a"
                              (st:claim-object-namespace claim)
                              (st:claim-object-key claim)))))
    (format nil "~(~a~):~a ~a~a (~a, ~(~a~), valid from ~a)"
            (st:claim-subject-namespace claim) (st:claim-subject-key claim)
            (st:claim-relation claim) (or object "")
            (st:claim-producer claim) (st:claim-standing claim) date)))

(defun endpoint-profile (graph namespace key &key (cap *profile-cap*))
  "The profile text of (NAMESPACE . KEY) in GRAPH under the caller's
snapshot: the endpoint as words, then one line per current belief, the
subject role first, at most CAP lines.  NIL when nothing is current."
  (let ((claims (current-beliefs graph namespace key :cap cap)))
    (when claims
      (format nil "~a~%~{~a~^~%~}" (%endpoint-words namespace key)
              (mapcar #'%profile-line claims)))))

(defun %endpoint-vectors-of (graph namespace key)
  "Every live ENDPOINT-VECTOR of (NAMESPACE . KEY) in GRAPH.
INDEX-LOOKUP already excludes deleted nodes (graph-db index.lisp's
INDEX-LOOKUP filters on (NOT (DELETED-P NODE)) per id); no DEF-UNIQUE
(R-a) means this can be more than one vertex."
  (gdb:index-lookup graph 'endpoint-vector '(ev-namespace ev-key)
                    (list namespace key)))

(defun endpoint-vector-of (graph namespace key)
  "The first live ENDPOINT-VECTOR of (NAMESPACE . KEY) in GRAPH, or
NIL.  Trap: this reads committed state only (R-c) -- a caller that
looks this up and then creates inside one transaction can make a
duplicate the way TOUCH-ENDPOINTS could before its per-transaction
guard; any other look-up-then-create writer must guard itself the
same way."
  (first (%endpoint-vectors-of graph namespace key)))

(defun endpoint-vector-value (vertex)
  "VERTEX's embedding when it is a conforming vector, else NIL --
unbound and NIL both mean no vector (E2)."
  (let ((v (and (slot-boundp vertex 'embedding)
                (slot-value vertex 'embedding))))
    (and (typep v '(simple-array single-float (*))) v)))

(defun %any-current-belief-p (graph namespace key)
  "True as soon as one belief on (NAMESPACE . KEY) would be a profile
line: SOME, so the leader lookup stops at the first (#82)."
  (and (some (lambda (c) (and (%open-p c) (null (outdated-by c graph))))
             (st:claims-touching graph 'belief namespace key
                                 :role :either :current t))
       t))

(defun endpoint-dirty-p (graph namespace key &optional model)
  "True when the endpoint has a current belief and no vector, or a
vector from another MODEL (SS4.1).  Asks only whether ONE belief is
current, never how many."
  (and (%any-current-belief-p graph namespace key)
       (let ((ev (endpoint-vector-of graph namespace key)))
         (or (null ev)
             (null (endpoint-vector-value ev))
             (and model (string/= model (ev-model ev)))))
       t))

;; #-SBCL: a plain, unsynchronized table -- SBCL is this project's only
;; target (the cl-mcp REPL, CI, the memory image), so weak/synchronized
;; hash tables outside it are untested rather than deliberately absent.
(defvar *touched-in-transaction*
  (make-hash-table :test 'eq
                   #+sbcl :weakness #+sbcl :key
                   #+sbcl :synchronized #+sbcl t)
  "GDB:*TRANSACTION* -> set of (GRAPH . (NAMESPACE . KEY))
TOUCH-ENDPOINTS has already handled this commit, keyed on the store
too so touching two graphs in one transaction is not cross-skipped
(R-b).  INDEX-LOOKUP does not see a sibling write's own uncommitted
vertex, so two touches of one endpoint within one transaction would
otherwise both create a vertex -- harmless now (R-a) but wasteful,
and the guard also fixes %ASSERT-FROM-FILE's correction path, which
retracts then re-records the same endpoint in one transaction (#78
SS4.2).  SYNCHRONIZED because one thread per MCP connection can hold
concurrent transactions, so this GLOBAL table needs a lock even
though distinct transactions never share a key; WEAKNESS :KEY so
entries die with their transaction.")

(defun %already-touched-p (graph endpoint)
  (let ((set (and gdb:*transaction*
                  (gethash gdb:*transaction* *touched-in-transaction*))))
    (and set (gethash (cons graph endpoint) set))))

(defun %mark-touched (graph endpoint)
  (when gdb:*transaction*
    (let ((set (or (gethash gdb:*transaction* *touched-in-transaction*)
                   (setf (gethash gdb:*transaction* *touched-in-transaction*)
                         (make-hash-table :test 'equal)))))
      (setf (gethash (cons graph endpoint) set) t))))

(defun %vector-of-edges (vertex graph)
  "VERTEX's live VECTOR-OF edges in GRAPH (#111)."
  (remove-if #'gdb:deleted-p
             (gdb:outgoing-edges vertex :graph graph
                                 :edge-type 'vector-of)))

(defun endpoint-vector-node (vertex &key (graph (gdb::node-graph vertex)))
  "The node VERTEX's live VECTOR-OF edge ends at, or NIL: the thing
the vector describes, one hop from a search hit (#111).  NODE-GRAPH is
internal to the engine, as RESOLVE-NODE-GRAPH is."
  (let ((edge (first (%vector-of-edges vertex graph))))
    (and edge (gdb:lookup-vertex (gdb:to edge) :graph graph))))

;; Weak on the key: a closed store's lock dies with it.  #-SBCL as
;; *TOUCHED-IN-TRANSACTION* above -- SBCL is this project's only target.
(defvar *sweep-locks*
  (make-hash-table :test 'eq #+sbcl :weakness #+sbcl :key)
  "GRAPH -> its LINK-ENDPOINT-VECTORS lock, one per graph as the
engine's %SWEEP-LOCK: two calls must not both pass the write step's
re-check and write one edge twice (#111, kraison/vivace-graph#646).")

(defvar *sweep-locks-lock* (bt:make-lock "link-endpoint-vectors locks")
  "Guards *SWEEP-LOCKS*' get-or-make.")

(defun %sweep-lock (graph)
  "GRAPH's LINK-ENDPOINT-VECTORS lock, made on first use."
  (bt:with-lock-held (*sweep-locks-lock*)
    (or (gethash graph *sweep-locks*)
        (setf (gethash graph *sweep-locks*)
              (bt:make-lock "link-endpoint-vectors")))))

(defun %sweep-candidates (graph limit)
  "The (vector-id . node-id) pairs LINK-ENDPOINT-VECTORS may write in
GRAPH, under one read snapshot so only ids leave it, and whether the
scan stopped at a further linkable vector past LIMIT (#111).  A vector
whose endpoint ST:SOURCE-NODE finds no node for is not collected."
  (gdb:with-read-snapshot (graph)
    (let ((pairs '()) (n 0) (more nil))
      (block scan
        (gdb:map-vertices
         (lambda (ev)
           (unless (%vector-of-edges ev graph)
             (let ((node (st:source-node graph (ev-namespace ev)
                                        (ev-key ev))))
               (when node
                 (cond ((and limit (>= n limit))
                        (setf more t)
                        (return-from scan))
                       (t
                        (push (cons (gdb:id ev) (gdb:id node)) pairs)
                        (incf n)))))))
         graph :vertex-type 'endpoint-vector))
      (values (nreverse pairs) more))))

(defun link-endpoint-vectors (graph &key limit)
  "Give every live ENDPOINT-VECTOR of GRAPH that has no live VECTOR-OF
edge and whose endpoint ST:SOURCE-NODE finds an edge to its node, at
most LIMIT of them; => (values LINKED MORE-P).  The scan keeps
(vector-id . node-id) under a read snapshot and one short transaction
re-checks each pair and writes the edges -- the write transaction's
read set is bounded by LIMIT, not the store, so a concurrent belief
writer never conflicts with the scan and the engine's retry re-runs
only the write (LINK-CLAIM-ENDPOINTS' shape, kraison/vivace-graph#646).
A vector whose endpoint has no node -- a value endpoint, an
unregistered namespace, an ambiguous one -- is not collected, so a
caller looping until a call links nothing cannot stall on it; the scan
stops at the first linkable vector past LIMIT, and MORE-P is true only
then, when a further linkable vector exists (#111).  A per-graph lock
around both steps keeps two calls from both passing the re-check and
writing one edge twice.  Signals BELIEF-ARGUMENT-ERROR inside an open
transaction: call it between transactions.  For a vector made before
its thing's node, a namespace given a source later, and the migration."
  (when gdb:*transaction*
    (%arg-error :transaction gdb:*transaction*
                "call LINK-ENDPOINT-VECTORS between transactions"))
  (bt:with-lock-held ((%sweep-lock graph))
    (multiple-value-bind (pairs more)
        (%sweep-candidates graph limit)
      ;; Counted inside the body: the engine re-runs a body whose
      ;; commit failed validation (SS4.3 step 2).
      (values (if pairs
                  (gdb:with-transaction (:graph graph)
                    (let ((linked 0))
                      (dolist (pair pairs linked)
                        (let ((ev (gdb:lookup-vertex (car pair)
                                                     :graph graph))
                              (node (gdb:lookup-vertex (cdr pair)
                                                       :graph graph)))
                          (when (and ev node
                                     (not (gdb:deleted-p ev))
                                     (not (gdb:deleted-p node))
                                     (null (%vector-of-edges ev graph)))
                            (make-vector-of :graph graph :from ev
                                            :to node)
                            (incf linked))))))
                  0)
              more))))

(defun touch-endpoints (graph endpoints)
  "Clear the vector of every live ENDPOINT-VECTOR of every (NAMESPACE
. KEY) in ENDPOINTS, creating one when none exists; each endpoint
handled once per transaction per GRAPH.  A new vector gets its
VECTOR-OF edge to its thing's node, when ST:SOURCE-NODE finds one; a
value endpoint, an ambiguous one or no node writes none and the write
goes on (#111).  A vector it only clears keeps its node id and so its
edge; one without an edge is left for LINK-ENDPOINT-VECTORS, since a
probe here would cost every belief write.  Every live vertex is COPY'd
and SAVE'd even when it already holds no vector: GDB:SAVE records a
TX-UPDATE unconditionally, and that write set entry is the only thing
a concurrent drain's commit validates against.  Without it a
create-only writer -- a first belief, no supersession, whose own
claims are all creates -- is invisible to the drain's validation and
leaves a stale vector nothing re-embeds (#78 SS4.3 step 2).  A
never-indexed endpoint touched from two transactions can end up with
more than one live vertex -- benign (R-a): every live one found here
is cleared, not just the first.  Must run inside the caller's
transaction (SS4.2).  Never embeds."
  (dolist (ep (remove-duplicates endpoints :test #'equal))
    (unless (%already-touched-p graph ep)
      (%mark-touched graph ep)
      (let ((evs (%endpoint-vectors-of graph (car ep) (cdr ep))))
        (if evs
            (dolist (ev evs)
              (let ((c (gdb:copy ev)))
                (setf (embedding c) nil (ev-model c) "")
                (gdb:save c)))
            (let ((ev (make-endpoint-vector :graph graph
                                            :ev-namespace (car ep)
                                            :ev-key (cdr ep)
                                            :ev-model "")))
              (let ((node (st:source-node graph (car ep) (cdr ep))))
                (when node
                  (make-vector-of :graph graph :from ev :to node)))))))))
