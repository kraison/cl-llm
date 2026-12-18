;;;; Image 2: this library opens the old store, reads and supersedes
;;;; what it holds, then declares a link at run time and writes one.
(load (merge-pathnames "common.lisp" *load-truename*))
(in-package #:link-restart)
(load (merge-pathnames "things.lisp" *load-truename*))

(multiple-value-bind (stores write clock) (open-store)
  (declare (ignore write))
  (let ((g (first stores)))
    (check "the old beliefs are read"
           (equal '("green" "red") (objects g '(:repo . "r")
                                            "ci-status")))
    (check "an old belief is superseded"
           (progn (say g '(:repo . "r") "owner" '(:person . "m")
                       "2026-03-01T00:00:00Z")
                  (equal '("k" "m") (objects g '(:repo . "r") "owner"))))
    (check "a link is declared at run time and written"
           (progn
             (mem:declare-link-relation "restart-runs")
             (gdb:with-transaction (:graph g)
               (make-restart-thing :graph g :thing-key "a")
               (make-restart-thing :graph g :thing-key "b")
               (make-restart-thing :graph g :thing-key "c"))
             (typep (say g '(:restart-thing . "a") "restart-runs"
                         '(:restart-thing . "b") "2026-03-01T00:00:00Z")
                    'mem:belief-link))))
  (mcp:close-scope stores clock))
(finish)
