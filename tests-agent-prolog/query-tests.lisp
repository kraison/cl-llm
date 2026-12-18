;;;; tests-agent-prolog/query-tests.lisp -- spec SS8: the guard, the
;;;; budgets, the row cap, the scope.

(in-package #:cl-llm.agent.prolog/tests)

(def-suite :cl-llm-agent-prolog)
(in-suite :cl-llm-agent-prolog)

(test a-guarded-query-over-beliefs-returns-rows
  (with-stores (w p)
    (%belief w "ci-status" '(:verdict . "green"))
    (%belief w "last-push" '(:sha . "abc"))
    (let* ((tool (prolog:make-query-tool (list w p)))
           (r (json:parse
               (llm:call-tool
                tool
                (%args "text"
                       (concatenate
                        'string "(is-a ?c belief-binary) "
                        "(node-slot-value ?c relation ?r)"))))))
      (is (string= "cl-llm-memory" (json:jget r "store")))
      (is (equalp #("c" "r") (json:jget r "columns")))
      (is (= 2 (length (json:jget r "rows"))))
      (is (eq nil (json:jget r "truncated"))))))

;; A kind of thing, so a (:query-thing . KEY) end has a node (#110).
(graph-db.spacetime:def-source query-thing :cl-llm-memory
    ((thing-key :initarg :thing-key))
  :identity     (:namespace :query-thing :key-slot thing-key)
  :space        :none
  :time         :none
  :attribution  :none
  :sensitivity  (:class :public)
  :registration :none
  :indexed-text :none)

(test a-guarded-query-finds-a-link-through-claimed
  "#110: a belief stored as a link is an edge, which (is-a ?c
belief-binary) never matches; CLAIMED/4 reads it."
  (with-stores (w p)
    (mem:declare-link-relation "query-runs")
    (gdb:with-transaction (:graph w)
      (make-query-thing :graph w :thing-key "a")
      (make-query-thing :graph w :thing-key "b")
      (mem:record-belief w '(:query-thing . "a") "query-runs"
                         '(:query-thing . "b")
                         :producer +p+ :standing :observed))
    (let* ((tool (prolog:make-query-tool (list w p)))
           (rows (lambda (text)
                   (length (json:jget
                            (json:parse
                             (llm:call-tool tool (%args "text" text)))
                            "rows")))))
      (is (= 1 (funcall rows "(claimed ?c ?s \"query-runs\" ?o)")))
      (is (= 0 (funcall rows "(is-a ?c belief-binary)"))))))

(test query-names-a-store-in-scope
  (with-stores (w p)
    (%belief p "owner" '(:person . "kevin"))
    (let ((tool (prolog:make-query-tool (list w p))))
      (is (= 1 (length
                (json:jget
                 (json:parse
                  (llm:call-tool
                   tool (%args "text" "(is-a ?c belief-binary)"
                               "store" "memory-private")))
                 "rows"))))
      (signals llm:llm-tool-error
        (llm:call-tool tool (%args "text" "(is-a ?c belief-binary)"
                                   "store" "elsewhere"))))))

(test the-guard-refuses-reader-syntax-with-its-own-reason
  (with-stores (w p)
    (let ((tool (prolog:make-query-tool (list w p))))
      (handler-case
          (progn (llm:call-tool tool (%args "text" "(is-a ?c #.(quit))"))
                 (fail "a #. query must be refused"))
        (llm:llm-tool-error (e)
          (is (search "not permitted"
                      (princ-to-string (llm:llm-error-underlying e)))))))))

(test a-write-effect-goal-is-refused-by-the-runner
  (with-stores (w p)
    (%belief w "ci-status" '(:verdict . "green"))
    (let ((tool (prolog:make-query-tool (list w p))))
      (handler-case
          (progn (llm:call-tool
                  tool
                  (%args "text" "(is-a ?c belief-binary) (retract ?c)"))
                 (fail "a write effect must be refused"))
        (llm:llm-tool-error (e)
          (is (search "not permitted"
                      (princ-to-string (llm:llm-error-underlying e)))))))))

(test an-excluded-control-word-is-refused-by-the-guard
  (with-stores (w p)
    (let ((tool (prolog:make-query-tool (list w p))))
      (handler-case
          (progn (llm:call-tool tool (%args "text" "(call ?g)"))
                 (fail "call/1 must be refused"))
        (llm:llm-tool-error (e)
          (is (search "not available in free text"
                      (princ-to-string (llm:llm-error-underlying e)))))))))

(test an-unbound-result-variable-is-json-null-not-false
  (with-stores (w p)
    (%belief w "ci-status" '(:verdict . "green"))
    (let* ((tool (prolog:make-query-tool (list w p)))
           (raw (llm:call-tool
                 tool (%args "text" "(is-a ?c belief-binary) (var ?u)"))))
      ;; The raw string, not the parsed form: JSON null and false both
      ;; parse back to NIL, so only the wire text tells them apart.
      ;; ",null]]" is the row's own close, distinct from the unrelated
      ;; "truncated":false field elsewhere in the same object.
      (is (search ",null]]" raw))
      (is (not (search ",false]]" raw))))))

(test a-keyword-cell-renders-as-its-canonical-name
  "#63: a namespace bound to a ?variable reached the wire as the
keyword's upcased name, which recall and retrieve then rejected; a
keyword cell now renders lowercase, the spelling those tools take."
  (with-stores (w p)
    (%belief w "ci-status" '(:verdict . "green"))
    (let* ((tool (prolog:make-query-tool (list w p)))
           (raw (llm:call-tool
                 tool (%args "text"
                             (concatenate
                              'string "(is-a ?c belief-binary) "
                              "(node-slot-value ?c object-namespace ?ns)"))))
           (rows (json:jget (json:parse raw) "rows")))
      (is (= 1 (length rows)))
      (is (string= "verdict" (elt (elt rows 0) 1)))
      (is (not (search "VERDICT" raw))))))

(test the-inference-budget-is-the-operators
  (with-stores (w p)
    (dotimes (i 5) (%belief w (format nil "r~a" i) '(:v . "1")))
    (let ((tool (prolog:make-query-tool (list w p) :max-inferences 1)))
      (handler-case
          (progn
            (llm:call-tool
             tool
             (%args "text"
                    (concatenate
                     'string "(is-a ?a belief-binary) "
                     "(is-a ?b belief-binary)")))
            (fail "the budget must trip"))
        (llm:llm-tool-error (e)
          (is (search "inference"
                      (string-downcase
                       (princ-to-string
                        (llm:llm-error-underlying e))))))))))

(test the-row-cap-is-the-operators
  (with-stores (w p)
    (dotimes (i 5) (%belief w (format nil "r~a" i) '(:v . "1")))
    (let* ((tool (prolog:make-query-tool (list w p) :max-rows 2))
           (r (json:parse
               (llm:call-tool
                tool (%args "text" "(is-a ?c belief-binary)"
                            "limit" 100)))))
      (is (= 2 (length (json:jget r "rows"))))
      (is (eq t (json:jget r "truncated"))))))

;; An edge type on the memory store: the case kraison/vivace-graph#322's
;; second finding existed for.  Declared here, so the store's schema
;; carries it and the guard's whitelist homes its functor in this
;; package, which does not use GRAPH-DB.
(gdb:def-edge qt-cites () () :cl-llm-memory)

(test an-edge-functor-and-a-global-functor-resolve-in-one-query
  "vivace-graph#329: the store declares an edge type, and one guarded
query joins the engine's is-a with that edge's own functor."
  (with-stores (w p)
    (%belief w "ci-status" '(:verdict . "green"))
    (%belief w "last-push" '(:sha . "abc"))
    (let ((a (mem:belief-record-claim
              (first (mem:recall w +subj+ :relation "ci-status"))))
          (b (mem:belief-record-claim
              (first (mem:recall w +subj+ :relation "last-push")))))
      (gdb:with-transaction (:graph w)
        (make-qt-cites :graph w :from a :to b))
      (let* ((tool (prolog:make-query-tool (list w p)))
             (r (json:parse
                 (llm:call-tool
                  tool (%args "text"
                              "(is-a ?a belief-binary) (qt-cites ?a ?b)")))))
        (is (equalp #("a" "b") (json:jget r "columns")))
        (is (= 1 (length (json:jget r "rows"))))
        (is (string= (gdb:string-id a)
                     (aref (aref (json:jget r "rows") 0) 0)))))))

;;; kraison/vivace-graph#351 (cl-llm#64): the three query-language gaps.

(test a-namespace-is-filtered-by-a-string
  (with-stores (w p)
    (%belief w "ci-status" '(:verdict . "green"))
    (%belief w "owner" '(:person . "kevin"))
    (let* ((tool (prolog:make-query-tool (list w p)))
           (rows (json:jget
                  (json:parse
                   (llm:call-tool
                    tool (%args "text"
                                (concatenate
                                 'string "(is-a ?c belief-binary) "
                                 "(node-slot-value ?c object-namespace "
                                 "\"verdict\") "
                                 "(node-slot-value ?c object-key ?k)"))))
                  "rows")))
      (is (= 1 (length rows)))
      (is (string= "green" (elt (elt rows 0) 1))))))

(test a-lookup-by-slot-needs-no-is-a
  (with-stores (w p)
    (%belief w "ci-status" '(:verdict . "green"))
    (let* ((tool (prolog:make-query-tool (list w p)))
           (rows (json:jget
                  (json:parse
                   (llm:call-tool
                    tool (%args "text"
                                (concatenate
                                 'string
                                 "(node-slot-value ?c relation \"ci-status\") "
                                 "(node-slot-value ?c object-key ?k)"))))
                  "rows")))
      (is (= 1 (length rows)))
      (is (string= "green" (elt (elt rows 0) 1))))))

(test an-unbound-slot-lists-a-beliefs-slots-lowercase
  (with-stores (w p)
    (%belief w "ci-status" '(:verdict . "green"))
    (let* ((tool (prolog:make-query-tool (list w p)))
           (rows (coerce
                  (json:jget
                   (json:parse
                    (llm:call-tool
                     tool (%args "text"
                                 (concatenate
                                  'string "(is-a ?c belief-binary) "
                                  "(node-slot-value ?c ?slot ?v)"))))
                   "rows")
                  'list))
           (slots (mapcar (lambda (r) (elt r 1)) rows)))
      (is (member "subject-namespace" slots :test #'string=))
      (is (member "relation" slots :test #'string=))
      (is (notany (lambda (s) (string/= s (string-downcase s))) slots)
          "a slot name is a keyword cell and renders lowercase (#63)"))))
