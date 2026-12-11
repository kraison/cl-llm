;;;; conversation-vivace/turn-store.lisp -- a conversation as a head and
;;;; the parts a save appended (#103).  Parts are reached only through
;;;; an edge from the head.  Every operation binds GRAPH-DB:*GRAPH* to
;;;; the store's graph.  docs/conversations.md, "The graph store".

(in-package #:cl-llm.conversation.vivace)

(defvar *turn-store-hook* nil
  "Tests' window on the store: called with :PART-WRITTEN and the JSON's
length, with :PART-READ, and with :HEAD-READ when a load has found its
conversation.  Nothing else observes it.")

(defmacro define-turn-conversation-store (graph-name)
  "Declare the turn store's vertices, edge and indexes in GRAPH-NAME.
Call before the graph is opened.  Returns GRAPH-NAME."
  `(progn
     (gdb:def-vertex turn-conversation-vertex ()
       ((cv-id       :type string)
        (cv-owner    :type string)
        (cv-title)
        (cv-created  :type integer)
        (cv-updated  :type integer)
        (cv-current  :type boolean)
        (cv-head     :type string)
        (cv-messages :type integer)
        (cv-turns    :type integer)
        (cv-saved    :type integer))
       ,graph-name)
     (gdb:def-vertex turn-conversation-part ()
       ((cp-place :type integer)
        (cp-json  :type string))
       ,graph-name)
     (gdb:def-edge turn-conversation-part-edge ()
       ()
       ,graph-name)
     (gdb:def-index turn-conversation-vertex cv-id ,graph-name
       :name turn-cv-id-index)
     (gdb:def-index turn-conversation-vertex cv-owner ,graph-name
       :name turn-cv-owner-index)
     ',graph-name))

(defclass turn-conversation-store ()
  ((graph :initarg :graph :reader turn-conversation-store-graph)
   (lock :initform (bt:make-lock "cl-llm turn conversation store")
         :reader turn-conversation-store-lock))
  (:documentation "Stored conversations in a borrowed graph-db graph
whose name was declared with DEFINE-TURN-CONVERSATION-STORE."))

(defun make-turn-conversation-store (graph)
  (make-instance 'turn-conversation-store :graph graph))

;;; Every save gives the head a new token and leaves it on the object
;;; as its mark.  A save may append only when the object's mark is the
;;; head's token: then nothing else was saved since this object was
;;; loaded or saved.  Counts alone cannot tell (#103).

(defvar *turn-token-random* nil)

(uiop:register-image-restore-hook
 (lambda () (setf *turn-token-random* nil)) nil)

(defun %turn-token ()
  (random (expt 2 62)
          (or *turn-token-random*
              (setf *turn-token-random* (make-random-state t)))))

(defun %turn-mark (store token)
  (list :store store :token token))

(defun %turn-mark-matches-p (sc store token)
  (let ((mark (llm:stored-conversation-store-mark sc)))
    (and (consp mark)
         (eq (getf mark :store) store)
         (eql (getf mark :token) token))))

;;; Vertices and edges.

(defun %turn-head-vertices (store owner)
  (gdb:index-lookup (turn-conversation-store-graph store)
                    'turn-conversation-vertex 'cv-owner
                    (%owner-key owner)))

(defun %turn-head-vertex (store id)
  (first (gdb:index-lookup (turn-conversation-store-graph store)
                           'turn-conversation-vertex 'cv-id id)))

(defun %turn-part-edges (vertex)
  (gdb:outgoing-edges vertex
                      :edge-type 'turn-conversation-part-edge))

(defun %turn-parts (graph vertex)
  "VERTEX's part vertices, in place order."
  (sort (loop for edge in (%turn-part-edges vertex)
              for part = (gdb:lookup-vertex (gdb:to edge) :graph graph)
              when part collect part)
        #'< :key #'cp-place))

(defun %turn-write-head (store sc vertex token)
  "Write SC's head with TOKEN, updating VERTEX or making one when it is
NIL."
  (let* ((graph (turn-conversation-store-graph store))
         (c (llm:stored-conversation-conversation sc))
         (messages (length (llm:conversation-messages c)))
         (turns (length (llm:stored-conversation-turns sc))))
    (let ((id (llm:stored-conversation-id sc))
          (owner (%owner-key (llm:stored-conversation-owner sc)))
          (title (llm:stored-conversation-title sc))
          (created (llm:stored-conversation-created sc))
          (updated (llm:stored-conversation-updated sc))
          (current (and (llm:stored-conversation-current-p sc) t))
          (head (llm:stored-conversation-head-json sc)))
      (if vertex
          (let ((copy (gdb:copy vertex)))
            (setf (cv-id copy) id (cv-owner copy) owner
                  (cv-title copy) title (cv-created copy) created
                  (cv-updated copy) updated (cv-current copy) current
                  (cv-head copy) head (cv-messages copy) messages
                  (cv-turns copy) turns (cv-saved copy) token)
            (gdb:save copy)
            copy)
          (make-turn-conversation-vertex
           :cv-id id :cv-owner owner :cv-title title
           :cv-created created :cv-updated updated :cv-current current
           :cv-head head :cv-messages messages :cv-turns turns
           :cv-saved token :graph graph)))))

(defun %turn-write-part (store sc vertex place messages-from turns-from)
  "Write one part beyond MESSAGES-FROM and TURNS-FROM, edged from VERTEX."
  (let* ((graph (turn-conversation-store-graph store))
         (json (llm:stored-conversation-part-json
                sc :messages-from messages-from :turns-from turns-from))
         (part (make-turn-conversation-part
                :cp-place place :cp-json json :graph graph)))
    (make-turn-conversation-part-edge :from vertex :to part :graph graph)
    (when *turn-store-hook*
      (funcall *turn-store-hook* :part-written (length json)))
    part))

(defun %turn-remove-parts (graph vertex)
  "Soft-delete VERTEX's part edges and part vertices."
  (dolist (edge (%turn-part-edges vertex))
    (let ((part (gdb:lookup-vertex (gdb:to edge) :graph graph)))
      (gdb:mark-deleted edge)
      (when part
        (gdb:mark-deleted part)))))

(defun %turn-set-current (vertex want)
  "Set VERTEX's current flag, and the same key in its head JSON."
  (let* ((copy (gdb:copy vertex))
         (head (cl-llm.json:parse (cv-head vertex))))
    (setf (gethash "current" head) (and want t)
          (cv-current copy) (and want t)
          (cv-head copy) (cl-llm.json:to-json head))
    (gdb:save copy)))

;;; Saving under the store's lock.

(defun %turn-save-under-lock (store sc)
  (let* ((graph (turn-conversation-store-graph store))
         (gdb:*graph* graph)
         (c (llm:stored-conversation-conversation sc))
         (messages (length (llm:conversation-messages c)))
         (turns (length (llm:stored-conversation-turns sc)))
         (id (llm:stored-conversation-id sc))
         (token (%turn-token)))
    (gdb:with-transaction (:graph graph)
      (let ((vertex (%turn-head-vertex store id)))
        (cond
          ((null vertex)
           (let ((head (%turn-write-head store sc nil token)))
             (when (or (plusp messages) (plusp turns))
               (%turn-write-part store sc head 0 0 0))))
          ((and (%turn-mark-matches-p sc store (cv-saved vertex))
                (>= messages (cv-messages vertex))
                (>= turns (cv-turns vertex)))
           (let ((saved-messages (cv-messages vertex))
                 (saved-turns (cv-turns vertex)))
             (%turn-write-head store sc vertex token)
             (when (or (> messages saved-messages)
                       (> turns saved-turns))
               ;; A part's place is how much was saved before it:
               ;; each appended part adds something, so it only grows.
               (%turn-write-part store sc vertex
                                 (+ saved-messages saved-turns)
                                 saved-messages saved-turns))))
          (t
           (%turn-remove-parts graph vertex)
           (let ((head (%turn-write-head store sc vertex token)))
             (when (or (plusp messages) (plusp turns))
               (%turn-write-part store sc head 0 0 0)))))))
    (setf (llm:stored-conversation-store-mark sc)
          (%turn-mark store token))
    sc))

(defmethod llm:save-conversation ((store turn-conversation-store) sc)
  (bt:with-lock-held ((turn-conversation-store-lock store))
    (%turn-save-under-lock store sc)))

;;; Reading.

(defun %turn-load-vertex (store vertex)
  "Load VERTEX's conversation whole, in part order, and set its mark."
  (let* ((graph (turn-conversation-store-graph store))
         (gdb:*graph* graph)
         (parts (%turn-parts graph vertex))
         (jsons (mapcar (lambda (part)
                          (when *turn-store-hook*
                            (funcall *turn-store-hook* :part-read))
                          (cp-json part))
                        parts))
         (sc (llm:stored-conversation-from-head-and-parts
              (cv-head vertex) jsons)))
    (setf (llm:stored-conversation-store-mark sc)
          (%turn-mark store (cv-saved vertex)))
    sc))

(defmethod llm:load-conversation ((store turn-conversation-store) id
                                  &key owner)
  (let* ((graph (turn-conversation-store-graph store))
         (gdb:*graph* graph))
    ;; Under the lock: a delete or a replace between the head and its
    ;; parts would answer a conversation emptied of its messages.
    (bt:with-lock-held ((turn-conversation-store-lock store))
      (let ((vertex (and (stringp id) (%turn-head-vertex store id))))
        ;; Another owner's is refused before a part is read.
        (when (and vertex
                   (or (null owner)
                       (equal (%owner-key owner) (cv-owner vertex))))
          (when *turn-store-hook*
            (funcall *turn-store-hook* :head-read))
          (%turn-load-vertex store vertex))))))

(defmethod llm:conversation-summaries ((store turn-conversation-store)
                                       owner)
  (let* ((graph (turn-conversation-store-graph store))
         (gdb:*graph* graph))
    (sort (loop for vertex in (%turn-head-vertices store owner)
                collect (llm:make-conversation-summary
                         :id (cv-id vertex)
                         :title (cv-title vertex)
                         :created (cv-created vertex)
                         :updated (cv-updated vertex)
                         :current-p (and (cv-current vertex) t)
                         :turns (cv-turns vertex)))
          #'llm:conversation-summary-before-p)))

(defmethod llm:current-conversation ((store turn-conversation-store) owner)
  (let* ((graph (turn-conversation-store-graph store))
         (gdb:*graph* graph))
    (bt:with-lock-held ((turn-conversation-store-lock store))
      (let ((vertex (find-if (lambda (v) (cv-current v))
                             (%turn-head-vertices store owner))))
        (when vertex
          (%turn-load-vertex store vertex))))))

(defmethod llm:make-conversation-current ((store turn-conversation-store) sc)
  (let* ((graph (turn-conversation-store-graph store))
         (gdb:*graph* graph)
         (id (llm:stored-conversation-id sc))
         (owner (%owner-key (llm:stored-conversation-owner sc))))
    (bt:with-lock-held ((turn-conversation-store-lock store))
      (gdb:with-transaction (:graph graph)
        (dolist (vertex (%turn-head-vertices store owner))
          (let ((want (string= id (cv-id vertex))))
            (unless (eq want (and (cv-current vertex) t))
              (%turn-set-current vertex want)))))
      (setf (llm:stored-conversation-current-p sc) t)
      (%turn-save-under-lock store sc)
      sc)))

(defmethod llm:list-conversations ((store turn-conversation-store) owner)
  "Loads each of OWNER's conversations whole: correct, and the slow way.
Prefer CONVERSATION-SUMMARIES."
  (let* ((graph (turn-conversation-store-graph store))
         (gdb:*graph* graph))
    (sort (bt:with-lock-held ((turn-conversation-store-lock store))
            (loop for vertex in (%turn-head-vertices store owner)
                  for sc = (handler-case
                               (%turn-load-vertex store vertex)
                             (error (e)
                               (warn "skipping unreadable conversation ~
~a: ~a"
                                     (cv-id vertex) e)
                               nil))
                  when sc collect sc))
          #'> :key #'llm:stored-conversation-updated)))

(defmethod llm:delete-conversation ((store turn-conversation-store) id
                                    &key owner)
  (let* ((graph (turn-conversation-store-graph store))
         (gdb:*graph* graph))
    (bt:with-lock-held ((turn-conversation-store-lock store))
      (let ((vertex (and (stringp id) (%turn-head-vertex store id))))
        (when (and vertex
                   (or (null owner)
                       (equal (%owner-key owner) (cv-owner vertex))))
          (gdb:with-transaction (:graph graph)
            (%turn-remove-parts graph vertex)
            (gdb:mark-deleted vertex))
          t)))))
