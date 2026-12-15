;;;; tests-memory/link-tests.lisp -- a belief between two things, of a
;;;; relation declared a link, is the edge between their nodes (#110;
;;;; the engine's link claims, kraison/vivace-graph#630).

(in-package #:cl-llm.memory/tests)
(in-suite :cl-llm-memory)

;; A kind of thing: a source, so a (:link-thing . KEY) end has a node.
;; Declared for both store names the suite opens.
(macrolet ((thing-source (graph-name)
             `(st:def-source link-thing ,graph-name
                  ((thing-key :initarg :thing-key))
                :identity     (:namespace :link-thing :key-slot thing-key)
                :space        :none
                :time         :none
                :attribution  :none
                :sensitivity  (:class :public)
                :registration :none
                :indexed-text :none)))
  (thing-source :memory-private)
  (thing-source :cl-llm-memory))

(defun %things (g &rest keys)
  "A LINK-THING node per key, in one transaction."
  (gdb:with-transaction (:graph g)
    (dolist (key keys)
      (make-link-thing :graph g :thing-key key))))

(defun %thing (key) (cons :link-thing key))

(defun %beliefs-of (g key relation)
  "Every belief from the thing KEY under RELATION, any form."
  (remove relation
          (st:claims-touching g 'mem:belief :link-thing key
                              :role :subject)
          :key #'st:claim-relation :test #'string/=))

;;; --- declaring a link ---------------------------------------------------

(test declare-link-relation-makes-a-link-in-a-package-of-its-own
  "The class is named by the relation in CL-LLM.MEMORY.LINKS, which
uses nothing: a relation named as a COMMON-LISP symbol collides with
nothing.  Declaring twice is the same class."
  (with-memory-graph (g)
    (declare (ignorable g))
    (let ((class (mem:declare-link-relation "member")))
      (is (string= "CL-LLM.MEMORY.LINKS"
                   (package-name (symbol-package class))))
      (is (eq class (mem:declare-link-relation "member")))
      (is (eq class (st:claim-link-class 'mem:belief "member")))
      (is-true (subtypep class 'mem:belief-link)))))

(test declare-link-relation-refuses-what-is-no-relation
  (signals mem:belief-argument-error
    (mem:declare-link-relation "Has Installed")))

;;; --- a restart ----------------------------------------------------------

(test a-store-that-holds-a-link-opens-once-its-classes-are-restored
  "OPEN-GRAPH refuses a store whose schema names a class the image
lacks.  RESTORE-LINK-RELATIONS brings the link classes back from the
system directory before the open.  The class is un-named here to
stand for a fresh image."
  (let* ((stamp (format nil "~a-~a" (get-internal-real-time)
                        (random 1000000)))
         (dir (format nil "/tmp/cl-llm-link-store-~a/" stamp))
         (gdb:*system-directory*
           (format nil "/tmp/cl-llm-link-sys-~a/" stamp))
         (graph-db::*cache-enabled* nil)
         (class (progn
                  (ensure-directories-exist gdb:*system-directory*)
                  nil))
         (g (gdb:make-graph :cl-llm-memory dir :buffer-pool-size 1000)))
    (unwind-protect
         (progn
           (setf class (mem:declare-link-relation "restart-uses"))
           (%things g "a" "b")
           (gdb:with-transaction (:graph g)
             (st:make-claim 'mem:belief :graph g
                            :subject-namespace :link-thing
                            :subject-key "a" :relation "restart-uses"
                            :object-namespace :link-thing
                            :object-key "b" :producer +p+
                            :standing :asserted
                            :extent (%open-from (%ts "2026-01-01T00:00:00Z"))))
           (gdb:close-graph g)
           (setf g nil)
           ;; A fresh image has no such class.
           (setf (find-class class) nil)
           (signals gdb:schema-classes-not-loaded
             (setf g (gdb:open-graph :cl-llm-memory dir
                                     :buffer-pool-size 1000)))
           (is (member "restart-uses" (mem:restore-link-relations)
                       :test #'string=))
           (setf g (gdb:open-graph :cl-llm-memory dir
                                   :buffer-pool-size 1000))
           (let ((claims (%beliefs-of g "a" "restart-uses")))
             (is (= 1 (length claims)))
             (is (typep (first claims) 'mem:belief-link))
             (is (equal "b" (st:claim-object-key (first claims))))))
      (when g (ignore-errors (gdb:close-graph g)))
      (dolist (d (list dir gdb:*system-directory*))
        (ignore-errors (uiop:delete-directory-tree
                        (pathname d) :validate t
                        :if-does-not-exist :ignore))))))

;;; --- writing a link -----------------------------------------------------

(defun %link (g subject relation object start &rest keys)
  "RECORD-BELIEF of a link from the thing SUBJECT to the thing OBJECT,
valid from START, under +P+ unless KEYS say otherwise."
  (gdb:with-transaction (:graph g)
    (apply #'mem:record-belief g (%thing subject) relation
           (%thing object)
           (append keys
                   (list :producer +p+ :standing :observed
                         :extent (%open-from (%ts start)))))))

(defun %walk (g key relation)
  "The keys a walk along RELATION from the thing KEY reaches now."
  (let ((from (first (gdb:index-lookup g 'link-thing '(thing-key) key))))
    (sort (mapcar (lambda (e)
                    (slot-value (gdb:lookup-vertex (gdb:to e) :graph g)
                                'thing-key))
                  (gdb:outgoing-edges
                   from :graph g
                   :edge-type (st:claim-link-class 'mem:belief
                                                   relation)))
          #'string<)))

(test record-belief-writes-a-link-as-the-edge-between-its-things
  "A thing object under a link relation is an edge; a value under the
same relation is a property vertex."
  (with-memory-graph (g)
    (mem:declare-link-relation "runs")
    (%things g "a" "b")
    (let ((link (%link g "a" "runs" "b" "2026-01-01T00:00:00Z"))
          (value (gdb:with-transaction (:graph g)
                   (mem:record-belief
                    g (%thing "a") "runs" '(:text . "nightly")
                    :producer "claude-code/other" :standing :observed
                    :extent (%open-from
                             (%ts "2026-01-01T00:00:00Z"))))))
      (is (typep link 'mem:belief-link))
      (is (typep value 'mem:belief-binary))
      (is (equal '("b") (%walk g "a" "runs"))))))

(test a-link-is-superseded-as-a-vertex-belief-is
  "A second object from the same producer closes the first link's
validity and stands as the one current, open link; both remain."
  (with-memory-graph (g)
    (let ((graph-db::*cache-enabled* nil))
      (mem:declare-link-relation "runs")
      (%things g "a" "b" "c")
      (%link g "a" "runs" "b" "2026-01-01T00:00:00Z")
      (%link g "a" "runs" "c" "2026-02-01T00:00:00Z")
      (let ((links (%beliefs-of g "a" "runs")))
        (is (= 2 (length links)))
        (is (every (lambda (c) (typep c 'mem:belief-link)) links))
        (is (equal '("c")
                   (mapcar #'st:claim-object-key
                           (remove-if-not
                            (lambda (c)
                              (cl-llm.memory::%open-p c))
                            links)))))
      (is (equal '("c") (%walk g "a" "runs"))))))

(test the-same-link-written-twice-is-the-one-claim
  (with-memory-graph (g)
    (let ((graph-db::*cache-enabled* nil))
      (mem:declare-link-relation "runs")
      (%things g "a" "b")
      (let ((first (%link g "a" "runs" "b" "2026-01-01T00:00:00Z"))
            (again (%link g "a" "runs" "b" "2026-02-01T00:00:00Z")))
        (is (equalp (gdb:id first) (gdb:id again)))
        (is (= 1 (length (%beliefs-of g "a" "runs"))))))))

(test a-many-valued-link-keeps-every-object
  ":MANY T closes no predecessor: each object is one more current
link, and the same object again is the claim already held."
  (with-memory-graph (g)
    (let ((graph-db::*cache-enabled* nil))
      (mem:declare-link-relation "holds")
      (%things g "a" "b" "c")
      (let ((b (%link g "a" "holds" "b" "2026-01-01T00:00:00Z"
                      :many t)))
        (%link g "a" "holds" "c" "2026-02-01T00:00:00Z" :many t)
        (is (equalp (gdb:id b)
                    (gdb:id (%link g "a" "holds" "b"
                                   "2026-03-01T00:00:00Z" :many t))))
        (is (equal '("b" "c") (%walk g "a" "holds")))
        (is (= 2 (length (%beliefs-of g "a" "holds"))))))))

(test a-link-is-retracted-and-no-longer-walked
  (with-memory-graph (g)
    (let ((graph-db::*cache-enabled* nil))
      (mem:declare-link-relation "runs")
      (%things g "a" "b")
      (%link g "a" "runs" "b" "2026-01-01T00:00:00Z")
      (gdb:with-transaction (:graph g)
        (mem:retract-belief (first (%beliefs-of g "a" "runs"))))
      (is (null (%walk g "a" "runs")))
      (is (equal '(nil)
                 (mapcar #'st:claim-current-p
                         (%beliefs-of g "a" "runs")))))))

(test an-absence-closes-a-link-predecessor
  (with-memory-graph (g)
    (let ((graph-db::*cache-enabled* nil))
      (mem:declare-link-relation "runs")
      (%things g "a" "b")
      (%link g "a" "runs" "b" "2026-01-01T00:00:00Z")
      (gdb:with-transaction (:graph g)
        (mem:record-absence
         g (%thing "a") "runs" :producer +p+ :standing :searched-empty
         :extent (te:make-instant
                  (te:exact-bound (%ts "2026-02-01T00:00:00Z"))
                  :semantics :validity :standing :asserted)))
      (is (null (%walk g "a" "runs")))
      (is (= 2 (length (%beliefs-of g "a" "runs")))))))

(test another-producers-later-link-outdates-the-earlier-one
  "The cross-producer twin (#82): recall names the later link as what
outdates the earlier, and gives both their objects."
  (with-memory-graph (g)
    (mem:declare-link-relation "runs")
    (%things g "a" "b" "c")
    (%link g "a" "runs" "b" "2026-01-01T00:00:00Z" :producer +px+)
    (%link g "a" "runs" "c" "2026-02-01T00:00:00Z" :producer +py+)
    (let* ((rs (mem:recall g (%thing "a") :relation "runs"))
           (b (%verdict rs "b"))
           (c (%verdict rs "c")))
      (is (= 2 (length rs)))
      (is-true (mem:belief-record-outdated-by b))
      (is (null (mem:belief-record-outdated-by c))))))

;;; --- a thing with no node yet -------------------------------------------

(defun %make-thing-if-none (g namespace key)
  "An *ENSURE-ENDPOINT* for the tests: the LINK-THING of KEY, made when
there is none; NIL for any other namespace."
  (when (eq namespace :link-thing)
    (or (first (gdb:index-lookup g 'link-thing '(thing-key) key))
        (make-link-thing :graph g :thing-key key))))

(test a-link-to-a-thing-with-no-node-is-refused-without-a-maker
  (with-memory-graph (g)
    (mem:declare-link-relation "runs")
    (%things g "a")
    (signals st:unresolved-link-endpoint
      (%link g "a" "runs" "nobody" "2026-01-01T00:00:00Z"))
    (is (null (%beliefs-of g "a" "runs")))))

(test the-maker-is-asked-for-both-ends-of-a-link
  (with-memory-graph (g)
    (mem:declare-link-relation "runs")
    (let ((mem:*ensure-endpoint* #'%make-thing-if-none))
      (%link g "x" "runs" "y" "2026-01-01T00:00:00Z"))
    (is (equal '("y") (%walk g "x" "runs")))))

(test a-property-written-first-has-its-edge-to-its-thing
  "The maker is asked for the subject of a belief that is no link, so
the engine links the property to its thing at the write."
  (with-memory-graph (g)
    (let* ((mem:*ensure-endpoint* #'%make-thing-if-none)
           (claim (gdb:with-transaction (:graph g)
                    (mem:record-belief
                     g (%thing "p") "name" '(:text . "web-1")
                     :producer +p+ :standing :observed))))
      (is (typep claim 'mem:belief-binary))
      (is-true (st:claim-endpoint
                (first (%beliefs-of g "p" "name")) :subject)))))

;;; --- the readers that asked "is this a binary belief?" ------------------

(test a-links-profile-line-names-its-object
  (with-memory-graph (g)
    (mem:declare-link-relation "runs")
    (%things g "a" "b")
    (%link g "a" "runs" "b" "2026-01-01T00:00:00Z")
    (is (search "runs link-thing:b"
                (mem:endpoint-profile g :link-thing "a")))))

(test conclude-refuses-a-link-governed-by-a-higher-trust-store
  "The scope-conflict twin (#50): the governing prior is a link in the
store of higher trust."
  (with-two-stores (w p)
    (mem:declare-link-relation "runs")
    (%things p "a" "b" "c")
    (%things w "a" "b" "c")
    (let* ((prior (%link p "a" "runs" "b" "2026-09-01T08:00:00Z"))
           (d (mem:conclude
               w (list :belief (%thing "a") "runs" (%thing "c")
                       :standing :inferred
                       :extent (%open-from
                                (%ts "2026-09-02T08:00:00Z")))
               :producer +p+ :rule "r" :scope (list p w))))
      (is (eq :refused (mem:decision-outcome d)))
      (is (equal (list :scope-conflict (mem:claim-cite prior)
                       "memory-private")
                 (mem:decision-report d))))))

;;; --- conclude -----------------------------------------------------------

(test conclude-records-a-link-with-no-node-as-refused
  "A link whose end has no node is a refused decision with a family of
its own, not an error out of CONCLUDE, and no belief is written."
  (with-memory-graph (g)
    (mem:declare-link-relation "runs")
    (%things g "a")
    (let ((d (mem:conclude
              g (list :belief (%thing "a") "runs" (%thing "nobody")
                      :standing :observed
                      :extent (%open-from (%ts "2026-01-01T00:00:00Z")))
              :producer +p+ :rule "r")))
      (is (eq :refused (mem:decision-outcome d)))
      (is (null (mem:decision-claim d)))
      (is (equal '("endpoint")
                 (%refused-families g (mem:decision-id d))))
      (is (null (%beliefs-of g "a" "runs"))))))

;;; --- the endpoints a write touches (#78, #82), for a link ---------------

(defun %untouched-p (g key)
  "True while the thing KEY's endpoint still holds the vector
%STORE-VECTOR gave it: a touch clears it."
  (and (mem:endpoint-vector-value
        (mem:endpoint-vector-of g :link-thing key))
       t))

(test another-producers-link-touches-the-object-it-outdates
  (with-memory-graph (g)
    (mem:declare-link-relation "runs")
    (%things g "a" "b" "c")
    (%link g "a" "runs" "b" "2026-01-01T00:00:00Z" :producer +px+)
    (%store-vector g (%thing "b"))
    (is-true (%untouched-p g "b"))
    (%link g "a" "runs" "c" "2026-02-01T00:00:00Z" :producer +py+)
    (is-false (%untouched-p g "b"))))

(test retracting-a-link-touches-its-object
  (with-memory-graph (g)
    (mem:declare-link-relation "runs")
    (%things g "a" "b")
    (%link g "a" "runs" "b" "2026-01-01T00:00:00Z")
    (%store-vector g (%thing "b"))
    (gdb:with-transaction (:graph g)
      (mem:retract-belief (first (%beliefs-of g "a" "runs"))))
    (is-false (%untouched-p g "b"))))

(test retracting-the-later-link-touches-the-object-it-outdated
  (with-memory-graph (g)
    (mem:declare-link-relation "runs")
    (%things g "a" "b" "c")
    (%link g "a" "runs" "b" "2026-01-01T00:00:00Z" :producer +px+)
    (%link g "a" "runs" "c" "2026-02-01T00:00:00Z" :producer +py+)
    (%store-vector g (%thing "b"))
    (gdb:with-transaction (:graph g)
      (mem:retract-belief
       (find "c" (%beliefs-of g "a" "runs")
             :key #'st:claim-object-key :test #'string=)))
    (is-false (%untouched-p g "b"))))

;;; --- recall, again -------------------------------------------------------

(test the-recall-orders-tie-break-reads-a-links-object
  "The order contract's last key is the object's.  Two facts tie on
validity start and recorded-at only by accident, so the key is read
here directly: a link's is its object's key, as a property's is."
  (with-memory-graph (g)
    (mem:declare-link-relation "runs")
    (%things g "a" "b")
    (let ((link (%link g "a" "runs" "b" "2026-01-01T00:00:00Z")))
      (is (typep link 'mem:belief-link))
      (is (equal "b" (cl-llm.memory::%object-key-for-order link))))))

(test recall-at-an-instant-returns-a-link
  (with-memory-graph (g)
    (mem:declare-link-relation "runs")
    (%things g "a" "b" "c")
    (%link g "a" "runs" "b" "2026-01-01T00:00:00Z")
    (%link g "a" "runs" "c" "2026-03-01T00:00:00Z")
    (flet ((at (instant)
             (mapcar (lambda (r)
                       (st:claim-object-key (mem:belief-record-claim r)))
                     (mem:recall g (%thing "a") :relation "runs"
                                 :at (%ts instant)))))
      (is (equal '("b") (at "2026-02-01T00:00:00Z")))
      (is (equal '("c") (at "2026-04-01T00:00:00Z"))))))

;;; --- a predecessor in one form, a successor in the other ----------------

(test a-value-and-a-link-supersede-each-other
  "One producer's series under one relation: a value, then a thing,
then a value again.  Each closes the one before, whatever its form."
  (with-memory-graph (g)
    (let ((graph-db::*cache-enabled* nil))
      (mem:declare-link-relation "runs")
      (%things g "a" "b")
      (flet ((say (object start)
               (gdb:with-transaction (:graph g)
                 (mem:record-belief
                  g (%thing "a") "runs" object
                  :producer +p+ :standing :observed
                  :extent (%open-from (%ts start)))))
             (open-objects ()
               (mapcar #'st:claim-object-key
                       (remove-if-not #'cl-llm.memory::%open-p
                                      (%beliefs-of g "a" "runs")))))
        (is (typep (say '(:text . "nightly") "2026-01-01T00:00:00Z")
                   'mem:belief-binary))
        (is (typep (say (%thing "b") "2026-02-01T00:00:00Z")
                   'mem:belief-link))
        (is (equal '("b") (open-objects)))
        (is (equal '("b") (%walk g "a" "runs")))
        (say '(:text . "weekly") "2026-03-01T00:00:00Z")
        (is (equal '("weekly") (open-objects)))
        (is (null (%walk g "a" "runs")))
        (is (= 3 (length (%beliefs-of g "a" "runs"))))))))

;;; --- a belief with no object --------------------------------------------

;; An absence carries no object.  Each reader that asks a belief for
;; its object asks first whether it has one.

(defun %absence (g key relation)
  (gdb:with-transaction (:graph g)
    (mem:record-absence g (%thing key) relation :producer +p+
                        :standing :searched-empty)))

(test an-absences-order-key-is-empty
  (with-memory-graph (g)
    (%things g "a")
    (let ((absence (%absence g "a" "holds")))
      (is (typep absence 'mem:belief-unary))
      (is (equal "" (cl-llm.memory::%object-key-for-order absence))))))

(test an-absences-profile-line-names-no-object
  (with-memory-graph (g)
    (%things g "a")
    (is (search "link-thing:a holds ("
                (cl-llm.memory::%profile-line (%absence g "a" "holds"))))))

(test a-many-valued-link-is-written-beside-an-absence
  "An absence still open is on the link's series, and is not what the
relation already holds of the object."
  (with-memory-graph (g)
    (mem:declare-link-relation "holds")
    (%things g "a" "b")
    (gdb:with-transaction (:graph g)
      (mem:record-absence
       g (%thing "a") "holds" :producer +p+ :standing :searched-empty
       :extent (%open-from (%ts "2025-06-01T00:00:00Z"))))
    (is (typep (%link g "a" "holds" "b" "2026-01-01T00:00:00Z" :many t)
               'mem:belief-link))))

(test an-absence-is-retracted
  (with-memory-graph (g)
    (let ((graph-db::*cache-enabled* nil))
      (%things g "a")
      (let ((absence (%absence g "a" "holds")))
        (gdb:with-transaction (:graph g) (mem:retract-belief absence))
        (is (equal '(nil) (mapcar #'st:claim-current-p
                                  (%beliefs-of g "a" "holds"))))))))

(test a-retracted-member-of-a-many-valued-link-is-written-again
  "A many-valued relation holds what is current: a retracted member
written again is a new claim, not the retracted one."
  (with-memory-graph (g)
    (let ((graph-db::*cache-enabled* nil))
      (mem:declare-link-relation "holds")
      (%things g "a" "b")
      (let ((old (%link g "a" "holds" "b" "2026-01-01T00:00:00Z"
                        :many t)))
        (gdb:with-transaction (:graph g) (mem:retract-belief old))
        (let ((new (%link g "a" "holds" "b" "2026-02-01T00:00:00Z"
                          :many t)))
          (is (not (equalp (gdb:id old) (gdb:id new))))
          (is (equal '("b") (%walk g "a" "holds"))))))))
