;;;; Image one of tests-memory/migrate-across-versions.sh: the store as
;;;; the library before #111 wrote it, on the engine of its day (#112).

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
(defparameter +p+ "claude-code/test")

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

(defun from (text)
  (te:make-interval (te:exact-bound (local-time:parse-timestring text))
                    (te:unknown-bound)
                    :semantics :validity :standing :asserted))

(defun finish ()
  (format t "~&~:[migrate image: FAILED (~d)~;migrate image: ok~]~%"
          (zerop *failures*) *failures*)
  (uiop:quit (if (zerop *failures*) 0 1)))

(check-source :graph-db (dir "MIGRATE_EXPECT_GRAPH_DB"))
(check-source :cl-llm (dir "MIGRATE_EXPECT_CL_LLM"))
(setf gdb:*system-directory* (dir "MIGRATE_SYS"))
(let* ((store (dir "MIGRATE_STORE"))
       (fixture (dir "MIGRATE_FIXTURE"))
       (g (gdb:make-graph :cl-llm-memory store :buffer-pool-size 1000)))
  (unwind-protect
       (progn
         (check "the old library captures the banners fixture"
                (plusp (mem:capture-memory-dir g fixture :producer +p+)))
         ;; Vectors with no edge: the store before #111 has no VECTOR-OF
         ;; (#112).  The note endpoint has a node; the value one has not.
         (gdb:with-transaction (:graph g)
           (mem:touch-endpoints
            g (list '(:memory-note . "plain") '(:value . "v"))))
         (gdb:with-transaction (:graph g)
           (mem:record-belief g '(:memory-note . "plain") "relates-to"
                              '(:memory-note . "update")
                              :producer +p+ :standing :observed
                              :extent (from "2026-07-01T10:00:00Z")))
         (check "the old store holds BN-NOTE and BN-LINK"
                (let ((node (first (gdb:index-lookup
                                    g 'mem:memory-banner
                                    'mem:bn-key "stale#1"))))
                  (and node
                       (string= "stale" (mem:bn-note node))
                       (string= "hosts-now" (mem:bn-link node)))))
         (with-open-file (out (merge-pathnames "listing.sexp" *root*)
                              :direction :output :if-exists :supersede)
           (let ((*print-readably* t))
             (write (mem:banner-listing g fixture) :stream out)
             (terpri out))))
    (ignore-errors (gdb:close-graph g))))
(finish)
