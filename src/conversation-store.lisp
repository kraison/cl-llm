;;;; conversation-store.lisp -- the store protocol, and a file store
;;;; (#89).  docs/conversations.md, "Stores".

(in-package #:cl-llm)

(defgeneric save-conversation (store sc)
  (:documentation "Write SC to STORE, replacing any earlier version.
Returns SC."))

(defgeneric load-conversation (store id &key owner)
  (:documentation "The stored conversation ID in STORE, or NIL when
there is none, or when OWNER is given and differs."))

(defgeneric list-conversations (store owner)
  (:documentation "OWNER's stored conversations, newest UPDATED first."))

(defgeneric conversation-summaries (store owner)
  (:documentation "OWNER's conversations as CONVERSATION-SUMMARYs,
newest UPDATED first; ties by CREATED newest first, then by id."))

(defgeneric delete-conversation (store id &key owner)
  (:documentation "Remove ID from STORE.  T when a conversation was
removed; NIL when there is none, or when OWNER is given and differs.
The file store holds no id that is not canonical, and answers NIL for
one.  Each store has its own method."))

(defgeneric current-conversation (store owner)
  (:documentation "OWNER's current stored conversation, or NIL."))

;;; What a store lists: no messages, no annotations, only enough to
;;; choose one.

(defclass conversation-summary ()
  ((id :initarg :id :reader conversation-summary-id)
   (title :initarg :title :initform nil :reader conversation-summary-title)
   (created :initarg :created :initform 0
            :reader conversation-summary-created)
   (updated :initarg :updated :initform 0
            :reader conversation-summary-updated)
   (current-p :initarg :current-p :initform nil
              :reader conversation-summary-current-p)
   (turns :initarg :turns :initform 0 :reader conversation-summary-turns
          :documentation "The count of turn annotations."))
  (:documentation "A conversation as a store lists it."))

(defun make-conversation-summary (&key id title created updated current-p
                                       turns)
  (make-instance 'conversation-summary
                 :id id :title title :created created :updated updated
                 :current-p current-p :turns turns))

(defgeneric make-conversation-current (store sc)
  (:documentation "Make SC its owner's current conversation and every
other of theirs not, saving what changed.  Returns SC."))

(defgeneric new-conversation (store owner &key title system parameters
                                               model)
  (:documentation "A fresh stored conversation for OWNER, saved and made
current; the previous current one is kept, no longer current."))

;;; Methods any store gets from the four primitives above.

(defmethod current-conversation (store owner)
  (find-if #'stored-conversation-current-p
           (list-conversations store owner)))

(defun conversation-summary-before-p (a b)
  "A is listed before B: newest UPDATED, then newest CREATED, then id.
The order CONVERSATION-SUMMARIES answers in, for a store's own method."
  (let ((ua (conversation-summary-updated a))
        (ub (conversation-summary-updated b)))
    (cond ((/= ua ub) (> ua ub))
          ((/= (conversation-summary-created a)
               (conversation-summary-created b))
           (> (conversation-summary-created a)
              (conversation-summary-created b)))
          (t (string< (conversation-summary-id a)
                      (conversation-summary-id b))))))

(defmethod conversation-summaries (store owner)
  (sort (mapcar (lambda (sc)
                  (make-conversation-summary
                   :id (stored-conversation-id sc)
                   :title (stored-conversation-title sc)
                   :created (stored-conversation-created sc)
                   :updated (stored-conversation-updated sc)
                   :current-p (and (stored-conversation-current-p sc) t)
                   :turns (length (stored-conversation-turns sc))))
                (copy-list (list-conversations store owner)))
        #'conversation-summary-before-p))

(defmethod make-conversation-current (store sc)
  (let ((id (stored-conversation-id sc)))
    (dolist (other (list-conversations store (stored-conversation-owner sc)))
      (let ((want (string= id (stored-conversation-id other))))
        (unless (eq want (and (stored-conversation-current-p other) t))
          (setf (stored-conversation-current-p other) want)
          (save-conversation store other))))
    (setf (stored-conversation-current-p sc) t)
    (save-conversation store sc)))

(defmethod new-conversation (store owner &key title system parameters
                                              model)
  (let ((sc (make-stored-conversation :owner owner :title title
                                      :system system :model model
                                      :parameters parameters)))
    (save-conversation store sc)
    (make-conversation-current store sc)))

;;; The file store: one <id>.json per conversation.

(defclass file-conversation-store ()
  ((directory :initarg :directory
              :reader file-conversation-store-directory))
  (:documentation "Stored conversations as <id>.json files in one
directory.  For scripts and tests; a server wants a database."))

(defun make-file-conversation-store (directory)
  (let ((dir (uiop:ensure-directory-pathname directory)))
    (ensure-directories-exist dir)
    (make-instance 'file-conversation-store :directory dir)))

(defun %conversation-path (store id &optional (type "json"))
  (merge-pathnames (make-pathname :name id :type type)
                   (file-conversation-store-directory store)))

(defmethod save-conversation ((store file-conversation-store) sc)
  ;; Through a temporary file and a rename, so a crash never leaves
  ;; half a record behind.
  (let ((id (stored-conversation-id sc)))
    (unless (%canonical-id-p id)
      (error 'c:llm-parse-error
             :message (format nil "conversation id ~s is not [a-z0-9-]+"
                              id)))
    (let ((tmp (%conversation-path store id "tmp")))
      (with-open-file (s tmp :direction :output :if-exists :supersede
                             :external-format :utf-8)
        (write-string (stored-conversation-to-json sc) s))
      (uiop:rename-file-overwriting-target tmp (%conversation-path store id))))
  sc)

(defun %read-conversation-file (path)
  (stored-conversation-from-json
   (uiop:read-file-string path :external-format :utf-8)))

(defmethod load-conversation ((store file-conversation-store) id
                              &key owner)
  (when (%canonical-id-p id)          ; never a path from outside
    (let ((path (%conversation-path store id)))
      (when (probe-file path)
        (let ((sc (%read-conversation-file path)))
          (when (or (null owner)
                    (equal owner (stored-conversation-owner sc)))
            sc))))))

(defmethod list-conversations ((store file-conversation-store) owner)
  (let ((found '()))
    (dolist (path (uiop:directory-files
                   (file-conversation-store-directory store) "*.json"))
      (handler-case
          (let ((sc (%read-conversation-file path)))
            (when (equal owner (stored-conversation-owner sc))
              (push sc found)))
        (error (e)
          (warn "skipping unreadable conversation file ~a: ~a" path e))))
    (sort found #'> :key #'stored-conversation-updated)))

(defmethod delete-conversation ((store file-conversation-store) id
                                &key owner)
  ;; With no owner asked, a file that does not parse can still go.
  (when (%canonical-id-p id)
    (let ((path (%conversation-path store id)))
      (when (and (probe-file path)
                 (or (null owner)
                     (ignore-errors
                      (load-conversation store id :owner owner))))
        (delete-file path)
        t))))
