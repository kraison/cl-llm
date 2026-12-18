;;;; Image 3: a fresh process.  Nothing here declares the link: the
;;;; open restores its class from the system directory.
(load (merge-pathnames "common.lisp" *load-truename*))
(in-package #:link-restart)
(load (merge-pathnames "things.lisp" *load-truename*))

(check "a fresh image does not know the link"
       (null (st:claim-link-class 'mem:belief "restart-runs")))
(multiple-value-bind (stores write clock) (open-store)
  (declare (ignore write))
  (let ((g (first stores)))
    (check "the store opens and the link is one again"
           (and (st:claim-link-class 'mem:belief "restart-runs") t))
    (check "the stored link is read, as an edge"
           (let ((claims (st:claims-touching
                          g 'mem:belief :restart-thing "a"
                          :role :subject)))
             (and (= 1 (length claims))
                  (typep (first claims) 'mem:belief-link)
                  (equal "b" (st:claim-object-key (first claims))))))
    (check "a second link is written after the restart"
           (typep (say g '(:restart-thing . "a") "restart-runs"
                       '(:restart-thing . "c") "2026-04-01T00:00:00Z")
                  'mem:belief-link))
    (check "and supersedes the first"
           (equal '("b" "c") (objects g '(:restart-thing . "a")
                                      "restart-runs")))
    (check "the old beliefs are still read"
           (equal '("green" "red") (objects g '(:repo . "r")
                                            "ci-status"))))
  (mcp:close-scope stores clock))
(finish)
