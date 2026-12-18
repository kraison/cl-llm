;;;; memory/migrate.lisp -- the store's two migration steps (#112).
;;;; A store written before #111 holds a banner's note and link in its
;;;; BN-NOTE and BN-LINK entries, and one written before #111 may hold
;;;; endpoint vectors with no VECTOR-OF edge.  These steps move each
;;;; (the engine's store migration, design 4.1 and 4.4).

(in-package #:cl-llm.memory)

(defun %stored-banner-entry-p (node)
  "True when NODE holds a stored BN-NOTE or BN-LINK entry: the slots
a store written before #112 carries (#112)."
  ;; A node's data loads lazily; reading a slot loads its entries (#112).
  (bn-key node)
  (some (lambda (entry)
          (and (consp entry)
               (member (symbol-name (car entry)) '("BN-NOTE" "BN-LINK")
                       :test #'string=)))
        (gdb:data node)))

(defun %stored-banner-ids (graph limit)
  "The ids of GRAPH's live MEMORY-BANNER nodes that hold a stored
BN-NOTE or BN-LINK entry, at most LIMIT of them, and whether a further
one exists past LIMIT (#112)."
  (let ((ids '()) (more nil)
        (gdb:*graph* graph))
    (gdb:with-read-snapshot (graph)
      (block scan
        (gdb:map-vertices
         (lambda (node)
           (when (%stored-banner-entry-p node)
             (if (and limit (>= (length ids) limit))
                 (progn (setf more t) (return-from scan))
                 (push (gdb:id node) ids))))
         graph :vertex-type 'memory-banner)))
    (values (nreverse ids) more)))

(defun banner-links-pending-p (graph)
  "True when GRAPH holds a banner whose stored BN-NOTE or BN-LINK
entry remains (#112).  A graph with no MEMORY-BANNER type is not
pending."
  (and (gdb:lookup-node-type-by-name 'memory-banner :vertex
                                     :graph graph)
       (multiple-value-bind (ids more)
           (%stored-banner-ids graph 1)
         (declare (ignore more))
         (and ids t))))

(defun %banner-links-to (graph node)
  "Move NODE's stored link to a LINKS-TO belief: NAME from the text's
first [[...]], with the producer and kind of NODE's current, open
ANNOTATES belief and NODE's own validity extent.  No current ANNOTATES
means no belief.  Returns 1 when a LINKS-TO was written, else 0 (#112;
the plan's calls: the text over the stored BN-LINK)."
  (let ((link (%first-link (bn-text node)))
        (ann (find-if (lambda (c) (and (typep c 'belief-object)
                                       (%open-p c)))
                      (st:claims-touching
                       graph 'belief :banner (bn-key node)
                       :role :subject :relation "annotates" :current t))))
    (if (and link ann)
        (progn
          (%assert-from-file graph (cons :banner (bn-key node)) "links-to"
                             (cons :memory-note link)
                             :producer (st:claim-producer ann)
                             :method (bn-kind node)
                             :extent (memory-banner-validity-extent node))
          1)
        0)))

(defun %move-one-banner (graph id)
  "Move banner ID's stored link, then drop its stored BN-NOTE and
BN-LINK entries; => 1 when a LINKS-TO was written, else 0, and a
second value true when the banner was moved.  Re-reads the node
inside the caller's transaction; a node already gone or without
entries counts 0 (#112)."
  (let ((node (gdb:lookup-vertex id :graph graph)))
    (if (and node (not (gdb:deleted-p node))
             (%stored-banner-entry-p node))
        (let ((written (%banner-links-to graph node)))
          (gdb:drop-stored-slots node '(bn-note bn-link) :graph graph)
          (values written t))
        (values 0 nil))))

(defun move-banner-links (graph &key (limit 500))
  "Move every banner of GRAPH that holds a stored BN-NOTE or BN-LINK
entry, LIMIT a transaction: write the LINKS-TO the banner's text names
and drop both entries.  All batches in this one call, as the engine's
own step does.  Signals an error when a drop leaves its entries, so
the open fails instead of spinning or recording the step done (#112).
=> (values t (list :banners N :links M))."
  (let ((banners 0) (links 0) (last-ids nil))
    (loop
      (multiple-value-bind (ids more)
          (%stored-banner-ids graph limit)
        (when (null ids) (return))
        (when (equalp ids last-ids)
          (%banners-kept-entries ids))
        (setf last-ids ids)
        ;; Counted in the body, summed after it: the engine re-runs a
        ;; body whose commit failed validation (as LINK-ENDPOINT-VECTORS).
        (destructuring-bind (moved . written)
            (gdb:with-transaction (:graph graph)
              (let ((moved 0) (written 0))
                (dolist (id ids (cons moved written))
                  (multiple-value-bind (w moved-p)
                      (%move-one-banner graph id)
                    (incf written w)
                    (when moved-p (incf moved))))))
          (incf banners moved)
          (incf links written))
        (unless more (return))))
    (let ((left (%stored-banner-ids graph limit)))
      (when left (%banners-kept-entries left)))
    (values t (list :banners banners :links links))))

(defun %banners-kept-entries (ids)
  "Signal that the banners IDS still hold a stored entry after their
drop (#112)."
  (error "cl-llm.memory/banner-links: ~d banner~:p still hold BN-NOTE ~
or BN-LINK after the drop, first ~a"
         (length ids) (first ids)))

(defun endpoint-vectors-pending-p (graph)
  "True when GRAPH holds a live endpoint vector that has no VECTOR-OF
edge and whose endpoint has a node (#112).  A graph with no
ENDPOINT-VECTOR type is not pending."
  (and (gdb:lookup-node-type-by-name 'endpoint-vector :vertex
                                     :graph graph)
       (multiple-value-bind (pairs more)
           (%sweep-candidates graph 1)
         (declare (ignore more))
         (and pairs t))))

(defun link-all-endpoint-vectors (graph &key (limit 500))
  "Link every vector of GRAPH LINK-ENDPOINT-VECTORS can, LIMIT a call,
until a call links none or reports no more.  => (values T (list
:vectors N)) (#112)."
  (let ((total 0))
    (loop
      (multiple-value-bind (linked more)
          (link-endpoint-vectors graph :limit limit)
        (incf total linked)
        (when (or (zerop linked) (not more))
          (return))))
    (values t (list :vectors total))))

;; #112: the banner step first, after the engine's link claims, so this
;; library writes into a store already in the engine's forms.
(gdb:def-store-migration "cl-llm.memory/banner-links"
    :phase :before-serving
    :after '("graph-db.spacetime/link-claims")
  :pending-p #'banner-links-pending-p
  :run #'move-banner-links)

;; #112: the vectors after serving, on their own thread (docs/agent-memory.md).
(gdb:def-store-migration "cl-llm.memory/endpoint-vectors"
    :phase :after-serving
  :pending-p #'endpoint-vectors-pending-p
  :run #'link-all-endpoint-vectors)
