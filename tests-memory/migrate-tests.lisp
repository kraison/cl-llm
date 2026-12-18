;;;; tests-memory/migrate-tests.lisp -- the store's migration steps
;;;; (#112): a store written before #111 moves to #111's forms.

(in-package #:cl-llm.memory/tests)
(in-suite :cl-llm-memory)

(defun %call-with-migrate-store (fn)
  "A store in scratch dirs, handing FN a one-element list holding the
graph and the directory, so a test may close and reopen it (#112)."
  (let* ((stamp (format nil "~a-~a" (get-internal-real-time)
                        (random 1000000)))
         (dir (format nil "/tmp/cl-llm-migrate-~a/" stamp))
         (gdb:*system-directory*
           (format nil "/tmp/cl-llm-migrate-sys-~a/" stamp))
         (cell (list (gdb:make-graph :cl-llm-memory dir
                                     :buffer-pool-size 1000))))
    (unwind-protect (funcall fn cell dir)
      (ignore-errors (gdb:close-graph (car cell)))
      (ignore-errors (uiop:delete-directory-tree
                      (pathname dir) :validate t))
      (ignore-errors (uiop:delete-directory-tree
                      (pathname gdb:*system-directory*)
                      :validate t :if-does-not-exist :ignore)))))

(defmacro with-migrate-store ((g dir) &body body)
  `(%call-with-migrate-store
    (lambda (cell dir)
      (symbol-macrolet ((,g (car cell)))
        ,@body))))

(defun %store-banner-entries (g key entries)
  "Copy banner KEY of G with each (NAME . VALUE) stored entry pushed
onto its data, and save it: a store written before #111 holds them
(#112)."
  (let ((node (first (gdb:index-lookup g 'mem:memory-banner
                                       'mem:bn-key key))))
    (gdb:with-transaction (:graph g)
      (let ((c (gdb:copy node)))
        (dolist (entry entries)
          (push (cons (intern (car entry) '#:cl-llm.memory) (cdr entry))
                (gdb:data c)))
        (gdb:save c)))
    node))

(defun %banner-node (g key)
  (first (gdb:index-lookup g 'mem:memory-banner 'mem:bn-key key)))

(defun %golden-banner-rows ()
  (with-open-file (in (%banner-golden-path))
    (let ((*read-eval* nil)) (read in))))

(defun %migration-names (record)
  "The step names RECORD carries as done (#112)."
  (mapcar (lambda (row) (if (consp row) (car row) row))
          (getf record :done)))

(defun %drop-migration-steps (dir names)
  "Rewrite DIR's store record without NAMES: a store made before those
steps were declared (#112)."
  (let ((record (gdb:read-store-migration-record dir)))
    (setf (getf record :done)
          (remove-if (lambda (row)
                       (member (if (consp row) (car row) row) names
                               :test #'string=))
                     (getf record :done)))
    (gdb:write-store-migration-record dir record)))

(test mig-steps-are-declared-in-order
  "The banner step follows the engine's link claims and runs before
serving; the vector step runs after serving (#112)."
  (let ((order (gdb:store-migration-order)))
    (labels ((step-entry (name)
               (find name order :key #'gdb::store-migration-name
                     :test #'string=)))
      (let ((link (position "graph-db.spacetime/link-claims" order
                            :key #'gdb::store-migration-name
                            :test #'string=))
            (banner (position "cl-llm.memory/banner-links" order
                              :key #'gdb::store-migration-name
                              :test #'string=)))
        (is-true link)
        (is-true banner)
        (is (< link banner))
        (is (eq :before-serving
                (gdb::store-migration-phase
                 (step-entry "cl-llm.memory/banner-links"))))
        (is (eq :after-serving
                (gdb::store-migration-phase
                 (step-entry "cl-llm.memory/endpoint-vectors"))))))))

(test mig-a-graph-without-memory-types-is-not-pending
  "A graph with no memory types answers false to both checks, without
an error (#112, review focus 1)."
  (let* ((stamp (format nil "~a-~a" (get-internal-real-time)
                        (random 1000000)))
         (dir (format nil "/tmp/cl-llm-migrate-none-~a/" stamp))
         (gdb:*system-directory*
           (format nil "/tmp/cl-llm-migrate-none-sys-~a/" stamp))
         (g (gdb:make-graph :mig-empty dir :buffer-pool-size 1000)))
    (unwind-protect
         (progn
           (is-false (mem::banner-links-pending-p g))
           (is-false (mem::endpoint-vectors-pending-p g)))
      (ignore-errors (gdb:close-graph g))
      (ignore-errors (uiop:delete-directory-tree
                      (pathname dir) :validate t))
      (ignore-errors (uiop:delete-directory-tree
                      (pathname gdb:*system-directory*)
                      :validate t :if-does-not-exist :ignore)))))

(test mig-an-old-store-without-memory-types-opens
  "A store with no memory types, whose record lacks both steps, opens
plainly: neither check is pending (#112)."
  (let* ((stamp (format nil "~a-~a" (get-internal-real-time)
                        (random 1000000)))
         (dir (format nil "/tmp/cl-llm-migrate-old-~a/" stamp))
         (gdb:*system-directory*
           (format nil "/tmp/cl-llm-migrate-old-sys-~a/" stamp))
         (g (gdb:make-graph :mig-old-store dir :buffer-pool-size 1000)))
    (unwind-protect
         (progn
           (gdb:close-graph g)
           (%drop-migration-steps
            dir '("cl-llm.memory/banner-links"
                  "cl-llm.memory/endpoint-vectors"))
           (setf g (gdb:open-graph :mig-old-store dir
                                   :buffer-pool-size 1000))
           (is-false (mem::banner-links-pending-p g))
           (is-false (mem::endpoint-vectors-pending-p g)))
      (ignore-errors (gdb:close-graph g))
      (ignore-errors (uiop:delete-directory-tree
                      (pathname dir) :validate t))
      (ignore-errors (uiop:delete-directory-tree
                      (pathname gdb:*system-directory*)
                      :validate t :if-does-not-exist :ignore)))))

(test mig-a-fresh-store-records-both-steps
  "A store made now records both steps; closing and reopening it
signals nothing (#112)."
  (with-migrate-store (g dir)
    (let ((names (%migration-names
                  (gdb:read-store-migration-record dir))))
      (is (member "cl-llm.memory/banner-links" names :test #'string=))
      (is (member "cl-llm.memory/endpoint-vectors" names :test #'string=)))
    (gdb:close-graph g)
    (setf g (gdb:open-graph :cl-llm-memory dir :buffer-pool-size 1000))))

(test mig-old-banner-moves
  "A store's banners lose their stored BN-NOTE and BN-LINK entries,
the text's link becomes the belief, and a second run writes nothing
(#112, review focus 4)."
  (with-two-stores (g b)
    (declare (ignore b))
    (%capture-banners-fixture g)
    (%store-banner-entries g "stale#1"
                           '(("BN-NOTE" . "stale")
                             ("BN-LINK" . "hosts-now")))
    (%store-banner-entries g "update#1"
                           '(("BN-NOTE" . "update")
                             ("BN-LINK" . "")))
    (is-true (mem::banner-links-pending-p g))
    (let ((versions (length (%banner-link-beliefs
                             g "stale#1" :include-retracted t))))
      (multiple-value-bind (done counts) (mem::move-banner-links g)
        (is-true done)
        (is (equal '(:banners 2 :links 1) counts)))
      (dolist (key '("stale#1" "update#1"))
        (let ((node (%banner-node g key)))
          (is (null (%stored-entry node "BN-NOTE")))
          (is (null (%stored-entry node "BN-LINK")))))
      (is-false (mem::banner-links-pending-p g))
      (is (equal (%golden-banner-rows)
                 (mem:banner-listing g (%banner-fixture-dir))))
      (let ((rs (%banner-link-beliefs g "stale#1")))
        (is (= 1 (length rs)))
        (is (string= "hosts-now"
                     (st:claim-object-key
                      (mem:belief-record-claim (first rs))))))
      (is (= versions (length (%banner-link-beliefs
                               g "stale#1" :include-retracted t))))
      (multiple-value-bind (done counts) (mem::move-banner-links g)
        (is-true done)
        (is (equal '(:banners 0 :links 0) counts)))
      (is (= versions (length (%banner-link-beliefs
                               g "stale#1" :include-retracted t))))
      (is (equal (%golden-banner-rows)
                 (mem:banner-listing g (%banner-fixture-dir)))))))

(test mig-many-banners-finish
  "More banners than LIMIT still finish: each batch drops at least one,
and no banner keeps an entry (#112)."
  (with-two-stores (g b)
    (declare (ignore b))
    (%capture-banners-fixture g)
    (let ((keys (loop for row in (%golden-banner-rows)
                      collect (format nil "~a#~a"
                                      (first row) (second row)))))
      (dolist (key keys)
        (%store-banner-entries g key
                               '(("BN-NOTE" . "note")
                                 ("BN-LINK" . "link"))))
      (%drop-migration-steps
       (gdb:location g)
       '("cl-llm.memory/banner-links"
         "cl-llm.memory/endpoint-vectors"))
      (multiple-value-bind (done counts)
          (mem::move-banner-links g :limit 1)
        (is-true done)
        (is (= (length keys) (getf counts :banners))))
      (dolist (key keys)
        (let ((node (%banner-node g key)))
          (is (null (%stored-entry node "BN-NOTE")))
          (is (null (%stored-entry node "BN-LINK"))))))))

(test mig-a-drop-that-keeps-its-entries-signals
  "A drop that leaves the entries fails the step, by batch and at the
end, instead of spinning or reporting done (#112)."
  (with-two-stores (g b)
    (declare (ignore b))
    (%capture-banners-fixture g)
    (dolist (key '("stale#1" "update#1"))
      (%store-banner-entries g key '(("BN-NOTE" . "n")
                                     ("BN-LINK" . "l"))))
    (let ((old (fdefinition 'gdb:drop-stored-slots)))
      (unwind-protect
           (progn
             (setf (fdefinition 'gdb:drop-stored-slots)
                   (lambda (node names &key graph)
                     (declare (ignore names graph))
                     node))
             (signals error (mem::move-banner-links g :limit 1))
             (signals error (mem::move-banner-links g)))
        (setf (fdefinition 'gdb:drop-stored-slots) old)))))

(test mig-a-banner-without-entries-counts-zero
  "A banner with no stored entries counts zero for the link, not an
error (#112)."
  (with-two-stores (g b)
    (declare (ignore b))
    (%capture-banners-fixture g)
    (let ((id (gdb:id (%banner-node g "stale#1"))))
      (is (= 0 (gdb:with-transaction (:graph g)
                 (mem::%move-one-banner g id)))))))

(test mig-stale-link-follows-the-text
  "A stored BN-LINK that the text no longer names does not revive: the
belief follows the text (#112, review focus 2)."
  (with-two-stores (g b)
    (declare (ignore b))
    (%capture-banners-fixture g)
    (%store-banner-entries g "stale#1" '(("BN-LINK" . "no-such-note")))
    (mem::move-banner-links g)
    (let ((rs (%banner-link-beliefs g "stale#1")))
      (is (= 1 (length rs)))
      (is (string= "hosts-now"
                   (st:claim-object-key
                    (mem:belief-record-claim (first rs))))))))

(test mig-a-removed-banner-gets-no-link
  "A banner the file no longer carries loses its entries and gets no
LINKS-TO, though its stored BN-LINK names one (#112, review focus 3)."
  (let ((dir (%copy-banner-fixture-to-temp)))
    (unwind-protect
         (with-two-stores (g b)
           (declare (ignore b))
           (mem:capture-memory-dir g dir :producer +p+)
           (%remove-banner-from-file (merge-pathnames "superseded.md" dir)
                                     1 "2026-07-23T10:00:00Z")
           (mem:capture-memory-dir g dir :producer +p+)
           (%store-banner-entries g "superseded#1"
                                  '(("BN-NOTE" . "superseded")
                                    ("BN-LINK" . "android-sqlite-peer")))
           (mem::move-banner-links g)
           (let ((node (%banner-node g "superseded#1")))
             (is (null (%stored-entry node "BN-NOTE")))
             (is (null (%stored-entry node "BN-LINK"))))
           (is (null (%banner-link-beliefs g "superseded#1"))))
      (uiop:delete-directory-tree (pathname dir) :validate t))))

(test mig-open-refuses-then-migrates
  "A store made before the steps refuses a plain open; :MIGRATE runs
the banner step and a later plain open signals nothing (#112)."
  (with-migrate-store (g dir)
    ;; The node cache hides what a fresh read sees (#112).
    (let ((graph-db::*cache-enabled* nil))
      (%capture-banners-fixture g)
      (%store-banner-entries g "stale#1"
                             '(("BN-NOTE" . "stale")
                               ("BN-LINK" . "hosts-now")))
      (is-true (mem::banner-links-pending-p g))
      (gdb:close-graph g)
      ;; Close first: CLOSE-GRAPH stamps the record this store's steps
      ;; are done (#112).
      (%drop-migration-steps dir '("cl-llm.memory/banner-links"
                                   "cl-llm.memory/endpoint-vectors"))
      (signals gdb:store-migration-pending
        (gdb:open-graph :cl-llm-memory dir :buffer-pool-size 1000))
      (setf g (gdb:open-graph :cl-llm-memory dir :buffer-pool-size 1000
                              :if-migration-pending :migrate
                              :migration-backup
                              (merge-pathnames
                               "migration-backup/" gdb:*system-directory*)))
      (is (null (%stored-entry (%banner-node g "stale#1") "BN-NOTE")))
      (is (null (%stored-entry (%banner-node g "stale#1") "BN-LINK")))
      (is (equal (%golden-banner-rows)
                 (mem:banner-listing g (%banner-fixture-dir))))
      (gdb:close-graph g)
      (setf g (gdb:open-graph :cl-llm-memory dir
                              :buffer-pool-size 1000)))))

(defun %mig-vector-edges (g ev)
  "EV's live VECTOR-OF edges in G (#112)."
  (remove-if #'gdb:deleted-p
             (gdb:outgoing-edges ev :graph g :edge-type 'mem:vector-of)))

(test mig-unlinked-vectors-are-linked
  "A vector touched before its note's node exists is linked once the
note arrives; a value endpoint's keeps no edge, and a second run
writes none (#112, review focus 5)."
  (with-two-stores (g b)
    (declare (ignore b))
    (gdb:with-transaction (:graph g)
      (mem:record-belief g '(:memory-note . "plain") "is"
                         '(:value . "1")
                         :producer +p+ :standing :observed
                         :extent (%open-from (%ts "2026-01-01T00:00:00Z"))))
    (gdb:with-transaction (:graph g)
      (mem::make-memory-note :graph g :note-name "plain"
                             :note-description "" :note-type ""
                             :note-modified "2026-01-01T00:00:00Z"
                             :note-body ""))
    (is-true (mem::endpoint-vectors-pending-p g))
    ;; The step is one a store made before #112 lacks: a store made now
    ;; records it done, so drop it as an older store's record would be.
    (%drop-migration-steps (gdb:location g)
                           '("cl-llm.memory/endpoint-vectors"))
    (gdb:migrate-store g)
    (let ((ev (mem:endpoint-vector-of g :memory-note "plain")))
      (is (= 1 (length (%mig-vector-edges g ev)))
          "the note's vector has its edge"))
    (let ((ev (mem:endpoint-vector-of g :value "1")))
      (is-true ev)
      (is (null (mem:endpoint-vector-node ev)))
      (is (null (%mig-vector-edges g ev))))
    (is-false (mem::endpoint-vectors-pending-p g))
    (gdb:migrate-store g)
    (let ((ev (mem:endpoint-vector-of g :memory-note "plain")))
      (is (= 1 (length (%mig-vector-edges g ev)))
          "a second run leaves one edge"))))

(test mig-vectors-in-batches
  "More unlinked vectors than LIMIT are all linked, one call a batch
(#112)."
  (with-two-stores (g b)
    (declare (ignore b))
    (dolist (name '("one" "two" "three"))
      (gdb:with-transaction (:graph g)
        (mem:record-belief g (cons :memory-note name) "is"
                           '(:value . "1")
                           :producer +p+ :standing :observed
                           :extent (%open-from
                                    (%ts "2026-01-01T00:00:00Z")))))
    (gdb:with-transaction (:graph g)
      (dolist (name '("one" "two" "three"))
        (mem::make-memory-note :graph g :note-name name
                               :note-description "" :note-type ""
                               :note-modified "2026-01-01T00:00:00Z"
                               :note-body "")))
    (multiple-value-bind (done counts)
        (mem::link-all-endpoint-vectors g :limit 1)
      (is-true done)
      (is (= 3 (getf counts :vectors))))
    (dolist (name '("one" "two" "three"))
      (let ((ev (mem:endpoint-vector-of g :memory-note name)))
        (is (= 1 (length (%mig-vector-edges g ev))) "~a linked" name)))
    (is-false (mem::endpoint-vectors-pending-p g))))
