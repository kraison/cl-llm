;;;; tests/coverage.lisp -- one group of suites under SBCL's sb-cover
;;;; (#102).  Loaded by tests/coverage.sh, with COVER_GROUP (ci, eval
;;;; or vivace), COVER_OUT and CL_LLM_ASDF_REGISTRY.  After
;;;; vivace-graph's tests/coverage.lisp (its #601, #606).

(require :asdf)
(require :sb-cover)
(unless (find-package :ql)
  (load (merge-pathnames "quicklisp/setup.lisp" (user-homedir-pathname))))
;; as test.yml: only the trees named, then Quicklisp's dists
(setf (symbol-value (find-symbol "*LOCAL-PROJECT-DIRECTORIES*" :ql)) nil)
(load (merge-pathnames "../scripts/registry.lisp" *load-truename*))

(defparameter *groups*
  ;; each suite is tested through its own test-op, whose test system
  ;; is the suite's name plus "/tests"
  '(("ci" "cl-llm" "cl-llm/rag" "cl-llm/rag/claims" "cl-llm/memory"
     "cl-llm/agent" "cl-llm/agent/prolog" "cl-llm/agent/mcp"
     "cl-llm/harness" "cl-llm/conversation/vivace" "cl-llm/rag/chat")
    ("eval" "cl-llm/eval" "cl-llm/rag/eval")
    ("vivace" "cl-llm/rag/vivace")))

(defun %cover-own-p (system)
  "True for this repository's systems: the code measured."
  (let ((name (asdf:component-name system)))
    (or (string= name "cl-llm") (uiop:string-prefix-p "cl-llm/" name))))

(defun %plan (system)
  (asdf/plan:required-components
   (asdf:find-system system) :other-systems t :component-type 'asdf:system
                             :goal-operation 'asdf:load-op))

(defun %load-instrumented (test-systems)
  "Load TEST-SYSTEMS, every other system first and uninstrumented, then
ours under the coverage policy, each compiled once in this image: a
defining form is marked while its file compiles, and a cached FASL's
load marks none of it (vivace-graph#606)."
  (let ((forced '()))
    (dolist (system test-systems)
      (dolist (dependency (%plan system))
        (unless (%cover-own-p dependency)
          (ql:quickload (asdf:component-name dependency) :silent t))))
    (proclaim '(optimize sb-cover:store-coverage-data))
    (dolist (system test-systems)
      (let ((fresh (set-difference
                    (mapcar #'asdf:component-name
                            (remove-if-not #'%cover-own-p (%plan system)))
                    forced :test #'string=)))
        (asdf:load-system system :force fresh)
        (setf forced (union forced fresh :test #'string=))))
    (proclaim '(optimize (sb-cover:store-coverage-data 0)))))

(let* ((group (or (assoc (uiop:getenv "COVER_GROUP") *groups*
                         :test #'equal)
                  (progn (format t "~&COVER: no group ~S~%"
                                 (uiop:getenv "COVER_GROUP"))
                         (uiop:quit 2))))
       (suites (rest group))
       (out (uiop:ensure-directory-pathname (uiop:getenv "COVER_OUT")))
       (failed '()))
  (%load-instrumented (mapcar (lambda (s) (concatenate 'string s "/tests"))
                              suites))
  (format t "~&COVER: ~A loaded, instrumented; engine ~A~%"
          (first group)
          (let ((engine (asdf:find-system "graph-db" nil)))
            (and engine (asdf:system-source-directory engine))))
  (finish-output)
  (unwind-protect
       (dolist (suite suites)
         (format t "~&COVER: testing ~A~%" suite)
         (finish-output)
         (handler-case (asdf:test-system suite)
           (error (e)
             (push suite failed)
             (format t "~&COVER: ~A failed: ~A~%" suite e))))
    (when failed
      (format t "~&COVER: failed: ~{~A~^ ~}~%" (reverse failed)))
    (ensure-directories-exist out)
    (sb-cover:report out)
    (format t "~&COVER: report in ~A~%" (namestring out))
    (finish-output))
  (uiop:quit (if failed 1 0)))
