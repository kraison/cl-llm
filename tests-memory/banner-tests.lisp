;;;; tests-memory/banner-tests.lisp -- spec 2026-09-03 (banners) SS3:
;;;; the scanner on the real shapes; SS4: capture, listing, golden.

(in-package #:cl-llm.memory/tests)
(in-suite :cl-llm-memory)

(defun %banner-fixture-dir ()
  (asdf:system-relative-pathname
   :cl-llm "tests-memory/fixtures/banners/"))

(defun %fixture-body (name)
  (nth-value 1 (mem:read-frontmatter
                (merge-pathnames (format nil "~a.md" name)
                                 (%banner-fixture-dir)))))

(test scan-finds-the-superseded-blockquote
  (let ((bs (mem:scan-banners (%fixture-body "superseded"))))
    (is (= 1 (length bs)))
    (let ((b (first bs)))
      (is (eq :superseded (mem:banner-kind b)))
      (is (= 1 (mem:banner-position b)))
      (is (local-time:timestamp= (%ts "2026-07-22T00:00:00Z")
                                 (mem:banner-date b)))
      (is (string= "android-sqlite-peer" (mem:banner-link b)))
      (is (= 3 (count #\Newline (mem:banner-text b) :test #'char=))
          "four blockquote lines joined by three newlines")
      (is (search "does not describe how the field app works today"
                  (mem:banner-text b)))
      (is (= 1 (mem:banner-line b))))))

(test scan-finds-a-dated-update-and-stops-at-the-blank-line
  (let ((bs (mem:scan-banners (%fixture-body "update"))))
    (is (= 1 (length bs)))
    (let ((b (first bs)))
      (is (eq :update (mem:banner-kind b)))
      (is (local-time:timestamp= (%ts "2026-07-09T00:00:00Z")
                                 (mem:banner-date b)))
      (is (null (mem:banner-link b)))
      (is (search "extract flags transient failures" (mem:banner-text b)))
      (is (not (search "later paragraph" (mem:banner-text b)))))))

(test scan-finds-a-correction-whose-date-is-inside-the-sentence
  (let ((b (first (mem:scan-banners (%fixture-body "correction")))))
    (is (eq :correction (mem:banner-kind b)))
    (is (local-time:timestamp= (%ts "2026-07-01T00:00:00Z")
                               (mem:banner-date b)))))

(test scan-finds-stale-on-hosts-with-its-link
  (let ((b (first (mem:scan-banners (%fixture-body "stale")))))
    (is (eq :stale (mem:banner-kind b)))
    (is (string= "hosts-now" (mem:banner-link b)))
    (is (local-time:timestamp= (%ts "2026-07-05T00:00:00Z")
                               (mem:banner-date b)))))

(test scan-numbers-two-banners-and-an-undated-one-has-no-date
  (let ((bs (mem:scan-banners (%fixture-body "two"))))
    (is (equal '(1 2) (mapcar #'mem:banner-position bs)))
    (is (equal '(:update :correction) (mapcar #'mem:banner-kind bs)))
    (is (null (mem:banner-date (second bs))))
    (is (string= "test-suite-roadmap" (mem:banner-link (second bs))))))

(test scan-ignores-a-bold-heading-that-is-not-a-banner
  (is (null (mem:scan-banners (%fixture-body "plain"))))
  (is (null (mem:scan-banners ""))
      "control: an empty body is no banners, not an error")
  (is (null (mem:scan-banners "**UPDATED yesterday**"))
      "UPDATE must not match by prefix of UPDATED"))

(defun %capture-banners-fixture (g)
  (mem:capture-memory-dir g (%banner-fixture-dir) :producer +p+))

(defun %annotations (g name)
  "The ANNOTATES beliefs touching NAME as object."
  (remove "annotates"
          (st:claims-touching g 'mem:belief :memory-note name :role :object)
          :key #'st:claim-relation :test-not #'string=))

(test capture-records-a-superseded-note-as-superseded-by-its-link
  (with-two-stores (g b)
    (declare (ignore b))
    (%capture-banners-fixture g)
    (let ((rs (mem:recall g '(:memory-note . "superseded")
                          :relation "superseded-by")))
      (is (= 1 (length rs)))
      (let ((r (first rs)))
        (is-true (mem:belief-record-current-p r))
        (is (eq :asserted (mem:belief-record-standing r)))
        (is (string= "android-sqlite-peer"
                     (st:claim-object-key (mem:belief-record-claim r))))
        (is (local-time:timestamp=
             (%ts "2026-07-22T00:00:00Z")
             (te:bound-earliest
              (te:extent-start (mem:belief-record-extent r)))))))
    (let ((as (%annotations g "superseded")))
      (is (= 1 (length as)))
      (is (string= "superseded#1" (st:claim-subject-key (first as))))
      (is (string= "superseded" (st:claim-method (first as)))))))

(test an-update-annotates-but-never-supersedes
  (with-two-stores (g b)
    (declare (ignore b))
    (%capture-banners-fixture g)
    (is (= 1 (length (%annotations g "update"))))
    (is (null (mem:recall g '(:memory-note . "update")
                          :relation "superseded-by")))
    ;; a linking correction is still an addendum
    (is (= 2 (length (%annotations g "two"))))
    (is (null (mem:recall g '(:memory-note . "two")
                          :relation "superseded-by")))))

(test the-banner-node-holds-the-text-and-its-date
  (with-two-stores (g b)
    (declare (ignore b))
    (%capture-banners-fixture g)
    (let ((node (first (gdb:index-lookup g 'mem:memory-banner
                                         'mem:bn-key "two#2"))))
      (is (search "Stage 5 is NOT" (mem:bn-text node)))
      (is (string= "correction" (mem:bn-kind node)))
      (is-false (slot-boundp node 'mem:bn-link))
      (is (null (mem:bn-dated-p node)))
      (is (string= "2026-07-10T10:00:00Z" (mem:bn-date node))
          "an undated banner starts at the note's MODIFIED")
      (is-false (slot-boundp node 'mem:bn-note))
      (is (= 2 (mem:bn-position node))))
    (let ((node (first (gdb:index-lookup g 'mem:memory-banner
                                         'mem:bn-key "stale#1"))))
      (is-true (mem:bn-dated-p node))
      (is (string= "2026-07-05T00:00:00Z" (mem:bn-date node))))))

(test a-second-capture-writes-nothing-new
  (with-two-stores (g b)
    (declare (ignore b))
    (%capture-banners-fixture g)
    (let ((before (length (st:claims-by-producer g 'mem:belief +p+))))
      (is (plusp before) "control: the first capture wrote beliefs")
      (%capture-banners-fixture g)
      (is (= before (length (st:claims-by-producer g 'mem:belief +p+))))
      (is (= 1 (length (%annotations g "superseded")))))))

(test banners-off-captures-as-unit-one-did
  (with-two-stores (g b)
    (declare (ignore b))
    (mem:capture-memory-dir g (%banner-fixture-dir) :producer +p+
                            :banners nil)
    (is (null (%annotations g "superseded")))
    (is (= 1 (length (mem:recall g '(:memory-note . "superseded")
                                 :relation "content")))
        "control: the content belief is there")))

(defun %copy-banner-fixture-to-temp ()
  (let ((dir (format nil "/tmp/cl-llm-banner-corpus-~a-~a/"
                     (get-internal-real-time) (random 1000000))))
    (ensure-directories-exist dir)
    (dolist (f (uiop:directory-files (%banner-fixture-dir) "*.md"))
      (uiop:copy-file f (merge-pathnames (file-namestring f) dir)))
    dir))

(defun %read-utf8 (path)
  (with-open-file (in path :external-format :utf-8)
    (let ((s (make-string (file-length in))))
      (subseq s 0 (read-sequence s in)))))

(defun %replace-all-in-file (path old new)
  "Every occurrence of OLD in PATH becomes NEW."
  (let* ((text (%read-utf8 path))
         (out (with-output-to-string (s)
                (loop with start = 0
                      for pos = (search old text :start2 start)
                      while pos
                      do (write-string text s :start start :end pos)
                         (write-string new s)
                         (setf start (+ pos (length old)))
                      finally (write-string text s :start start)))))
    (with-open-file (o path :direction :output :if-exists :supersede
                       :external-format :utf-8)
      (write-string out o))))

(test a-re-dated-banner-corrects-not-supersedes
  "The banner's object never changes (SS4), so RECORD-BELIEF's own
idempotent path would keep the old date; a file capture is truth, so
this is a CORRECTION (controller ruling, #14 unit 3 task 2 review)."
  (let ((dir (%copy-banner-fixture-to-temp)))
    (unwind-protect
         (with-two-stores (g b)
           (declare (ignore b))
           (mem:capture-memory-dir g dir :producer +p+)
           ;; bumps both the frontmatter MODIFIED and the banner's own
           ;; heading date, so the note's content belief also supersedes
           ;; cleanly -- unrelated to what this test is about.
           (%replace-all-in-file (merge-pathnames "stale.md" dir)
                                 "2026-07-05" "2026-07-06")
           (mem:capture-memory-dir g dir :producer +p+)
           (let ((rs (mem:recall g '(:banner . "stale#1")
                                 :relation "annotates"
                                 :include-retracted t)))
             (is (= 2 (length rs)))
             (is-true (mem:belief-record-current-p (first rs)))
             (is (local-time:timestamp=
                  (%ts "2026-07-06T00:00:00Z")
                  (te:bound-earliest
                   (te:extent-start
                    (mem:belief-record-extent (first rs))))))
             (is-false (mem:belief-record-current-p (second rs)))
             (is-true (mem:belief-record-retracted-at (second rs))))
           (let ((node (first (gdb:index-lookup g 'mem:memory-banner
                                                'mem:bn-key "stale#1"))))
             (is (string= "2026-07-06T00:00:00Z" (mem:bn-date node)))))
      (uiop:delete-directory-tree (pathname dir) :validate t))))

(defun %write-double-superseded-note (dir)
  (ensure-directories-exist dir)
  (with-open-file (out (merge-pathnames "double.md" dir)
                       :direction :output :if-exists :supersede
                       :external-format :utf-8)
    (format out "---~%name: double~%description: Two undated ~
SUPERSEDED banners on one note~%metadata:~%  type: project~%  ~
modified: 2026-07-01T10:00:00Z~%---~%> **SUPERSEDED ~c premise A no ~
longer true.** See [[first-link]].~%~%> **SUPERSEDED ~c premise B no ~
longer true.** See [[second-link]].~%"
            (code-char #x2014) (code-char #x2014))))

(test two-superseded-banners-the-last-wins-with-no-error
  "Two replacing banners with equal or non-increasing dates would
abort the whole capture under plain RECORD-BELIEF; the last by
position wins and its write is a correction, not an error (controller
ruling, #14 unit 3 task 2 review)."
  (let ((dir (format nil "/tmp/cl-llm-banner-double-~a-~a/"
                     (get-internal-real-time) (random 1000000))))
    (unwind-protect
         (progn
           (%write-double-superseded-note dir)
           (with-two-stores (g b)
             (declare (ignore b))
             (finishes (mem:capture-memory-dir g dir :producer +p+))
             (let ((rs (mem:recall g '(:memory-note . "double")
                                   :relation "superseded-by")))
               (is (= 1 (length rs)))
               (is (string= "second-link"
                            (st:claim-object-key
                             (mem:belief-record-claim (first rs))))))
             (let ((before (length (st:claims-by-producer
                                    g 'mem:belief +p+))))
               (finishes (mem:capture-memory-dir g dir :producer +p+))
               (is (= before (length (st:claims-by-producer
                                      g 'mem:belief +p+)))))))
      (ignore-errors
       (uiop:delete-directory-tree (pathname dir) :validate t)))))

(defun %remove-banner-from-file (path position modified)
  "Rewrite PATH's frontmatter (bumping MODIFIED) and body with banner
POSITION's own text spliced out -- the file no longer carries it
(finding 2, #14 unit 3 final review).  Splices the exact TEXT
SCAN-BANNERS collected rather than retyping the fixture, so unicode in
the fixture (em dashes, curly quotes) can't be mistyped."
  (multiple-value-bind (fm body) (mem:read-frontmatter path)
    (let* ((target (find position (mem:scan-banners body)
                         :key #'mem:banner-position))
           (text (mem:banner-text target))
           (start (search text body))
           (end (+ start (length text)))
           (new-body (concatenate 'string (subseq body 0 start)
                                  (subseq body end))))
      (with-open-file (o path :direction :output :if-exists :supersede
                         :external-format :utf-8)
        (format o "---~%name: ~a~%description: ~a~%metadata:~%  ~
type: ~a~%  modified: ~a~%---~%~a"
                (getf fm :name) (getf fm :description) (getf fm :type)
                modified new-body)))))

(test removing-a-banner-retracts-its-annotates-and-superseded-by
  "The scanner only sees what the file still has; a banner dropped
from the file must not leave its ANNOTATES and SUPERSEDED-BY beliefs
looking current (finding 2, #14 unit 3 final review)."
  (let ((dir (%copy-banner-fixture-to-temp)))
    (unwind-protect
         (with-two-stores (g b)
           (declare (ignore b))
           (mem:capture-memory-dir g dir :producer +p+)
           ;; control: before the edit, both beliefs are current
           (is (= 1 (length (mem:recall g '(:banner . "superseded#1")
                                        :relation "annotates"))))
           (is (= 1 (length (mem:recall g '(:memory-note . "superseded")
                                        :relation "superseded-by"))))
           (%remove-banner-from-file (merge-pathnames "superseded.md" dir)
                                     1 "2026-07-23T10:00:00Z")
           (mem:capture-memory-dir g dir :producer +p+)
           (is (null (mem:recall g '(:banner . "superseded#1")
                                 :relation "annotates"))
               "the removed banner's ANNOTATES belief is retracted")
           (is (null (mem:recall g '(:memory-note . "superseded")
                                 :relation "superseded-by"))
               "no replacing banner remains, so SUPERSEDED-BY is retracted"))
      (uiop:delete-directory-tree (pathname dir) :validate t))))

(test removing-the-second-of-two-banners-retracts-only-that-one
  "TWO's UPDATE (position 1) must stay current when only its
CORRECTION (position 2) is dropped from the file (finding 2, #14 unit
3 final review)."
  (let ((dir (%copy-banner-fixture-to-temp)))
    (unwind-protect
         (with-two-stores (g b)
           (declare (ignore b))
           (mem:capture-memory-dir g dir :producer +p+)
           (is (= 1 (length (mem:recall g '(:banner . "two#1")
                                        :relation "annotates"))))
           (is (= 1 (length (mem:recall g '(:banner . "two#2")
                                        :relation "annotates"))))
           (%remove-banner-from-file (merge-pathnames "two.md" dir)
                                     2 "2026-07-13T10:00:00Z")
           (mem:capture-memory-dir g dir :producer +p+)
           (is (= 1 (length (mem:recall g '(:banner . "two#1")
                                        :relation "annotates")))
               "the surviving banner's belief is untouched")
           (is (null (mem:recall g '(:banner . "two#2")
                                 :relation "annotates"))
               "the removed banner's belief is retracted"))
      (uiop:delete-directory-tree (pathname dir) :validate t))))

(defun %bump-modified-and-edit (path old new)
  "Replace OLD with NEW in PATH and bump the fixture's MODIFIED stamp:
a body edit at the same MODIFIED would abort the content belief's
supersession (#111)."
  (%replace-all-in-file path old new)
  (%replace-all-in-file path "modified: 2026-07-05T10:00:00Z"
                        "modified: 2026-07-06T10:00:00Z"))

(defun %banner-link-beliefs (g key &key include-retracted)
  "The LINKS-TO beliefs of banner KEY (#111)."
  (mem:recall g (cons :banner key) :relation "links-to"
              :include-retracted include-retracted))

(test bl-a-link-is-a-belief
  "A banner's [[name]] is a LINKS-TO belief to the note, not a slot
(#111, design \"The banner\")."
  (with-two-stores (g b)
    (declare (ignore b))
    (%capture-banners-fixture g)
    (let ((rs (%banner-link-beliefs g "stale#1")))
      (is (= 1 (length rs)))
      (is-true (mem:belief-record-current-p (first rs)))
      (is (string= "hosts-now"
                   (st:claim-object-key
                    (mem:belief-record-claim (first rs))))))
    (is (null (%banner-link-beliefs g "update#1"))
        "a banner with no link has no LINKS-TO belief")))

(test bl-the-link-changed
  "A recapture that changes the link corrects the belief: one current
LINKS-TO, to the new note (#111)."
  (let ((dir (%copy-banner-fixture-to-temp)))
    (unwind-protect
         (with-two-stores (g b)
           (declare (ignore b))
           (mem:capture-memory-dir g dir :producer +p+)
           (%bump-modified-and-edit (merge-pathnames "stale.md" dir)
                                    "[[hosts-now]]" "[[hosts-now-2]]")
           (mem:capture-memory-dir g dir :producer +p+)
           (let ((rs (%banner-link-beliefs g "stale#1")))
             (is (= 1 (length rs)))
             (is (string= "hosts-now-2"
                          (st:claim-object-key
                           (mem:belief-record-claim (first rs)))))))
      (uiop:delete-directory-tree (pathname dir) :validate t))))

(test bl-a-re-dated-link-lists-the-new-note
  "A banner re-dated later with a new link supersedes its LINKS-TO: the
old one stays current with its validity closed, and BANNER-LISTING
lists the new note (#111)."
  (let ((dir (%copy-banner-fixture-to-temp)))
    (unwind-protect
         (with-two-stores (g b)
           (declare (ignore b))
           (mem:capture-memory-dir g dir :producer +p+)
           (let ((path (merge-pathnames "stale.md" dir)))
             (%replace-all-in-file path "written 2026-07-05"
                                   "written 2026-07-20")
             (%bump-modified-and-edit path "[[hosts-now]]"
                                      "[[hosts-later]]"))
           (mem:capture-memory-dir g dir :producer +p+)
           ;; RECALL gives the series' history, newest first.
           (let ((rs (%banner-link-beliefs g "stale#1")))
             (is (= 2 (length rs)))
             (is (string= "hosts-later"
                          (st:claim-object-key
                           (mem:belief-record-claim (first rs)))))
             (is-true (mem:belief-record-current-p (first rs)))
             (is-false (mem:belief-record-current-p (second rs))))
           (let ((row (find-if (lambda (r) (and (string= "stale" (first r))
                                                (eql 1 (second r))))
                               (mem:banner-listing g dir))))
             (is (string= "hosts-later" (fifth row)))))
      (uiop:delete-directory-tree (pathname dir) :validate t))))

(test bl-the-link-removed
  "Removing the [[name]] from the file retracts the LINKS-TO belief
(#111)."
  (let ((dir (%copy-banner-fixture-to-temp)))
    (unwind-protect
         (with-two-stores (g b)
           (declare (ignore b))
           (mem:capture-memory-dir g dir :producer +p+)
           (is (= 1 (length (%banner-link-beliefs g "stale#1"))))
           (%bump-modified-and-edit (merge-pathnames "stale.md" dir)
                                    "See [[hosts-now]]." "See the site.")
           (mem:capture-memory-dir g dir :producer +p+)
           (is (null (%banner-link-beliefs g "stale#1")))
           (let ((all (%banner-link-beliefs g "stale#1"
                                            :include-retracted t)))
             (is (= 1 (length all)))
             (is-false (mem:belief-record-current-p (first all)))
             (is-true (mem:belief-record-retracted-at (first all)))))
      (uiop:delete-directory-tree (pathname dir) :validate t))))

(test bl-the-banner-removed
  "A banner the file no longer carries loses its LINKS-TO belief with
its ANNOTATES (#111)."
  (let ((dir (%copy-banner-fixture-to-temp)))
    (unwind-protect
         (with-two-stores (g b)
           (declare (ignore b))
           (mem:capture-memory-dir g dir :producer +p+)
           (is (= 1 (length (%banner-link-beliefs g "superseded#1"))))
           (%remove-banner-from-file (merge-pathnames "superseded.md" dir)
                                     1 "2026-07-23T10:00:00Z")
           (mem:capture-memory-dir g dir :producer +p+)
           (is (null (%banner-link-beliefs g "superseded#1")))
           (let ((all (%banner-link-beliefs g "superseded#1"
                                            :include-retracted t)))
             (is (= 1 (length all)))
             (is-false (mem:belief-record-current-p (first all)))))
      (uiop:delete-directory-tree (pathname dir) :validate t))))

(test bl-a-link-to-a-missing-note
  "A [[name]] naming no note in the store still writes its belief, by
key: the capture succeeds (#111)."
  (let ((dir (%copy-banner-fixture-to-temp)))
    (unwind-protect
         (with-two-stores (g b)
           (declare (ignore b))
           (mem:capture-memory-dir g dir :producer +p+)
           (%bump-modified-and-edit (merge-pathnames "stale.md" dir)
                                    "[[hosts-now]]" "[[no-such-note]]")
           (finishes (mem:capture-memory-dir g dir :producer +p+))
           (is (null (mem:recall g '(:memory-note . "no-such-note"))))
           (let ((rs (%banner-link-beliefs g "stale#1")))
             (is (= 1 (length rs)))
             (is (string= "no-such-note"
                          (st:claim-object-key
                           (mem:belief-record-claim (first rs)))))))
      (uiop:delete-directory-tree (pathname dir) :validate t))))

(test bl-the-slots-are-not-written
  "A new banner leaves BN-NOTE and BN-LINK unbound; the schema keeps
them for a store written before this (#111)."
  (with-two-stores (g b)
    (declare (ignore b))
    (%capture-banners-fixture g)
    (dolist (key '("stale#1" "update#1"))
      (let ((node (first (gdb:index-lookup g 'mem:memory-banner
                                           'mem:bn-key key))))
        (is-false (slot-boundp node 'mem:bn-note))
        (is-false (slot-boundp node 'mem:bn-link))))))

(defun %banner-golden-path ()
  (asdf:system-relative-pathname :cl-llm "tests-memory/golden/banners.sexp"))

(test banner-listing-matches-the-golden
  "Capture-and-diff (programme SS11): ordering is the contract."
  (with-two-stores (g b)
    (declare (ignore b))
    (%capture-banners-fixture g)
    (let ((rows (mem:banner-listing g (%banner-fixture-dir)))
          (golden (with-open-file (in (%banner-golden-path))
                    (let ((*read-eval* nil)) (read in)))))
      (is (equal golden rows)
          "diff: ~s" (set-exclusive-or golden rows :test #'equal)))))
