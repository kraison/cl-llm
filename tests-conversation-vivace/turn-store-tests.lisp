;;;; tests-conversation-vivace/turn-store-tests.lisp -- the store that
;;;; writes each save's turns once, mirroring store-tests.lisp (#103).

(in-package #:cl-llm.conversation.vivace/tests)
(in-suite :cl-llm-conversation-vivace)

(test turn-store-new-is-current
  (with-turn-graph (g)
    (let* ((store (cv:make-turn-conversation-store g))
           (first (llm:new-conversation store "ada" :title "one")))
      (%age store first 10)
      (let ((second (llm:new-conversation store "ada" :title "two")))
        (is (string= (llm:stored-conversation-id second)
                     (llm:stored-conversation-id
                      (llm:current-conversation store "ada"))))
        (is (null (llm:stored-conversation-current-p
                   (llm:load-conversation
                    store (llm:stored-conversation-id first)))))
        (is (equal '("two" "one")
                   (mapcar #'llm:stored-conversation-title
                           (llm:list-conversations store "ada"))))))))

(test turn-store-load-owner-scoped
  (with-turn-graph (g)
    (let* ((store (cv:make-turn-conversation-store g))
           (id (llm:stored-conversation-id
                (llm:new-conversation store "ada"))))
      (is (string= "ada" (llm:stored-conversation-owner
                          (llm:load-conversation store id))))
      (is (null (llm:load-conversation store id :owner "bob")))
      (is (null (llm:load-conversation store "absent")))
      (is (null (llm:list-conversations store "bob"))))))

(test turn-store-save-persists-turns
  (with-turn-graph (g dir)
    (let* ((store (cv:make-turn-conversation-store g))
           (sc (llm:new-conversation store "ada"))
           (id (llm:stored-conversation-id sc)))
      (llm:record-turn sc "q" "a" (%ann "standalone" "q?"))
      (llm:save-conversation store sc)
      (gdb:close-graph g)
      (let ((reopened (gdb:open-graph +turn-graph-name+ dir
                                      :buffer-pool-size 1000)))
        (unwind-protect
             (let ((back (llm:load-conversation
                          (cv:make-turn-conversation-store reopened) id)))
               (is (= 2 (length (llm:conversation-messages
                                 (llm:stored-conversation-conversation
                                  back)))))
               (is (string= "q?" (gethash "standalone"
                                          (first
                                           (llm:stored-conversation-turns
                                            back))))))
          (gdb:close-graph reopened))))))

(test turn-store-make-current
  (with-turn-graph (g)
    (let* ((store (cv:make-turn-conversation-store g))
           (scs (loop repeat 3
                      collect (llm:new-conversation store "ada"))))
      (llm:make-conversation-current store (first scs))
      (let ((current
              (remove-if-not #'llm:stored-conversation-current-p
                             (llm:list-conversations store "ada"))))
        (is (= 1 (length current)))
        (is (string= (llm:stored-conversation-id (first scs))
                     (llm:stored-conversation-id (first current))))))))

(test turn-store-listing-order
  (with-turn-graph (g)
    (let* ((store (cv:make-turn-conversation-store g))
           (first (llm:new-conversation store "ada" :title "first")))
      (%age store first 100)
      (llm:new-conversation store "ada" :title "second")
      (is (equal '("second" "first")
                 (mapcar #'llm:stored-conversation-title
                         (llm:list-conversations store "ada")))))))

(test turn-store-delete
  (with-turn-graph (g dir)
    (let* ((store (cv:make-turn-conversation-store g))
           (sc (llm:new-conversation store "ada" :title "gone"))
           (id (llm:stored-conversation-id sc))
           (bob (llm:new-conversation store "bob"))
           (bob-id (llm:stored-conversation-id bob)))
      (llm:record-turn sc "q" "a")
      (llm:save-conversation store sc)
      (is (eq t (llm:delete-conversation store id)))
      (is (null (llm:load-conversation store id)))
      (is (null (llm:list-conversations store "ada")))
      (is (null (llm:delete-conversation store id)))
      (is (null (llm:delete-conversation store bob-id :owner "ada")))
      (is (not (null (llm:load-conversation store bob-id))))
      (is (null (llm:delete-conversation store "../x")))
      (gdb:close-graph g)
      (let ((reopened (gdb:open-graph +turn-graph-name+ dir
                                      :buffer-pool-size 1000)))
        (unwind-protect
             (let ((store2 (cv:make-turn-conversation-store reopened)))
               (is (null (llm:load-conversation store2 id)))
               (is (null (llm:list-conversations store2 "ada")))
               (is (not (null (llm:load-conversation store2 bob-id)))))
          (gdb:close-graph reopened))))))

(test turn-store-save-writes-only-what-is-new
  (with-turn-graph (g)
    (let* ((store (cv:make-turn-conversation-store g))
           (sc (llm:new-conversation store "ada"))
           (parts '())
           (full-total 0)
           (first-part nil))
      (let ((cv::*turn-store-hook*
              (lambda (event &optional size)
                (when (eq event :part-written)
                  (push size parts)
                  (unless first-part (setf first-part size))))))
        (dotimes (i 200)
          (llm:record-turn sc (format nil "q~a" i) (format nil "a~a" i))
          (incf full-total
                (length (llm:stored-conversation-to-json sc)))
          (llm:save-conversation store sc)))
      (setf parts (nreverse parts))
      (is (= 200 (length parts)))
      (is (every (lambda (size) (and size (plusp size))) parts))
      (is (< (reduce #'max parts) (* 3 first-part)))
      (is (< (reduce #'+ parts) (/ full-total 10))))))

(test turn-store-a-save-with-nothing-new-writes-no-part
  (with-turn-graph (g)
    (let* ((store (cv:make-turn-conversation-store g))
           (sc (llm:new-conversation store "ada")))
      (llm:record-turn sc "q" "a")
      (llm:save-conversation store sc)
      (let ((writes 0))
        (let ((cv::*turn-store-hook*
                (lambda (event &optional size)
                  (declare (ignore size))
                  (when (eq event :part-written)
                    (incf writes)))))
          (llm:save-conversation store sc))
        (is (= 0 writes))
        (is (= 1 (length (llm:stored-conversation-turns
                          (llm:load-conversation
                           store (llm:stored-conversation-id sc))))))))))

(test turn-store-summaries-read-no-part
  (with-turn-graph (g)
    (let* ((store (cv:make-turn-conversation-store g))
           (one (llm:new-conversation store "ada" :title "one"))
           (two (llm:new-conversation store "ada" :title "two"))
           (three (llm:new-conversation store "ada" :title "three")))
      (llm:record-turn one "q1" "a1")
      (llm:record-turn one "q2" "a2")
      (llm:record-turn two "q3" "a3")
      (llm:save-conversation store one)
      (llm:save-conversation store two)
      (llm:save-conversation store three)
      (let ((reads 0))
        (let ((cv::*turn-store-hook*
                (lambda (event &optional size)
                  (declare (ignore size))
                  (when (eq event :part-read)
                    (incf reads)))))
          (llm:make-conversation-current store one)
          (let ((summaries (llm:conversation-summaries store "ada")))
            (is (= 3 (length summaries)))
            (is (= 2 (llm:conversation-summary-turns
                      (find "one" summaries
                            :key #'llm:conversation-summary-title
                            :test #'string=))))
            (is (= 1 (llm:conversation-summary-turns
                      (find "two" summaries
                            :key #'llm:conversation-summary-title
                            :test #'string=))))
            (is (= 0 (llm:conversation-summary-turns
                      (find "three" summaries
                            :key #'llm:conversation-summary-title
                            :test #'string=))))
            (is (= 0 reads))
            (let ((current (llm:current-conversation store "ada")))
              (is (string= (llm:stored-conversation-id one)
                           (llm:stored-conversation-id current)))
              (is (= 4 (length (llm:conversation-messages
                                (llm:stored-conversation-conversation
                                 current)))))
              (is (= 1 reads)))))))))

(test turn-store-reads-back-in-order
  (with-turn-graph (g dir)
    (let* ((store (cv:make-turn-conversation-store g))
           (sc (llm:make-stored-conversation
                :owner "ada" :title "T" :system "Be terse." :model "m"
                :parameters '(:max-tokens 100 :stop "END")))
           (c (llm:stored-conversation-conversation sc))
           (id (llm:stored-conversation-id sc))
           (nested (%ann "a" 1)))
      (llm:record-turn sc "q1" "a1" (%ann "standalone" "s1"))
      (llm:save-conversation store sc)
      (llm:record-turn sc "q2" "a2" (%ann "standalone" "s2"))
      (llm:save-conversation store sc)
      (llm:record-turn sc "q3" "a3" (%ann "standalone" "s3"))
      (llm:save-conversation store sc)
      (llm:add-message c (llm:make-message
                          :assistant
                          (list (llm:make-text-part "calling")
                                (llm:make-tool-use-part
                                 "t1" "add" (%ann "items" (vector nested))))))
      (llm:add-message c (llm:make-message
                          :user
                          (list (llm:make-tool-result-part "t1" "3"))))
      (setf (llm:stored-conversation-summary sc) "S"
            (llm:stored-conversation-summarized sc) 2)
      (llm:save-conversation store sc)
      (let ((want (llm:stored-conversation-to-json sc)))
        (gdb:close-graph g)
        (let ((reopened (gdb:open-graph +turn-graph-name+ dir
                                        :buffer-pool-size 1000)))
          (unwind-protect
               (let ((back (llm:load-conversation
                            (cv:make-turn-conversation-store reopened) id)))
                 (is (string= want
                              (llm:stored-conversation-to-json back))))
            (gdb:close-graph reopened)))))))

(test turn-store-a-second-object-replaces
  (with-turn-graph (g)
    (let* ((store (cv:make-turn-conversation-store g))
           (sc (llm:make-stored-conversation :owner "ada"))
           (id (llm:stored-conversation-id sc)))
      (llm:record-turn sc "q0" "a0")
      (llm:save-conversation store sc)
      (let ((first (llm:load-conversation store id))
            (second (llm:load-conversation store id)))
        (llm:record-turn first "first-q" "first-a")
        (llm:record-turn second "second-q" "second-a")
        (llm:save-conversation store first)
        (llm:save-conversation store second)
        (let* ((back (llm:load-conversation store id))
               (texts (loop for m in (llm:conversation-messages
                                      (llm:stored-conversation-conversation
                                       back))
                            append (loop for p in (llm:message-content m)
                                         when (typep p 'llm:text-part)
                                           collect (llm:part-text p)))))
          (is (string= (llm:stored-conversation-to-json second)
                       (llm:stored-conversation-to-json back)))
          (is (= 4 (length (llm:conversation-messages
                            (llm:stored-conversation-conversation
                             back)))))
          (is (not (find "first-q" texts :test #'string=))))))))

(test turn-store-a-shorter-conversation-replaces
  (with-turn-graph (g)
    (let* ((store (cv:make-turn-conversation-store g))
           (sc (llm:make-stored-conversation :owner "ada"))
           (id (llm:stored-conversation-id sc))
           (c (llm:stored-conversation-conversation sc)))
      (llm:record-turn sc "q1" "a1")
      (llm:record-turn sc "q2" "a2")
      (llm:record-turn sc "q3" "a3")
      (llm:save-conversation store sc)
      (setf (llm:conversation-messages c)
            (butlast (llm:conversation-messages c) 2))
      (setf (llm:stored-conversation-turns sc)
            (butlast (llm:stored-conversation-turns sc) 1))
      (llm:save-conversation store sc)
      (let ((back (llm:load-conversation store id)))
        (is (= 4 (length (llm:conversation-messages
                          (llm:stored-conversation-conversation back)))))
        (is (= 2 (length (llm:stored-conversation-turns back))))))))

(test turn-store-two-threads-one-id
  (with-turn-graph (g)
    (let* ((store (cv:make-turn-conversation-store g))
           (sc (llm:make-stored-conversation :owner "ada"))
           (id (llm:stored-conversation-id sc))
           (json (llm:stored-conversation-to-json sc))
           (threads
             (loop repeat 16
                   collect (bt:make-thread
                            (lambda ()
                              (llm:save-conversation
                               store
                               (llm:stored-conversation-from-json
                                json)))))))
      (mapc #'bt:join-thread threads)
      (let ((gdb:*graph* g))
        (is (= 1 (length
                  (gdb:index-lookup
                   g 'cv::turn-conversation-vertex 'cv::cv-id id)))))
      (is (not (null (llm:load-conversation store id)))))))

(test turn-store-removed-then-saved-again
  (with-turn-graph (g)
    (let* ((store (cv:make-turn-conversation-store g))
           (sc (llm:make-stored-conversation :owner "ada"))
           (id (llm:stored-conversation-id sc)))
      (llm:record-turn sc "q1" "a1")
      (llm:save-conversation store sc)
      (is (eq t (llm:delete-conversation store id)))
      (llm:record-turn sc "q2" "a2")
      (llm:save-conversation store sc)
      (let ((back (llm:load-conversation store id)))
        (is (not (null back)))
        (is (string= (llm:stored-conversation-to-json sc)
                     (llm:stored-conversation-to-json back)))))))

(test turn-store-borrows-the-graph
  (with-turn-graph (g)
    (let* ((other-dir (%scratch "turn-conv-other"))
           (other (gdb:make-graph :cl-llm-turn-conversations-other
                                  other-dir :buffer-pool-size 1000)))
      (unwind-protect
           (let ((gdb:*graph* other)
                 (store (cv:make-turn-conversation-store g)))
             (let* ((sc (llm:new-conversation store "ada"))
                    (id (llm:stored-conversation-id sc)))
               (is (eq other gdb:*graph*))
               (llm:record-turn sc "q" "a")
               (llm:save-conversation store sc)
               (is (eq other gdb:*graph*))
               (llm:load-conversation store id)
               (llm:list-conversations store "ada")
               (llm:current-conversation store "ada")
               (llm:conversation-summaries store "ada")
               (llm:make-conversation-current store sc)
               (is (eq other gdb:*graph*))
               (llm:delete-conversation store id)
               (is (eq other gdb:*graph*))))
        (ignore-errors (gdb:close-graph other))
        (ignore-errors (uiop:delete-directory-tree
                        (pathname other-dir) :validate t))))))

(test turn-store-a-first-save-persists
  ;; One save of an object the store never saw, then a reopen.
  (with-turn-graph (g dir)
    (let* ((store (cv:make-turn-conversation-store g))
           (sc (llm:make-stored-conversation :owner "ada" :title "once"))
           (id (llm:stored-conversation-id sc)))
      (llm:record-turn sc "q" "a" (%ann "standalone" "q?"))
      (llm:save-conversation store sc)
      (gdb:close-graph g)
      (let ((reopened (gdb:open-graph +turn-graph-name+ dir
                                      :buffer-pool-size 1000)))
        (unwind-protect
             (let* ((again (cv:make-turn-conversation-store reopened))
                    (back (llm:load-conversation again id)))
               (is (string= (llm:stored-conversation-to-json sc)
                            (llm:stored-conversation-to-json back)))
               (is (equal '("once")
                          (mapcar #'llm:conversation-summary-title
                                  (llm:conversation-summaries
                                   again "ada")))))
          (gdb:close-graph reopened))))))

(test turn-store-another-owner-reads-no-part
  (with-turn-graph (g)
    (let* ((store (cv:make-turn-conversation-store g))
           (sc (llm:new-conversation store "ada"))
           (reads 0))
      (llm:record-turn sc "q" "a")
      (llm:save-conversation store sc)
      (let ((cv::*turn-store-hook*
              (lambda (event &optional size)
                (declare (ignore size))
                (when (eq event :part-read) (incf reads)))))
        (is (null (llm:load-conversation
                   store (llm:stored-conversation-id sc) :owner "bob"))))
      (is (= 0 reads)))))

(test turn-store-annotations-alone-keep-their-order
  ;; Saves that add a turn's annotation and no message.
  (with-turn-graph (g)
    (let* ((store (cv:make-turn-conversation-store g))
           (sc (llm:new-conversation store "ada")))
      (llm:record-turn sc "q" "a" (%ann "n" 0))
      (llm:save-conversation store sc)
      (loop for n from 1 to 4
            do (setf (llm:stored-conversation-turns sc)
                     (append (llm:stored-conversation-turns sc)
                             (list (%ann "n" n))))
               (llm:save-conversation store sc))
      (is (equal '(0 1 2 3 4)
                 (mapcar (lambda (turn) (gethash "n" turn))
                         (llm:stored-conversation-turns
                          (llm:load-conversation
                           store (llm:stored-conversation-id sc)))))))))

(test turn-store-another-object-of-equal-length-never-mixes
  ;; Loaded; then replaced by another object of the same id and the
  ;; same counts; then the loaded one gains a turn and is saved.
  (with-turn-graph (g)
    (let* ((store (cv:make-turn-conversation-store g))
           (sc (llm:new-conversation store "ada"))
           (id (llm:stored-conversation-id sc)))
      (llm:record-turn sc "q1" "a1")
      (llm:save-conversation store sc)
      (let ((loaded (llm:load-conversation store id))
            (other (llm:stored-conversation-from-json
                    (llm:stored-conversation-to-json
                     (llm:new-conversation
                      (llm:make-file-conversation-store
                       (%scratch "conv-other"))
                      "ada")))))
        (setf (llm:stored-conversation-id other) id)
        (llm:record-turn other "other-q" "other-a")
        (llm:save-conversation store other)
        (is (search "other-q" (llm:stored-conversation-to-json
                               (llm:load-conversation store id))))
        (llm:record-turn loaded "q2" "a2")
        (llm:save-conversation store loaded)
        (let ((back (llm:stored-conversation-to-json
                     (llm:load-conversation store id))))
          (is (string= (llm:stored-conversation-to-json loaded) back))
          (is (null (search "other-q" back))))))))

(defun %live-parts (graph)
  "How many part vertices GRAPH holds that are not deleted."
  (let ((gdb:*graph* graph) (count 0))
    (gdb:map-vertices (lambda (vertex)
                        (declare (ignore vertex))
                        (incf count))
                      graph :vertex-type 'cv::turn-conversation-part)
    count))

(test turn-store-two-objects-saved-by-turns
  ;; X and Y loaded from one id and saved alternately: after each
  ;; save the store holds exactly the saver's conversation.
  (with-turn-graph (g)
    (let* ((store (cv:make-turn-conversation-store g))
           (sc (llm:new-conversation store "ada"))
           (id (llm:stored-conversation-id sc)))
      (llm:record-turn sc "q0" "a0")
      (llm:save-conversation store sc)
      (let ((x (llm:load-conversation store id))
            (y (llm:load-conversation store id)))
        (loop for n from 1 to 3
              do (dolist (pair (list (cons x "x") (cons y "y")))
                   (destructuring-bind (object . name) pair
                     (llm:record-turn object
                                      (format nil "~a-q~a" name n)
                                      (format nil "~a-a~a" name n))
                     (llm:save-conversation store object)
                     (is (string=
                          (llm:stored-conversation-to-json object)
                          (llm:stored-conversation-to-json
                           (llm:load-conversation store id)))))))))))

(test turn-store-fewer-messages-alone-replaces
  ;; As many turns as were saved, fewer messages.
  (with-turn-graph (g)
    (let* ((store (cv:make-turn-conversation-store g))
           (sc (llm:new-conversation store "ada"))
           (id (llm:stored-conversation-id sc)))
      (llm:record-turn sc "q1" "a1")
      (llm:record-turn sc "q2" "a2")
      (llm:save-conversation store sc)
      (let ((c (llm:stored-conversation-conversation sc)))
        (setf (llm:conversation-messages c)
              (butlast (llm:conversation-messages c) 2)))
      (llm:save-conversation store sc)
      (let ((back (llm:load-conversation store id)))
        (is (= 2 (length (llm:conversation-messages
                          (llm:stored-conversation-conversation back)))))
        (is (= 2 (length (llm:stored-conversation-turns back))))))))

(test turn-store-fewer-turns-alone-replaces
  ;; As many messages as were saved, fewer annotations.
  (with-turn-graph (g)
    (let* ((store (cv:make-turn-conversation-store g))
           (sc (llm:new-conversation store "ada"))
           (id (llm:stored-conversation-id sc)))
      (llm:record-turn sc "q1" "a1" (%ann "n" 1))
      (llm:record-turn sc "q2" "a2" (%ann "n" 2))
      (llm:save-conversation store sc)
      (setf (llm:stored-conversation-turns sc)
            (butlast (llm:stored-conversation-turns sc)))
      (llm:save-conversation store sc)
      (let ((back (llm:load-conversation store id)))
        (is (= 4 (length (llm:conversation-messages
                          (llm:stored-conversation-conversation back)))))
        (is (equal '(1) (mapcar (lambda (turn) (gethash "n" turn))
                                (llm:stored-conversation-turns
                                 back))))))))

(test turn-store-delete-and-replace-leave-no-part-behind
  (with-turn-graph (g)
    (let* ((store (cv:make-turn-conversation-store g))
           (sc (llm:new-conversation store "ada"))
           (id (llm:stored-conversation-id sc)))
      (dotimes (i 3)
        (llm:record-turn sc "q" "a")
        (llm:save-conversation store sc))
      (is (= 3 (%live-parts g)))
      ;; Another object of the id: one part, the three gone.
      (llm:save-conversation
       store (llm:stored-conversation-from-json
              (llm:stored-conversation-to-json sc)))
      (is (= 1 (%live-parts g)))
      (is (eq t (llm:delete-conversation store id)))
      (is (= 0 (%live-parts g))))))

(test turn-store-a-load-is-whole-beside-a-delete
  ;; A load that has found its conversation is not overtaken by a
  ;; delete: it answers the whole conversation, never an emptied one.
  (with-turn-graph (g)
    (let* ((store (cv:make-turn-conversation-store g))
           (sc (llm:new-conversation store "ada"))
           (id (llm:stored-conversation-id sc))
           (found (bt:make-semaphore))
           (deleter nil)
           (loaded nil))
      (llm:record-turn sc "q" "a")
      (llm:save-conversation store sc)
      (let ((cv::*turn-store-hook*
              (lambda (event &optional size)
                (declare (ignore size))
                (when (eq event :head-read)
                  (bt:signal-semaphore found)
                  (sleep 0.5)))))
        (setf deleter
              (bt:make-thread
               (lambda ()
                 (bt:wait-on-semaphore found :timeout 10)
                 (llm:delete-conversation store id))))
        (setf loaded (llm:load-conversation store id)))
      (bt:join-thread deleter)
      (is (not (null loaded)))
      (is (= 2 (length (llm:conversation-messages
                        (llm:stored-conversation-conversation loaded)))))
      (is (null (llm:load-conversation store id))))))

(test turn-store-what-is-no-id
  (with-turn-graph (g)
    (let ((store (cv:make-turn-conversation-store g)))
      (llm:new-conversation store "ada")
      (is (null (llm:load-conversation store 42)))
      (is (null (llm:load-conversation store nil)))
      (is (null (llm:delete-conversation store 42)))
      (is (null (llm:delete-conversation store nil)))
      (is (= 1 (length (llm:conversation-summaries store "ada")))))))

(test turn-store-list-skips-an-unreadable-conversation
  ;; A head whose JSON no longer parses is skipped with a warning;
  ;; the owner's other conversations are listed.
  (with-turn-graph (g)
    (let* ((store (cv:make-turn-conversation-store g))
           (bad (llm:new-conversation store "ada" :title "bad"))
           (good (llm:new-conversation store "ada" :title "good"))
           (gdb:*graph* g)
           (warned 0))
      (declare (ignorable good))
      (gdb:with-transaction (:graph g)
        (let ((copy (gdb:copy
                     (first (gdb:index-lookup
                             g 'cv::turn-conversation-vertex 'cv::cv-id
                             (llm:stored-conversation-id bad))))))
          (setf (cv::cv-head copy) "{not json")
          (gdb:save copy)))
      (let ((listed (handler-bind ((warning
                                     (lambda (w)
                                       (incf warned)
                                       (muffle-warning w))))
                      (llm:list-conversations store "ada"))))
        (is (equal '("good")
                   (mapcar #'llm:stored-conversation-title listed)))
        (is (= 1 warned))))))
