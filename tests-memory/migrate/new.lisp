;;;; Image two of tests-memory/migrate-across-versions.sh: this library
;;;; opens image one's store, migrates it, and reads what it wrote
;;;; (#112).

(require :asdf)
(load "~/quicklisp/setup.lisp")
(dolist (dir (reverse (uiop:split-string
                       (or (uiop:getenv "MIGRATE_REGISTRY") "")
                       :separator ":")))
  (when (plusp (length dir))
    (push (uiop:ensure-directory-pathname dir) asdf:*central-registry*)))
(let ((*standard-output* (make-broadcast-stream))
      (*error-output* (make-broadcast-stream)))
  (ql:quickload :cl-llm/memory :silent t))

(defpackage #:migrate-image
  (:use #:cl)
  (:local-nicknames (#:mem #:cl-llm.memory) (#:gdb #:graph-db)
                    (#:st #:graph-db.spacetime)
                    (#:te #:temporal-extent)))
(in-package #:migrate-image)

(defparameter *failures* 0)

(defmacro check (what form)
  `(let ((ok (handler-case ,form
               (error (e) (format t "~&     ~a: ~a~%" (type-of e) e)
                 nil))))
     (format t "~&~:[FAIL~;ok  ~] ~a~%" ok ,what)
     (unless ok (incf *failures*))))

(defun dir (name)
  (uiop:ensure-directory-pathname (uiop:getenv name)))

(defparameter *root* (dir "MIGRATE_DIR"))

(defun same-tree-p (a b)
  (string= (namestring (uiop:ensure-directory-pathname (truename a)))
           (namestring (uiop:ensure-directory-pathname (truename b)))))

(defun check-source (system expected)
  (let ((found (asdf:system-source-directory (asdf:find-system system))))
    (format t "~&migrate image: ~a at ~a~%" system (namestring found))
    (unless (same-tree-p found expected)
      (format t "~&FAIL image: ~a loaded from ~a, not ~a~%"
              system (namestring found) (namestring expected))
      (incf *failures*))))

(defun pending (thunk)
  "The message THUNK's STORE-MIGRATION-PENDING carries, or NIL."
  (handler-case (progn (funcall thunk) nil)
    (gdb:store-migration-pending (c) (princ-to-string c))))

(defun old-listing ()
  (with-open-file (in (merge-pathnames "listing.sexp" *root*))
    (let ((*read-eval* nil)) (read in))))

(defun banner-entry-p (node)
  "True when NODE holds a stored BN-NOTE or BN-LINK entry.  Read BN-KEY
first: a node's data loads lazily (#112)."
  (mem:bn-key node)
  (some (lambda (entry)
          (and (consp entry)
               (member (symbol-name (car entry)) '("BN-NOTE" "BN-LINK")
                       :test #'string=)))
        (gdb:data node)))

(defun any-banner-entry-p (graph)
  (block found
    (gdb:map-vertices (lambda (node)
                        (when (banner-entry-p node)
                          (return-from found t)))
                      graph :vertex-type 'mem:memory-banner)
    nil))

(defun finish ()
  (format t "~&~:[migrate image: FAILED (~d)~;migrate image: ok~]~%"
          (zerop *failures*) *failures*)
  (uiop:quit (if (zerop *failures*) 0 1)))

(check-source :graph-db (dir "MIGRATE_EXPECT_GRAPH_DB"))
(check-source :cl-llm (dir "MIGRATE_EXPECT_CL_LLM"))
(setf gdb:*system-directory* (dir "MIGRATE_SYS"))
;; An application declares its links before opening a store (#110).
(mem:declare-link-relation "relates-to")
(let* ((store (dir "MIGRATE_STORE"))
       (fixture (dir "MIGRATE_FIXTURE"))
       (expected (old-listing))
       (g nil))
  (unwind-protect
       (progn
         (let ((msg (pending
                     (lambda ()
                       (gdb:open-graph :cl-llm-memory store
                                       :buffer-pool-size 1000)))))
           (check "a plain open refuses the old store, naming both steps"
                  (and msg
                       (search "graph-db.spacetime/link-claims" msg)
                       (search "cl-llm.memory/banner-links" msg))))
         (setf g (gdb:open-graph
                  :cl-llm-memory store :buffer-pool-size 1000
                  :if-migration-pending :migrate
                  :migration-backup
                  (merge-pathnames "backup/" (dir "MIGRATE_SYS"))))
         (check "the banners list as image one listed them"
                (equal expected (mem:banner-listing g fixture)))
         (check "no banner holds a BN-NOTE or BN-LINK entry"
                (not (any-banner-entry-p g)))
         (check "the relation declared a link is still read"
                (let ((rs (mem:recall g '(:memory-note . "plain")
                                      :relation "relates-to")))
                  (and (= 1 (length rs))
                       (string= "update"
                                (st:claim-object-key
                                 (mem:belief-record-claim (first rs)))))))
         (gdb:migrate-store g)
         (check "the note's vector has its VECTOR-OF edge"
                (let ((ev (mem:endpoint-vector-of g :memory-note
                                                  "plain")))
                  (and ev
                       (mem:endpoint-vector-node ev)
                       (string= "plain"
                                (mem:note-name
                                 (mem:endpoint-vector-node ev))))))
         (check "the value endpoint's vector keeps no edge"
                (let ((ev (mem:endpoint-vector-of g :value "v")))
                  (and ev
                       (null (mem:endpoint-vector-node ev))
                       (null (gdb:outgoing-edges
                              ev :graph g :edge-type 'mem:vector-of)))))
         (gdb:close-graph g)
         (setf g nil)
         (check "a plain reopen signals nothing"
                (null (pending
                       (lambda ()
                         (setf g (gdb:open-graph :cl-llm-memory store
                                                 :buffer-pool-size
                                                 1000))))))
         (check "a reopen leaves neither cl-llm step pending"
                (and g
                     (not (mem::banner-links-pending-p g))
                     (not (mem::endpoint-vectors-pending-p g)))))
    (when g (ignore-errors (gdb:close-graph g)))))
(finish)
