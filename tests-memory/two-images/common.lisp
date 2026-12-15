;;;; tests-memory/two-images/common.lisp -- what each image of
;;;; tests-memory/link-restart.sh loads first (#110).

(require :asdf)
(load "~/quicklisp/setup.lisp")
(dolist (dir (reverse (uiop:split-string
                       (or (uiop:getenv "LINK_RESTART_REGISTRY") "")
                       :separator ":")))
  (when (plusp (length dir))
    (push (uiop:ensure-directory-pathname dir) asdf:*central-registry*)))
(let ((*standard-output* (make-broadcast-stream))
      (*error-output* (make-broadcast-stream)))
  (ql:quickload :cl-llm/agent/mcp :silent t))

(defpackage #:link-restart
  (:use #:cl)
  (:local-nicknames (#:mem #:cl-llm.memory) (#:gdb #:graph-db)
                    (#:st #:graph-db.spacetime)
                    (#:mcp #:cl-llm.agent.mcp)
                    (#:te #:temporal-extent)))
(in-package #:link-restart)

(defparameter *root* (uiop:ensure-directory-pathname
                      (uiop:getenv "LINK_RESTART_DIR")))
(defparameter *failures* 0)
(defparameter +p+ "restart/test")

(defmacro check (what form)
  `(let ((ok (handler-case ,form
               (error (e) (format t "~&     ~a: ~a~%" (type-of e) e)
                 nil))))
     (format t "~&~:[FAIL~;ok  ~] ~a~%" ok ,what)
     (unless ok (incf *failures*))))

(defun sub (name) (namestring (merge-pathnames name *root*)))

(defun open-store ()
  "The scope's one store, opened as every program opens one."
  (mcp:open-scope :spec (list (cons :cl-llm-memory (sub "store/")))
                  :clock-dir (sub "clock/") :system-dir (sub "sys/")
                  :buffer-pool 1000))

(defun from (text)
  (te:make-interval (te:exact-bound (local-time:parse-timestring text))
                    (te:unknown-bound)
                    :semantics :validity :standing :asserted))

(defun say (g subject relation object start &rest keys)
  (gdb:with-transaction (:graph g)
    (apply #'mem:record-belief g subject relation object
           :producer +p+ :standing :observed :extent (from start)
           keys)))

(defun objects (g subject relation)
  "The object keys of SUBJECT's beliefs under RELATION, sorted."
  (sort (mapcar #'st:claim-object-key
                (remove relation
                        (st:claims-touching g 'mem:belief (car subject)
                                            (cdr subject) :role :subject)
                        :key #'st:claim-relation :test #'string/=))
        #'string<))

(defun finish ()
  (format t "~&~:[link-restart image: FAILED (~d)~;link-restart image: ~
ok~]~%" (zerop *failures*) *failures*)
  (uiop:quit (if (zerop *failures*) 0 1)))
