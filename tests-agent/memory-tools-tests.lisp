;;;; tests-agent/memory-tools-tests.lisp -- spec SS5, SS6: the read
;;;; tools across a scope.

(in-package #:cl-llm.agent/tests)
(in-suite :cl-llm-agent)

(test make-agent-tools-needs-a-producer-and-a-write-store-in-scope
  (with-stores (w p)
    (signals agent:scope-error (agent:make-agent-tools (list w p)))
    (signals agent:scope-error
      (agent:make-agent-tools (list w) :write-store p :producer +p+))
    ;; The caps are the operator's and must be usable: a non-positive
    ;; one would clamp every request to nothing (#14 unit 2 review).
    (signals agent:scope-error
      (agent:make-agent-tools (list w p) :producer +p+ :k 0))
    (signals agent:scope-error
      (agent:make-agent-tools (list w p) :producer +p+ :max-rows 0))
    (is (= 9 (length (agent:make-agent-tools (list w p) :producer +p+))))))

(test recall-spans-the-scope-and-names-the-store
  "SS6: reads run over every store in scope; each record says where it
came from; the private store is invisible when out of scope."
  (with-stores (w p)
    (%belief w "ci-status" '(:verdict . "green"))
    (%belief p "owner" '(:person . "kevin"))
    (let* ((both (agent:make-agent-tools (list w p) :producer +p+))
           (only (agent:make-agent-tools (list w) :producer +p+))
           (r (%call both "recall" "subject-namespace" "repo"
                     "subject-key" "cl-llm"))
           (records (json:jget r "records")))
      (is (= 2 (length records)))
      (is (equal '("cl-llm-memory" "memory-private")
                 (sort (map 'list (lambda (x) (json:jget x "store")) records)
                       #'string<)))
      (let ((green (find "ci-status" records
                         :key (lambda (x) (json:jget x "relation"))
                         :test #'string=)))
        (is (string= "green" (json:jget green "object" "key")))
        (is (string= "verdict" (json:jget green "object" "namespace")))
        (is (string= "observed" (json:jget green "standing")))
        (is (string= "2026-09-01T08:00:00.000000Z"
                     (json:jget green "valid-from")))
        (is (null (json:jget green "valid-to")))
        (is (eq t (json:jget green "current")))
        (is (mem:cite-p (json:jget green "cite"))))
      (is (eq nil (json:jget r "truncated")))
      (let ((r2 (%call only "recall" "subject-namespace" "repo"
                       "subject-key" "cl-llm")))
        (is (= 1 (length (json:jget r2 "records")))
            "the private store is not in scope")))))

(test recall-shows-what-another-producers-later-belief-outdates
  "#82: the record carries the leader's cite and store, while CURRENT
keeps its own-series meaning."
  (with-stores (w p)
    (%belief w "ci-status" '(:verdict . "green") :producer +px+)
    (%belief w "ci-status" '(:verdict . "red") :producer +py+
                           :start "2026-09-02T08:00:00Z")
    (let* ((tools (agent:make-agent-tools (list w p) :producer +p+))
           (r (%call tools "recall" "subject-namespace" "repo"
                     "subject-key" "cl-llm" "relation" "ci-status"))
           (rows (coerce (json:jget r "records") 'list))
           (red (first rows))
           (green (second rows)))
      (is (string= "red" (json:jget red "object" "key")))
      (is (null (json:jget red "outdated-by")) "the leader")
      (is (eq t (json:jget green "current"))
          "current in its own series: nothing superseded it")
      (is (null (json:jget green "superseded-by")) "control")
      (is (string= (json:jget red "cite")
                   (json:jget green "outdated-by" "cite")))
      (is (string= "cl-llm-memory"
                   (json:jget green "outdated-by" "store"))))))

(test the-recall-tool-takes-a-producer-prefix
  "#82: a producer ending in / is a prefix, so <agent>/<host>/ answers
for every instance on that host."
  (with-stores (w p)
    (%belief w "ci-status" '(:verdict . "green") :producer +px+)
    (%belief w "ci-status" '(:verdict . "red") :producer +py+
                           :start "2026-09-02T08:00:00Z")
    (let ((tools (agent:make-agent-tools (list w p) :producer +p+)))
      (flet ((n (producer)
               (length (json:jget (%call tools "recall"
                                         "subject-namespace" "repo"
                                         "subject-key" "cl-llm"
                                         "producer" producer)
                                  "records"))))
        (is (= 2 (n "agent/host/")))
        (is (= 1 (n +px+)) "an exact name is still exact")
        (is (= 0 (n "agent/host")) "no trailing slash, no prefix")))))

(test recall-clamps-to-max-rows-and-says-so
  (with-stores (w p)
    (dotimes (i 3)
      (%belief w (format nil "rel-~a" i) '(:v . "1")))
    (let* ((tools (agent:make-agent-tools (list w p) :producer +p+
                                          :max-rows 2))
           (r (%call tools "recall" "subject-namespace" "repo"
                     "subject-key" "cl-llm")))
      (is (= 2 (length (json:jget r "records"))))
      (is (eq t (json:jget r "truncated"))))))

(test recall-filters-and-orders
  "Order is unit 1's: validity start descending."
  (with-stores (w p)
    (%belief w "ci-status" '(:verdict . "green"))
    (%belief w "ci-status" '(:verdict . "red") :start "2026-09-02T08:00:00Z")
    (%belief w "last-push" '(:sha . "abc"))
    (let* ((tools (agent:make-agent-tools (list w p) :producer +p+))
           (r (%call tools "recall" "subject-namespace" "repo"
                     "subject-key" "cl-llm" "relation" "ci-status")))
      (is (equal '("red" "green")
                 (map 'list (lambda (x) (json:jget x "object" "key"))
                      (json:jget r "records"))))
      (let ((old (second (coerce (json:jget r "records") 'list))))
        (is (eq nil (json:jget old "current")))
        (is (mem:cite-p (json:jget old "superseded-by" "cite")))
        (is (string= "cl-llm-memory"
                     (json:jget old "superseded-by" "store")))))
    (let* ((tools (agent:make-agent-tools (list w p) :producer +p+))
           (r (%call tools "recall" "subject-namespace" "repo"
                     "subject-key" "cl-llm" "relation" "ci-status"
                     "at" "2026-09-01T12:00:00Z")))
      (is (= 1 (length (json:jget r "records")))))))

(test recall-interleaves-cross-store-newest-first
  "Cross-store merge follows unit 1's newest-validity-first order --
one store's newer record sorts ahead of another's older one regardless
of scope order (spec SS6)."
  (with-stores (w p)
    (%belief w "ci-status" '(:verdict . "old") :start "2026-09-01T08:00:00Z")
    (%belief p "ci-status" '(:verdict . "new") :start "2026-09-02T08:00:00Z")
    (let* ((tools (agent:make-agent-tools (list w p) :producer +p+))
           (r (%call tools "recall" "subject-namespace" "repo"
                     "subject-key" "cl-llm" "relation" "ci-status")))
      (is (equal '("new" "old")
                 (map 'list (lambda (x) (json:jget x "object" "key"))
                      (json:jget r "records"))))
      ;; S6b (#46): W is more trusted than P here, so P's newer belief
      ;; does not supersede W's -- both current, nothing superseded.
      (let ((rows (coerce (json:jget r "records") 'list)))
        (is (every (lambda (x) (eq t (json:jget x "current"))) rows))
        (is (every (lambda (x) (null (json:jget x "superseded-by")))
                   rows))))))

(test recall-breaks-a-genuine-cross-store-tie-by-scope-order
  "Equal validity start AND equal recorded-at: STABLE-SORT then keeps
each row's pre-sort position, which is scope order (spec SS6)."
  (with-stores (w p)
    (let ((at (local-time:now)))
      (%belief-at w "1" at)
      (%belief-at p "1" at))
    (let* ((wp (agent:make-agent-tools (list w p) :producer +p+))
           (pw (agent:make-agent-tools (list p w) :producer +p+))
           (r-wp (%call wp "recall" "subject-namespace" "repo"
                        "subject-key" "cl-llm"))
           (r-pw (%call pw "recall" "subject-namespace" "repo"
                        "subject-key" "cl-llm")))
      (is (equal '("cl-llm-memory" "memory-private")
                 (map 'list (lambda (x) (json:jget x "store"))
                      (json:jget r-wp "records"))))
      (is (equal '("memory-private" "cl-llm-memory")
                 (map 'list (lambda (x) (json:jget x "store"))
                      (json:jget r-pw "records")))))))

(test recall-of-nothing-is-an-empty-array-not-an-absence
  (with-stores (w p)
    (gdb:with-transaction (:graph w)
      (mem:record-absence w +subj+ "release-date" :producer +p+
                          :standing :searched-empty))
    (let* ((tools (agent:make-agent-tools (list w p) :producer +p+))
           (r (%call tools "recall" "subject-namespace" "repo"
                     "subject-key" "cl-llm"))
           (rec (first (coerce (json:jget r "records") 'list))))
      (is (null (json:jget rec "object")))
      (is (string= "searched-empty" (json:jget rec "standing")))
      (let ((none (%call tools "recall" "subject-namespace" "repo"
                         "subject-key" "nothing-here")))
        (is (= 0 (length (json:jget none "records"))))))))

(test recall-of-an-unknown-namespace-is-an-empty-array
  "A canonical namespace nothing was recorded under reads as nothing
recorded, not an error (SS6).  Since #61 the read RESOLVES the name --
interning it -- instead of asking whether this image already holds it;
the keyword is uninterned first so that control cannot pass vacuously
on a second run in one image."
  (with-stores (w p)
    (%belief w "ci-status" '(:verdict . "green"))
    (sb-ext:without-package-locks
      (let ((s (find-symbol "TOTALLY-UNKNOWN-NAMESPACE-ZZZ" :keyword)))
        (when s (unintern s :keyword))))
    (let* ((tools (agent:make-agent-tools (list w p) :producer +p+))
           (r (%call tools "recall" "subject-namespace"
                     "totally-unknown-namespace-zzz"
                     "subject-key" "cl-llm")))
      (is (= 0 (length (json:jget r "records"))))
      (is (find-symbol "TOTALLY-UNKNOWN-NAMESPACE-ZZZ" :keyword)
          "the read resolved the namespace against the store (#61)"))))

(test recall-refuses-an-uncanonical-namespace
  "#63: the Prolog query tool printed namespaces uppercased and recall
read that spelling as an empty array -- a miss indistinguishable from
nothing recorded.  Now recall applies the write path's rule: an
uncanonical name is an error naming the string, as retrieve already
did, and nothing is interned."
  (with-stores (w p)
    (%belief w "ci-status" '(:verdict . "green"))
    (let ((tools (agent:make-agent-tools (list w p) :producer +p+)))
      (handler-case
          (progn (%call tools "recall" "subject-namespace" "DECISION"
                        "subject-key" "cl-llm")
                 (fail "an uncanonical namespace must be refused"))
        (llm:llm-tool-error (e)
          (is (search "not a canonical namespace"
                      (princ-to-string (llm:llm-error-underlying e))))))
      (is (= 0 (length (json:jget (%call tools "recall"
                                         "subject-namespace" "decision"
                                         "subject-key" "cl-llm")
                                  "records")))
          "the canonical spelling still reads as nothing recorded"))))

(test recall-of-a-malformed-timestamp-signals
  (with-stores (w p)
    (let ((tools (agent:make-agent-tools (list w p) :producer +p+)))
      (signals llm:llm-tool-error
        (llm:call-tool (%tool tools "recall")
                       (%args "subject-namespace" "repo"
                              "subject-key" "cl-llm"
                              "at" "not-a-time"))))))

(test trace-and-decisions-citing-across-the-scope
  (with-stores (w p)
    (let* ((private (%belief p "owner" '(:person . "kevin")))
           (d (mem:conclude w (list :belief +subj+ "releasable" '(:v . "yes")
                                    :standing :inferred)
                            :producer +p+ :evidence (list private)
                            :rule "r" :rule-version "1"))
           (tools (agent:make-agent-tools (list w p) :producer +p+))
           (r (%call tools "trace" "decision-id" (mem:decision-id d))))
      (is (string= "concluded" (json:jget r "outcome")))
      (is (string= "cl-llm-memory" (json:jget r "store")))
      (is (string= "r" (json:jget r "rule")))
      (let ((ev (first (coerce (json:jget r "evidence") 'list))))
        (is (string= "memory-private" (json:jget ev "store")))
        (is (string= "resolved" (json:jget ev "state")))
        (is (null (json:jget ev "changed-since"))))
      (let ((c (%call tools "decisions-citing"
                      "cite" (mem:claim-cite private))))
        (is (string= (mem:decision-id d)
                     (json:jget (first (coerce (json:jget c "decisions")
                                               'list))
                                "id")))))))

(test trace-omits-store-for-an-out-of-scope-evidence-cite
  "An evidence cite naming a store outside this tool set's scope
resolves :ABSENT; it must not be rendered with a STORE anyway -- that
would falsely suggest it was found (spec SS6)."
  (with-stores (w p)
    (let* ((private (%belief p "owner" '(:person . "kevin")))
           (d (mem:conclude w (list :belief +subj+ "releasable"
                                    '(:v . "yes") :standing :inferred)
                            :producer +p+ :evidence (list private)
                            :rule "r"))
           (tools (agent:make-agent-tools (list w) :producer +p+))
           (r (%call tools "trace" "decision-id" (mem:decision-id d)))
           (ev (first (coerce (json:jget r "evidence") 'list))))
      (is (string= "absent" (json:jget ev "state")))
      (is (not (nth-value 1 (gethash "store" ev)))))))

(test decisions-citing-orders-newest-first-across-stores
  "The newer decision -- written into the second store -- sorts first,
regardless of which store either lives in (spec SS5/SS6)."
  (with-stores (w p)
    (let* ((private (%belief p "owner" '(:person . "kevin")))
           (d1 (mem:conclude w (list :belief +subj+ "releasable"
                                     '(:v . "yes") :standing :inferred)
                             :producer +p+ :evidence (list private)
                             :rule "r1"))
           (d2 (mem:conclude p (list :belief +subj+ "deployable"
                                     '(:v . "yes") :standing :inferred)
                             :producer +p+ :evidence (list private)
                             :rule "r2"))
           (tools (agent:make-agent-tools (list w p) :producer +p+))
           (c (%call tools "decisions-citing"
                     "cite" (mem:claim-cite private)))
           (ids (map 'list (lambda (x) (json:jget x "id"))
                     (json:jget c "decisions"))))
      (is (equal (list (mem:decision-id d2) (mem:decision-id d1)) ids)))))

(test trace-of-an-unknown-id-signals
  (with-stores (w p)
    (let ((tools (agent:make-agent-tools (list w p) :producer +p+)))
      (signals llm:llm-tool-error
        (llm:call-tool (%tool tools "trace")
                       (%args "decision-id" "nope"))))))

(test conclude-writes-a-decision-into-the-write-store-citing-what-it-read
  (with-stores (w p)
    (%belief p "owner" '(:person . "kevin"))
    (let* ((tools (agent:make-agent-tools (list w p) :producer +p+))
           (r (%call tools "recall" "subject-namespace" "repo"
                     "subject-key" "cl-llm"))
           (cite (json:jget (first (coerce (json:jget r "records") 'list))
                            "cite"))
           (c (%call tools "conclude"
                     "subject-namespace" "repo" "subject-key" "cl-llm"
                     "relation" "releasable"
                     "object-namespace" "verdict" "object-key" "yes"
                     "rule" "owner-says" "rule-version" "1"
                     "evidence" (vector cite) "confidence" 0.8)))
      (is (string= "concluded" (json:jget c "outcome")))
      (is (string= "cl-llm-memory" (json:jget c "store")))
      (is (mem:cite-p (json:jget c "claim-cite")))
      (is (equalp #() (json:jget c "refusals")))
      (let ((t2 (%call tools "trace" "decision-id" (json:jget c "id"))))
        (is (string= "owner-says" (json:jget t2 "rule")))
        (is (string= cite (json:jget (first (coerce (json:jget t2 "evidence")
                                                   'list))
                                     "cite")))
        (is (string= "memory-private"
                     (json:jget (first (coerce (json:jget t2 "evidence")
                                               'list))
                                "store"))))
      (is (= 1 (length (mem:recall w +subj+ :relation "releasable"))))
      (is (null (mem:recall p +subj+ :relation "releasable"))
          "control: the private store gained nothing"))))

(test conclude-standing-defaults-to-inferred-and-is-checked
  (with-stores (w p)
    (let* ((tools (agent:make-agent-tools (list w p) :producer +p+))
           (c (%call tools "conclude"
                     "subject-namespace" "repo" "subject-key" "cl-llm"
                     "relation" "x" "object-namespace" "v" "object-key" "1"
                     "rule" "r")))
      (is (string= "concluded" (json:jget c "outcome")))
      (is (eq :inferred (st:claim-standing
                         (mem:belief-record-claim
                          (first (mem:recall w +subj+ :relation "x"))))))
      (signals llm:llm-tool-error
        (llm:call-tool (%tool tools "conclude")
                       (%args "subject-namespace" "repo" "subject-key" "cl-llm"
                              "relation" "y" "object-namespace" "v"
                              "object-key" "1" "rule" "r"
                              "standing" "searched-empty"))))))

(test a-refused-conclude-is-a-result-the-model-can-read
  "SS6: refusal is data.  A lapsed belief re-asserted inside its own
window trips the validator; no belief is written."
  (with-stores (w p)
    (gdb:with-transaction (:graph w)
      (mem:record-belief w +subj+ "ci-status" '(:verdict . "green")
                         :producer +p+ :standing :observed
                         :extent (te:make-interval
                                  (te:exact-bound (%ts "2026-01-01T00:00:00Z"))
                                  (te:exact-bound (%ts "2026-03-01T00:00:00Z"))
                                  :semantics :validity :standing :asserted)))
    (let* ((tools (agent:make-agent-tools (list w p) :producer +p+))
           (c (%call tools "conclude"
                     "subject-namespace" "repo" "subject-key" "cl-llm"
                     "relation" "ci-status" "object-namespace" "verdict"
                     "object-key" "green" "rule" "r" "standing" "observed"
                     "valid-from" "2026-02-01T00:00:00Z")))
      (is (string= "refused" (json:jget c "outcome")))
      (is (null (json:jget c "claim-cite")))
      (is (string= "subsystem"
                   (json:jget (first (coerce (json:jget c "refusals") 'list))
                              "family")))
      (is (= 1 (length (mem:recall w +subj+ :relation "ci-status"
                                   :include-retracted t)))
          "nothing new was written"))))

(test conclude-absence-writes-a-unary-decision
  (with-stores (w p)
    (let* ((tools (agent:make-agent-tools (list w p) :producer +p+))
           (c (%call tools "conclude-absence"
                     "subject-namespace" "repo" "subject-key" "cl-llm"
                     "relation" "release-date" "rule" "looked"
                     "standing" "searched-empty")))
      (is (string= "concluded" (json:jget c "outcome")))
      (let ((r (first (mem:recall w +subj+ :relation "release-date"))))
        (is (typep (mem:belief-record-claim r) 'mem:belief-unary))
        (is (eq :searched-empty (mem:belief-record-standing r)))))))

(test retract-acts-on-the-write-store-only
  (with-stores (w p)
    (let* ((own (%belief w "ci-status" '(:verdict . "green")))
           (theirs (%belief p "owner" '(:person . "kevin")))
           (tools (agent:make-agent-tools (list w p) :producer +p+))
           (r (%call tools "retract" "cite" (mem:claim-cite own))))
      (is (string= (mem:claim-cite own) (json:jget r "cite")))
      (is (stringp (json:jget r "retracted-at")))
      (is (null (mem:recall w +subj+ :relation "ci-status")))
      (signals llm:llm-tool-error
        (llm:call-tool (%tool tools "retract")
                       (%args "cite" (mem:claim-cite theirs))))
      (is (= 1 (length (mem:recall p +subj+ :relation "owner")))
          "control: the private belief stands")
      (signals (llm:llm-tool-error "already retracted")
        (llm:call-tool (%tool tools "retract")
                       (%args "cite" (mem:claim-cite own)))))))

(test retract-then-conclude-at-the-same-valid-from-is-refused
  "Review finding 1 asked whether RETRACT then CONCLUDE at the same
VALID-FROM leaves two live claims sharing one cite -- CLAIMS-TOUCHING
returns retracted claims too, and a claim's identity key (hence its
cite) survives retraction.  Verified empirically (see the fix report):
BELIEF's own :UNIQUE identity tuple is canonicalized by the same
EXTENT-SEXP-START-KEY function CLAIM-CITE uses (spacetime/claim.lisp,
DEF-CLAIM-CLASSES: \"the extent START joins both identity tuples\"), so
the engine refuses the second write outright -- a retracted claim still
holds its slot.  This locks in that safety property; RETRACT is still
made to prefer a CURRENT claim over CLAIMS-TOUCHING's first hit as
defense in depth, in case a future write path (bulk import, a schema
relaxation) ever produces a genuine collision this constraint no longer
catches."
  (with-stores (w p)
    (let* ((own (%belief w "ci-status" '(:verdict . "green")))
           (cite (mem:claim-cite own))
           (tools (agent:make-agent-tools (list w p) :producer +p+)))
      (%call tools "retract" "cite" cite)
      (let ((c (%call tools "conclude"
                      "subject-namespace" "repo" "subject-key" "cl-llm"
                      "relation" "ci-status" "object-namespace" "verdict"
                      "object-key" "green" "rule" "r"
                      "valid-from" "2026-09-01T08:00:00Z")))
        (is (string= "refused" (json:jget c "outcome")))
        (is (null (json:jget c "claim-cite")))
        (is (string= "unique"
                     (json:jget (first (coerce (json:jget c "refusals")
                                               'list))
                                "family"))))
      (is (null (mem:recall w +subj+ :relation "ci-status"))
          "nothing live survives either write"))))

(test conclude-rejects-a-noncanonical-namespace-and-writes-nothing
  "Controller ruling 2: every namespace the model supplies to a write
tool goes through the validating %KEYWORD, so a namespace that is not
[a-z0-9-]+ is a tool error, never a silent intern -- on either side of
conclude's proposal, and on conclude-absence too -- and no partial
write survives it."
  (with-stores (w p)
    (let* ((tools (agent:make-agent-tools (list w p) :producer +p+))
           (before-beliefs (st:claims-touching w 'mem:belief :repo
                                               "cl-llm" :role :subject))
           (before-traces (st:claims-by-producer w 'mem:trace +p+)))
      (signals llm:llm-tool-error
        (llm:call-tool (%tool tools "conclude")
                       (%args "subject-namespace" "Repo Name"
                              "subject-key" "cl-llm"
                              "relation" "x" "object-namespace" "v"
                              "object-key" "1" "rule" "r")))
      (signals llm:llm-tool-error
        (llm:call-tool (%tool tools "conclude")
                       (%args "subject-namespace" "repo"
                              "subject-key" "cl-llm"
                              "relation" "x" "object-namespace" "Bad NS"
                              "object-key" "1" "rule" "r")))
      (signals llm:llm-tool-error
        (llm:call-tool (%tool tools "conclude-absence")
                       (%args "subject-namespace" "Repo Name"
                              "subject-key" "cl-llm"
                              "relation" "x" "rule" "r"
                              "standing" "searched-empty")))
      (is (= (length before-beliefs)
             (length (st:claims-touching w 'mem:belief :repo "cl-llm"
                                         :role :subject)))
          "control: no belief claim was written")
      (is (= (length before-traces)
             (length (st:claims-by-producer w 'mem:trace +p+)))
          "control: no decision/trace claim was written"))))

(test conclude-signals-on-an-evidence-cite-out-of-scope
  "Controller ruling 3: a cite the model passed that CITE-STORE cannot
resolve in scope is an error, never silently charged to the write
store."
  (with-stores (w p)
    (let* ((theirs (%belief p "owner" '(:person . "kevin")))
           (tools (agent:make-agent-tools (list w) :producer +p+)))
      (signals llm:llm-tool-error
        (llm:call-tool (%tool tools "conclude")
                       (%args "subject-namespace" "repo"
                              "subject-key" "cl-llm"
                              "relation" "x" "object-namespace" "v"
                              "object-key" "1" "rule" "r"
                              "evidence" (vector (mem:claim-cite theirs)))))
      (is (null (mem:recall w +subj+ :relation "x"))
          "nothing was written"))))

(test retract-refuses-a-trace-cite-and-leaves-the-decision-standing
  "Final review critical 1: CITE-STORE resolves every registered
family, and a decision's trace vertices are visible through the query
tool, so a trace cite must not reach RETRACT-BELIEF and close a
decision's own record.  Control: a belief cite still retracts."
  (with-stores (w p)
    (let* ((own (%belief w "ci-status" '(:verdict . "green")))
           (d (mem:conclude w (list :belief +subj+ "releasable"
                                    '(:verdict . "yes")
                                    :standing :inferred)
                            :producer +p+ :rule "r"))
           (id (mem:decision-id d))
           (concluded (lambda ()
                        (find "concluded"
                              (st:claims-touching w 'mem:trace :decision
                                                  id :role :subject)
                              :key #'st:claim-relation :test #'string=)))
           (tools (agent:make-agent-tools (list w p) :producer +p+)))
      (is (string= (mem:claim-cite own)
                   (json:jget (%call tools "retract" "cite"
                                     (mem:claim-cite own))
                              "cite"))
          "control: a belief cite still retracts")
      (handler-case
          (progn (llm:call-tool
                  (%tool tools "retract")
                  (%args "cite" (mem:claim-cite (funcall concluded))))
                 (fail "a trace cite must not be retractable"))
        (llm:llm-tool-error (e)
          (is (search "only beliefs are retractable"
                      (princ-to-string (llm:llm-error-underlying e))))))
      (is-true (st:claim-current-p (funcall concluded))
               "the decision's own record still stands"))))

(defun %fabricated-cite (namespace)
  "A syntactically valid BELIEF cite over NAMESPACE that names no claim.
Field order is CLAIM-IDENTITY-KEY's: producer, subject namespace and
key, object namespace and key, relation, extent start."
  (concatenate 'string "cl-llm.memory::belief|claude-code/test|:"
               namespace "|k|:verdict|yes|r"
               "|((9680 28800 0) (9680 28800 0))"))

(test decisions-citing-refuses-a-noncanonical-namespace-in-a-cite
  "Final review important 3: SPLIT-CITE interned whatever a model sent.
It now applies the write path's rule -- validate as canonical, then
intern -- so an uncanonical namespace is an argument error and mints
nothing unrecoverable."
  (with-stores (w p)
    (let ((tools (agent:make-agent-tools (list w p) :producer +p+)))
      (signals llm:llm-tool-error
        (llm:call-tool (%tool tools "decisions-citing")
                       (%args "cite" (%fabricated-cite "zzz fab"))))
      (is (null (find-symbol "ZZZ FAB" :keyword))
          "control: the uncanonical namespace was never interned"))))

(test decisions-citing-a-canonical-unknown-namespace-is-an-empty-array
  "The other half of the rule: a canonical namespace nothing was
recorded under parses, and the answer is \"no decisions\", not an
error -- a fresh image must be able to trace a decision whose evidence
namespace it has not read a claim under yet.  Canonical names may be
interned by design (bounded growth, as on the write path), so nothing
here asserts about interning."
  (with-stores (w p)
    (let* ((tools (agent:make-agent-tools (list w p) :producer +p+))
           (r (%call tools "decisions-citing"
                     "cite" (%fabricated-cite "zzzcanonical"))))
      (is (= 0 (length (json:jget r "decisions")))))))

(test trace-names-the-store-the-decision-resolved-against
  "Final review important 2: one belief recorded identically in both
stores has one cite, so the cite -> store cache and the scope-order
fallback can both answer with the wrong half.  TRACE resolves each
evidence cite against the store the decision named, and the tool
renders that store, not a cache's."
  (with-stores (w p)
    (let* ((in-w (%belief w "ci-status" '(:verdict . "green")))
           (in-p (%belief p "ci-status" '(:verdict . "green")))
           (cite (mem:claim-cite in-p))
           (d (mem:conclude w (list :belief +subj+ "releasable"
                                    '(:verdict . "yes")
                                    :standing :inferred)
                            :producer +p+
                            :evidence (list (cons cite "memory-private"))
                            :rule "r"))
           (tools (agent:make-agent-tools (list w p) :producer +p+)))
      (is (string= cite (mem:claim-cite in-w))
          "control: one cite names the copy in either store")
      (is (string= "cl-llm-memory"
                   (mem:store-name
                    (agent:cite-store
                     (agent:make-scope (list w p) :producer +p+) cite)))
          "control: resolving the cite by scope order finds the working
copy -- the answer TRACE must not use")
      ;; RETRIEVE collapses the two copies and caches cite -> the first
      ;; store, which is exactly the wrong half here.
      (%call tools "retrieve" "query" "q"
             "endpoints" (vector "repo:cl-llm"))
      (let* ((r (%call tools "trace" "decision-id" (mem:decision-id d)))
             (ev (first (coerce (json:jget r "evidence") 'list))))
        (is (string= "memory-private" (json:jget ev "store")))
        (is (string= "resolved" (json:jget ev "state")))))))

(test recall-renders-a-cross-store-successor-with-its-store
  "S6b SS4 JSON: scope (P W) with W the write store; P more trusted and
newer: the W row is not current and its superseded-by is an object
naming P's cite and store."
  (with-stores (w p)
    (%belief w "ci-status" '(:verdict . "green"))
    (%belief p "ci-status" '(:verdict . "red")
             :start "2026-09-02T08:00:00Z")
    (let* ((tools (agent:make-agent-tools (list p w) :write-store w
                                          :producer +p+))
           (r (%call tools "recall" "subject-namespace" "repo"
                     "subject-key" "cl-llm"))
           (rows (coerce (json:jget r "records") 'list))
           (green (find "cl-llm-memory" rows
                        :key (lambda (x) (json:jget x "store"))
                        :test #'string=)))
      (is (= 2 (length rows)))
      (is (eq nil (json:jget green "current")))
      (is (string= "memory-private"
                   (json:jget green "superseded-by" "store")))
      (is (mem:cite-p (json:jget green "superseded-by" "cite"))))))

(test recall-does-not-move-the-cite-cache-so-retract-still-works
  "S6b SS6 (#48): both stores hold one cite; scope (W P), write store
W.  After RECALL, which sees both copies, RETRACT on the cite acts on
W's copy -- NOTE-CITE is first-wins and CITE-STORE scans first-in-scope,
so the cache and the scan agree.  The control: retract in the reversed
scope (P W), write store W, is refused by name because P's copy resolves
first."
  (with-stores (w p)
    (let* ((cw (%belief w "ci-status" '(:verdict . "green")))
           (cite (mem:claim-cite cw)))
      (%belief p "ci-status" '(:verdict . "green"))
      (let* ((scope (agent:make-scope (list w p) :write-store w
                                      :producer +p+))
             (tools (agent:make-memory-tools scope)))
        (%call tools "recall" "subject-namespace" "repo"
               "subject-key" "cl-llm")
        (is (eq w (gethash cite (agent::scope-cites scope)))
            "the cache itself holds W")
        (is (eq w (agent:cite-store scope cite))
            "the cache names the first store after recall")
        (%call tools "retract" "cite" cite)
        (is (not (st:claim-current-p
                  (mem:belief-record-claim
                   (first (mem:recall w +subj+ :include-retracted t)))))
            "W's copy is retracted")
        (is (st:claim-current-p
             (mem:belief-record-claim (first (mem:recall p +subj+))))
            "P's copy is untouched"))
      (let* ((scope (agent:make-scope (list p w) :write-store w
                                      :producer +p+))
             (tools (agent:make-memory-tools scope)))
        (%call tools "recall" "subject-namespace" "repo"
               "subject-key" "cl-llm")
        (signals llm:llm-tool-error
          (%call tools "retract" "cite" cite)
          "control: P resolves first and is not writable")))))

(test make-scope-refuses-what-check-scope-refuses
  "S6b SS3: MAKE-SCOPE delegates the store-list checks; a repeated
store is a SCOPE-ERROR whose message names it."
  (with-stores (w p)
    (signals agent:scope-error
      (agent:make-scope (list w w) :producer +p+))
    (handler-case (agent:make-scope (list w w) :producer +p+)
      (agent:scope-error (c)
        (is (search "appears twice" (princ-to-string c)))))
    (is (agent:make-scope (list w p) :producer +p+) "control")))

(test decisions-citing-tool-carries-the-store-and-trace-tool-finds-it
  "S6b SS7 (#47): a decision held only by P is listed with its store
and traced through the scope; the conclude result carries an epoch."
  (with-stores (w p)
    (let* ((e (%belief p "ci-status" '(:verdict . "green")))
           (cite (mem:claim-cite e))
           (d (mem:conclude p (list :belief +subj+ "releasable"
                                    '(:v . "yes") :standing :inferred)
                            :producer +p+ :evidence (list e) :rule "r"))
           (tools (agent:make-agent-tools (list w p) :producer +p+))
           (listed (coerce (json:jget (%call tools "decisions-citing"
                                             "cite" cite)
                                      "decisions")
                           'list))
           (traced (%call tools "trace" "decision-id" (mem:decision-id d))))
      (is (= 1 (length listed)))
      (is (string= "memory-private" (json:jget (first listed) "store")))
      (is (string= "memory-private" (json:jget traced "store")))
      (is (string= "concluded" (json:jget traced "outcome")))
      (is (integerp (json:jget traced "epoch")))
      (let ((out (%call tools "conclude"
                        "subject-namespace" "repo" "subject-key" "cl-llm"
                        "relation" "shippable" "object-namespace" "v"
                        "object-key" "yes" "rule" "r"
                        "evidence" (vector cite))))
        (is (integerp (json:jget out "epoch")))))))

(test conclude-tool-refuses-a-higher-trust-conflict-by-name
  "S6b SS5 (#50): through the tool, scope (P W) write W, P's prior
governs: the result is a refusal whose refusals name the scope-conflict
family, the cite and the store."
  (with-stores (w p)
    (let* ((prior (%belief p "ci-status" '(:verdict . "green")))
           (tools (agent:make-agent-tools (list p w) :write-store w
                                          :producer +p+))
           (out (%call tools "conclude"
                       "subject-namespace" "repo" "subject-key" "cl-llm"
                       "relation" "ci-status" "object-namespace" "verdict"
                       "object-key" "red" "rule" "r"
                       "valid-from" "2026-09-02T08:00:00Z"))
           (refusals (coerce (json:jget out "refusals") 'list)))
      (is (string= "refused" (json:jget out "outcome")))
      (is (= 1 (length refusals)))
      (is (string= "scope-conflict" (json:jget (first refusals) "family")))
      (is (search (mem:claim-cite prior)
                  (json:jget (first refusals) "text")))
      (is (search "memory-private" (json:jget (first refusals) "text"))))))

(test trace-tool-names-its-axis-and-a-cross-store-supersession
  "S6b SS7 (#53): through the tool, a clocked scope resolves the
decision's cites at its commit epoch -- \"axis\" is \"epoch\" -- and
evidence superseded from a more trusted store reads
\"changed-since\": \"superseded\" with \"superseded-by\" naming the
successor's cite and store.  Control: the reversed scope, where the
successor is the less trusted store and may not supersede."
  (with-stores (w p)
    (let* ((green (%belief w "ci-status" '(:verdict . "green")))
           (d (mem:conclude w (list :belief +subj+ "releasable"
                                    '(:v . "yes") :standing :inferred)
                            :producer +p+ :evidence (list green)
                            :rule "r"))
           (red (%belief p "ci-status" '(:verdict . "red")
                         :start "2026-09-02T08:00:00Z"))
           (pw (agent:make-agent-tools (list p w) :write-store w
                                       :producer +p+))
           (wp (agent:make-agent-tools (list w p) :producer +p+))
           (r (%call pw "trace" "decision-id" (mem:decision-id d)))
           (ev (first (coerce (json:jget r "evidence") 'list))))
      (is (string= "epoch" (json:jget r "axis")))
      (is (string= "cl-llm-memory" (json:jget ev "store")))
      (is (string= "superseded" (json:jget ev "changed-since")))
      (is (string= (mem:claim-cite red)
                   (json:jget ev "superseded-by" "cite")))
      (is (string= "memory-private"
                   (json:jget ev "superseded-by" "store")))
      (let ((ev2 (first (coerce (json:jget
                                 (%call wp "trace" "decision-id"
                                        (mem:decision-id d))
                                 "evidence")
                                'list))))
        (is (null (json:jget ev2 "changed-since"))
            "control: P is less trusted; it may not supersede")
        (is (null (json:jget ev2 "superseded-by")))))))

(test recall-reads-a-namespace-this-image-never-interned
  "#61: %FIND-KEYWORD asked FIND-SYMBOL on the keyword package, which
tests this image and not the store, so a cold process -- MCP solo mode
runs one per session -- recalled nothing an earlier process wrote.
The cold process is simulated whole: the write store is closed, the
namespace keyword uninterned, and the store reopened from disk.  An
UNINTERN alone would not do -- the live index holds the very symbol
the write interned, so the read would miss for a second reason."
  (with-stores (w p)
    (let ((dir (gdb:location w))
          (clock (gdb:graph-system-clock w))
          (cold nil))
      (gdb:with-transaction (:graph w)
        (mem:record-belief w (cons (intern "COLD-NS-61" :keyword) "k")
                           "ci-status" '(:verdict . "green")
                           :producer +p+ :standing :observed
                           :extent (%open-from "2026-09-01T08:00:00Z")))
      (gdb:close-graph w)
      (sb-ext:without-package-locks
        (unintern (find-symbol "COLD-NS-61" :keyword) :keyword))
      (is (null (find-symbol "COLD-NS-61" :keyword))
          "control: the keyword is gone from the image")
      (unwind-protect
           (progn
             (setf cold (gdb:open-graph :cl-llm-memory dir
                                        :buffer-pool-size 1000
                                        :system-clock clock))
             (let* ((tools (agent:make-agent-tools (list cold p)
                                                   :producer +p+))
                    (r (%call tools "recall" "subject-namespace"
                              "cold-ns-61" "subject-key" "k"))
                    (records (json:jget r "records")))
               (is (= 1 (length records)))
               (is (mem:cite-p (json:jget (elt records 0) "cite")))))
        (when cold (ignore-errors (gdb:close-graph cold)))))))

;;; --- a link (#110) ------------------------------------------------------

;; A kind of thing, so a (:tool-thing . KEY) end has a node.
(st:def-source tool-thing :cl-llm-memory
    ((thing-key :initarg :thing-key))
  :identity     (:namespace :tool-thing :key-slot thing-key)
  :space        :none
  :time         :none
  :attribution  :none
  :sensitivity  (:class :public)
  :registration :none
  :indexed-text :none)

(test recall-gives-a-links-object
  "A belief stored as a link is recalled with its object, as a
property is."
  (with-stores (w p)
    (declare (ignorable p))
    (mem:declare-link-relation "tool-runs")
    (gdb:with-transaction (:graph w)
      (make-tool-thing :graph w :thing-key "a")
      (make-tool-thing :graph w :thing-key "b")
      (mem:record-belief w '(:tool-thing . "a") "tool-runs"
                         '(:tool-thing . "b")
                         :producer +p+ :standing :observed))
    (let* ((tools (agent:make-agent-tools (list w) :producer +p+))
           (r (%call tools "recall" "subject-namespace" "tool-thing"
                     "subject-key" "a"))
           (records (json:jget r "records")))
      (is (= 1 (length records)))
      (is (string= "b" (json:jget (elt records 0) "object" "key")))
      (is (string= "tool-thing"
                   (json:jget (elt records 0) "object" "namespace"))))))
