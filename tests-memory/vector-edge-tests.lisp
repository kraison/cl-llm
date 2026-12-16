;;;; tests-memory/vector-edge-tests.lisp -- an endpoint vector's
;;;; VECTOR-OF edge to the node of the thing it describes (#111; the
;;;; design's "The endpoint vector").

(in-package #:cl-llm.memory/tests)
(in-suite :cl-llm-memory)

;; A kind of thing: a source, so a (:VE-THING . KEY) endpoint has a
;; node.  VE-THING-TWIN is a second source class in the same
;; namespace, for an ambiguous lookup.  Declared for both store names
;; the suite opens.
(macrolet ((ve-thing-source (graph-name)
             `(progn
                (st:def-source ve-thing ,graph-name
                    ((ve-thing-key :initarg :ve-thing-key))
                  :identity     (:namespace :ve-thing :key-slot ve-thing-key)
                  :space        :none
                  :time         :none
                  :attribution  :none
                  :sensitivity  (:class :public)
                  :registration :none
                  :indexed-text :none)
                (st:def-source ve-thing-twin ,graph-name
                    ((ve-twin-key :initarg :ve-twin-key))
                  :identity     (:namespace :ve-thing :key-slot ve-twin-key)
                  :space        :none
                  :time         :none
                  :attribution  :none
                  :sensitivity  (:class :public)
                  :registration :none
                  :indexed-text :none))))
  (ve-thing-source :memory-private)
  (ve-thing-source :cl-llm-memory))

(defun ve-make-thing (g key)
  "The VE-THING of KEY in G, made in its own transaction."
  (gdb:with-transaction (:graph g)
    (make-ve-thing :graph g :ve-thing-key key)))

(defun ve-thing-node (g key)
  "The first VE-THING of KEY in G, or NIL."
  (first (gdb:index-lookup g 've-thing '(ve-thing-key) key)))

(defun ve-ensure-endpoint (g namespace key)
  "An *ENSURE-ENDPOINT* for these tests: the VE-THING of KEY, made
when there is none; NIL for any other namespace."
  (when (eq namespace :ve-thing)
    (or (ve-thing-node g key)
        (make-ve-thing :graph g :ve-thing-key key))))

(defun ve-say (g subject object &optional (start "2026-01-01T00:00:00Z"))
  "A belief from SUBJECT under \"is\" with OBJECT, in one transaction."
  (gdb:with-transaction (:graph g)
    (mem:record-belief g subject "is" object :producer +p+
                       :standing :observed
                       :extent (%open-from (%ts start)))))

(defun ve-edges (g ev)
  "EV's live VECTOR-OF edges in G."
  (remove-if #'gdb:deleted-p
             (gdb:outgoing-edges ev :graph g :edge-type 'mem:vector-of)))

(test ve-a-new-vector-has-its-thing
  "A belief on a thing with a node: its new vector has one VECTOR-OF
edge, and ENDPOINT-VECTOR-NODE reads the node back."
  (with-memory-graph (g)
    (let ((node (ve-make-thing g "x")))
      (ve-say g '(:ve-thing . "x") '(:value . "1"))
      (let ((ev (mem:endpoint-vector-of g :ve-thing "x")))
        (is (= 1 (length (ve-edges g ev))))
        (is (equalp (gdb:id node) (gdb:id (mem:endpoint-vector-node ev)))
            "the edge ends at the thing's node")))))

(test ve-a-value-endpoint-has-none
  "A value endpoint -- a namespace with no source -- has no node, so
no edge; and the write goes on."
  (with-memory-graph (g)
    (ve-say g '(:repo . "cl-llm") '(:verdict . "green"))
    (dolist (ep '((:repo . "cl-llm") (:verdict . "green")))
      (let ((ev (mem:endpoint-vector-of g (car ep) (cdr ep))))
        (is-true ev)
        (is (null (mem:endpoint-vector-node ev)))
        (is (null (ve-edges g ev)))))))

(test ve-the-node-made-in-the-same-transaction
  "The maker runs first, so the node is there when TOUCH-ENDPOINTS
writes the edge: no sweep needed."
  (with-memory-graph (g)
    (let ((mem:*ensure-endpoint* #'ve-ensure-endpoint))
      (ve-say g '(:ve-thing . "p") '(:value . "1")))
    (let ((ev (mem:endpoint-vector-of g :ve-thing "p")))
      (is-true (mem:endpoint-vector-node ev))
      (is (equalp (gdb:id (ve-thing-node g "p"))
                  (gdb:id (mem:endpoint-vector-node ev)))))))

(test ve-an-ambiguous-endpoint-has-none
  "Two live sources of the namespace with the key: SOURCE-NODE is
ambiguous, so no edge -- and the belief is written."
  (with-memory-graph (g)
    (gdb:with-transaction (:graph g)
      (make-ve-thing :graph g :ve-thing-key "amb")
      (make-ve-thing-twin :graph g :ve-twin-key "amb"))
    (is-true (ve-thing-node g "amb"))
    (is-true (ve-say g '(:ve-thing . "amb") '(:value . "1")))
    (is (= 1 (length (st:claims-touching g 'mem:belief :ve-thing "amb"
                                         :role :subject))))
    (let ((ev (mem:endpoint-vector-of g :ve-thing "amb")))
      (is (null (mem:endpoint-vector-node ev)))
      (is (null (ve-edges g ev))))))

(test ve-the-sweep-links-a-vector-made-before-its-node
  "LINK-ENDPOINT-VECTORS links the vector; a second call links
nothing, and reports no more."
  (with-memory-graph (g)
    (ve-say g '(:ve-thing . "late") '(:value . "1"))
    (is (null (mem:endpoint-vector-node
               (mem:endpoint-vector-of g :ve-thing "late")))
        "no node yet, no edge")
    (ve-make-thing g "late")
    (multiple-value-bind (linked more) (mem:link-endpoint-vectors g)
      (is (= 1 linked))
      (is (null more)))
    (is (equalp (gdb:id (ve-thing-node g "late"))
                (gdb:id (mem:endpoint-vector-node
                         (mem:endpoint-vector-of g :ve-thing "late")))))
    (multiple-value-bind (linked more) (mem:link-endpoint-vectors g)
      (is (= 0 linked))
      (is (null more)))))

(test ve-the-sweep-does-not-stall
  "More vectors without a node than the limit, ahead of two with a
node: a loop that stops when a call links nothing links both -- an
endpoint with no node is not collected -- and MORE-P is true only
while a further linkable vector is left."
  (with-memory-graph (g)
    (ve-say g '(:ve-value . "a") '(:verdict . "red"))
    (ve-say g '(:ve-value . "b") '(:verdict . "green"))
    (ve-say g '(:ve-value . "c") '(:verdict . "blue"))
    (ve-say g '(:ve-thing . "swept") '(:value . "1"))
    (ve-say g '(:ve-thing . "swept2") '(:value . "2"))
    (ve-make-thing g "swept")
    (ve-make-thing g "swept2")
    (let ((calls '()) (stopped nil))
      (loop repeat 10
            do (multiple-value-bind (linked more)
                   (mem:link-endpoint-vectors g :limit 1)
                 (push (list linked more) calls)
                 (when (zerop linked)
                   (setf stopped t)
                   (return))))
      (is-true stopped "the loop never stopped")
      (is (equal '((1 t) (1 nil) (0 nil)) (reverse calls))))
    (dolist (key '("swept" "swept2"))
      (let ((ev (mem:endpoint-vector-of g :ve-thing key)))
        (is-true (mem:endpoint-vector-node ev))
        (is (equalp (gdb:id (ve-thing-node g key))
                    (gdb:id (mem:endpoint-vector-node ev))))))))

(test ve-duplicate-vectors-each-linked
  "Duplicate vectors of one endpoint (R-a): each gets its own edge."
  (with-memory-graph (g)
    (let ((node (ve-make-thing g "dup")))
      (ve-say g '(:ve-thing . "dup") '(:value . "1"))
      ;; A second live vector of the same endpoint, no DEF-UNIQUE.
      (gdb:with-transaction (:graph g)
        (mem::make-endpoint-vector :graph g :ev-namespace :ve-thing
                                   :ev-key "dup" :ev-model ""))
      (let ((evs (mem::%endpoint-vectors-of g :ve-thing "dup")))
        (is (= 2 (length evs)))
        (is (= 1 (count-if #'mem:endpoint-vector-node evs))
            "the touch linked only the vector it made")
        (multiple-value-bind (linked more) (mem:link-endpoint-vectors g)
          (is (= 1 linked))
          (is (null more))))
      (let ((evs (mem::%endpoint-vectors-of g :ve-thing "dup")))
        (is (= 2 (length evs)))
        (is (every (lambda (ev)
                     (let ((n (mem:endpoint-vector-node ev)))
                       (and n (equalp (gdb:id node) (gdb:id n)))))
                   evs))))))

(test ve-the-sweep-refuses-a-transaction
  "LINK-ENDPOINT-VECTORS inside a transaction signals and writes
nothing; the same vector links between transactions (control)."
  (with-memory-graph (g)
    (ve-say g '(:ve-thing . "tx") '(:value . "1"))
    (ve-make-thing g "tx")
    (let ((ev (mem:endpoint-vector-of g :ve-thing "tx")))
      (gdb:with-transaction (:graph g)
        (signals mem:belief-argument-error
          (mem:link-endpoint-vectors g)))
      (is (null (ve-edges g ev)) "nothing was written")
      (is (= 1 (nth-value 0 (mem:link-endpoint-vectors g)))
          "control: it was linkable between transactions")
      (is (= 1 (length (ve-edges g ev)))))))

(test ve-the-sweep-stops-at-the-limit
  "Five linkable vectors under :LIMIT 2: two linked per call while a
further linkable vector is left (MORE-P true), then one with MORE-P
false."
  (with-memory-graph (g)
    (dolist (key '("m1" "m2" "m3" "m4" "m5"))
      (ve-say g (cons :ve-thing key) (cons :value key))
      (ve-make-thing g key))
    (dolist (expected '((2 t) (2 t) (1 nil)))
      (multiple-value-bind (linked more)
          (mem:link-endpoint-vectors g :limit 2)
        (is (equal expected (list linked more)))))
    (dolist (key '("m1" "m2" "m3" "m4" "m5"))
      (is (equalp (gdb:id (ve-thing-node g key))
                  (gdb:id (mem:endpoint-vector-node
                           (mem:endpoint-vector-of g :ve-thing key))))
          "each vector linked to its thing"))))
