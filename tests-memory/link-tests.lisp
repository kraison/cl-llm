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
