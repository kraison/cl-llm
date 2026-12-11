;;;; tests/conversation-store.lisp -- the store protocol and the file
;;;; store (#89).

(in-package #:cl-llm.test)

(in-suite cl-llm-suite)

(defun %call-with-temp-dir (fn)
  (let ((dir (uiop:ensure-directory-pathname
              (format nil "/tmp/cl-llm-conv-~a-~a/"
                      (get-internal-real-time) (random 1000000)))))
    (ensure-directories-exist dir)
    (unwind-protect (funcall fn dir)
      (uiop:delete-directory-tree dir :validate t
                                      :if-does-not-exist :ignore))))

(defmacro with-temp-dir ((var) &body body)
  `(%call-with-temp-dir (lambda (,var) ,@body)))

(defun %age (store sc seconds)
  "Make SC look SECONDS older, so list order does not hang on a tie."
  (decf (llm:stored-conversation-updated sc) seconds)
  (llm:save-conversation store sc))

(test file-store-new-is-current
  (with-temp-dir (dir)
    (let* ((store (llm:make-file-conversation-store dir))
           (first (llm:new-conversation store "ada" :title "one")))
      (%age store first 10)
      (let ((second (llm:new-conversation store "ada" :title "two")))
        (is (string= (llm:stored-conversation-id second)
                     (llm:stored-conversation-id
                      (llm:current-conversation store "ada"))))
        (let ((again (llm:load-conversation
                      store (llm:stored-conversation-id first))))
          (is (string= "one" (llm:stored-conversation-title again)))
          (is (null (llm:stored-conversation-current-p again))))
        (is (equal '("two" "one")
                   (mapcar #'llm:stored-conversation-title
                           (llm:list-conversations store "ada"))))))))

(test file-store-load-owner-scoped
  (with-temp-dir (dir)
    (let* ((store (llm:make-file-conversation-store dir))
           (id (llm:stored-conversation-id
                (llm:new-conversation store "ada"))))
      (is (string= "ada" (llm:stored-conversation-owner
                          (llm:load-conversation store id))))
      (is (null (llm:load-conversation store id :owner "bob")))
      (is (null (llm:load-conversation store "absent")))
      (is (null (llm:list-conversations store "bob"))))))

(test file-store-save-persists-turns
  (with-temp-dir (dir)
    (let* ((store (llm:make-file-conversation-store dir))
           (sc (llm:new-conversation store "ada")))
      (llm:record-turn sc "q" "a" (%ann "standalone" "q?"))
      (llm:save-conversation store sc)
      (let ((back (llm:load-conversation
                   (llm:make-file-conversation-store dir)
                   (llm:stored-conversation-id sc))))
        (is (= 2 (length (llm:conversation-messages
                          (llm:stored-conversation-conversation back)))))
        (is (string= "q?" (gethash "standalone"
                                   (first (llm:stored-conversation-turns
                                           back)))))))))

(test file-store-make-current
  (with-temp-dir (dir)
    (let* ((store (llm:make-file-conversation-store dir))
           (scs (loop repeat 3 collect (llm:new-conversation store "ada"))))
      (llm:make-conversation-current store (first scs))
      (let ((current (remove-if-not #'llm:stored-conversation-current-p
                                    (llm:list-conversations store "ada"))))
        (is (= 1 (length current)))
        (is (string= (llm:stored-conversation-id (first scs))
                     (llm:stored-conversation-id (first current))))))))

(test file-store-skips-a-corrupt-file
  (with-temp-dir (dir)
    (let ((store (llm:make-file-conversation-store dir))
          (warnings 0))
      (llm:new-conversation store "ada")
      (with-open-file (s (merge-pathnames "x.json" dir) :direction :output)
        (write-string "not json" s))
      (let ((listed (handler-bind ((warning (lambda (w)
                                               (incf warnings)
                                               (muffle-warning w))))
                      (llm:list-conversations store "ada"))))
        (is (= 1 (length listed)))
        (is (= 1 warnings))))))

(test file-store-non-ascii
  (with-temp-dir (dir)
    (let* ((store (llm:make-file-conversation-store dir))
           (sc (llm:new-conversation store "ada" :title "Розмова")))
      (llm:record-turn sc "Що таке ПФМ-1?" "Протипіхотна міна.")
      (llm:save-conversation store sc)
      (let ((back (llm:load-conversation
                   (llm:make-file-conversation-store dir)
                   (llm:stored-conversation-id sc))))
        (is (string= "Розмова" (llm:stored-conversation-title back)))
        (is (string= "Що таке ПФМ-1?"
                     (llm:part-text
                      (first (llm:message-content
                              (first (llm:conversation-messages
                                      (llm:stored-conversation-conversation
                                       back))))))))))))

(test file-store-skips-a-wrongly-typed-file
  (with-temp-dir (dir)
    (let ((store (llm:make-file-conversation-store dir))
          (warnings 0))
      (llm:new-conversation store "ada")
      (let ((object (json:parse (llm:stored-conversation-to-json
                                 (llm:make-stored-conversation :owner "ada")))))
        (setf (gethash "updated" object) "later")
        (with-open-file (s (merge-pathnames
                            (format nil "~a.json" (gethash "id" object)) dir)
                           :direction :output)
          (write-string (json:to-json object) s)))
      (let ((listed (handler-bind ((warning (lambda (w)
                                               (incf warnings)
                                               (muffle-warning w))))
                      (llm:list-conversations store "ada"))))
        (is (= 1 (length listed)))
        (is (= 1 warnings))))))

(test file-store-summaries
  (with-temp-dir (dir)
    (let* ((store (llm:make-file-conversation-store dir))
           (old (llm:new-conversation store "ada" :title "one")))
      (llm:record-turn old "q1" "a1")
      (llm:record-turn old "q2" "a2")
      (%age store old 100)
      (llm:new-conversation store "ada" :title "two")
      (llm:make-conversation-current store old)
      (let ((summaries (llm:conversation-summaries store "ada")))
        (is (= 2 (length summaries)))
        (is (equal '("two" "one")
                   (mapcar #'llm:conversation-summary-title summaries)))
        (is (equal '(0 2)
                   (mapcar #'llm:conversation-summary-turns summaries)))
        (is (= 1 (count-if #'llm:conversation-summary-current-p summaries)))
        (is (string= "one"
                     (llm:conversation-summary-title
                      (find-if #'llm:conversation-summary-current-p
                               summaries))))
        (is (null (llm:conversation-summaries store "bob")))))))

(test file-store-summaries-break-ties
  (with-temp-dir (dir)
    (let* ((store (llm:make-file-conversation-store dir))
           (first (llm:new-conversation store "ada" :title "first"))
           (second (llm:new-conversation store "ada" :title "second")))
      (decf (llm:stored-conversation-created first) 100)
      (setf (llm:stored-conversation-updated first)
            (llm:stored-conversation-updated second))
      (llm:save-conversation store first)
      (llm:save-conversation store second)
      (is (equal '("second" "first")
                 (mapcar #'llm:conversation-summary-title
                         (llm:conversation-summaries store "ada")))))))

(test file-store-delete
  (with-temp-dir (dir)
    (let* ((store (llm:make-file-conversation-store dir))
           (sc (llm:new-conversation store "ada" :title "gone"))
           (id (llm:stored-conversation-id sc)))
      (is (eq t (llm:delete-conversation store id)))
      (is (null (llm:load-conversation store id)))
      (is (null (llm:list-conversations store "ada")))
      (is (null (llm:delete-conversation store id)))
      (let* ((bob (llm:new-conversation store "bob"))
             (bob-id (llm:stored-conversation-id bob)))
        (is (null (llm:delete-conversation store bob-id :owner "ada")))
        (is (not (null (llm:load-conversation store bob-id))))
        (is (not (null (llm:list-conversations store "bob")))))
      (is (null (llm:delete-conversation store "../x"))))))

(test file-store-delete-an-unreadable-file
  ;; A file that does not parse can still be removed; with an owner
  ;; given it cannot be said to be theirs, and stays.
  (with-temp-dir (dir)
    (let ((store (llm:make-file-conversation-store dir))
          (path (merge-pathnames "bad.json" dir)))
      (with-open-file (s path :direction :output)
        (write-string "{not json" s))
      (is (null (llm:delete-conversation store "bad" :owner "ada")))
      (is (probe-file path))
      (is (eq t (llm:delete-conversation store "bad")))
      (is (null (probe-file path))))))

(test file-store-summaries-break-ties-by-id
  ;; One UPDATED and one CREATED: by id.
  (with-temp-dir (dir)
    (let* ((store (llm:make-file-conversation-store dir))
           (ids '("c-b" "c-a" "c-c")))
      (dolist (id ids)
        (let ((sc (llm:make-stored-conversation :owner "ada" :id id)))
          (setf (llm:stored-conversation-created sc) 100
                (llm:stored-conversation-updated sc) 200)
          (llm:save-conversation store sc)))
      (is (equal '("c-a" "c-b" "c-c")
                 (mapcar #'llm:conversation-summary-id
                         (llm:conversation-summaries store "ada")))))))
