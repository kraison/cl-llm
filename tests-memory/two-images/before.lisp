;;;; Image 1: a store written before any relation is a link.  With
;;;; OLD_CL_LLM naming a checkout from before #110, this is that
;;;; library's own family: the store a deployed program holds.
(load (merge-pathnames "common.lisp" *load-truename*))
(in-package #:link-restart)

(multiple-value-bind (stores write clock) (open-store)
  (declare (ignore write))
  (let ((g (first stores)))
    (say g '(:repo . "r") "ci-status" '(:verdict . "green")
         "2026-01-01T00:00:00Z")
    (say g '(:repo . "r") "ci-status" '(:verdict . "red")
         "2026-02-01T00:00:00Z")
    (say g '(:repo . "r") "owner" '(:person . "k")
         "2026-01-01T00:00:00Z")
    (check "the old store holds its three beliefs"
           (= 3 (length (st:claims-touching g 'mem:belief :repo "r"
                                            :role :subject)))))
  (mcp:close-scope stores clock))
(finish)
