;;;; memory/links.lisp -- which relations are links (#110).
;;;; A belief of a link relation whose object is a thing is stored as
;;;; the edge between the two things' nodes (the engine's link claims,
;;;; kraison/vivace-graph#630; docs/agent-memory.md, "Links").

(in-package #:cl-llm.memory)

(defparameter +links-package+ "CL-LLM.MEMORY.LINKS"
  "The package of the link classes.  It uses nothing, so a relation
named as a COMMON-LISP symbol, or as a class of this package, collides
with nothing.")

(defun %links-package ()
  (or (find-package +links-package+)
      (make-package +links-package+ :use '())))

(defun declare-link-relation (relation)
  "Declare RELATION, a canonical string, a link: from now on a belief
of it whose object is a thing is stored as an edge.  Idempotent.
Returns the link class's name.  Trap: a link is one for every store of
the image, and a store that already holds RELATION between two things
as vertex beliefs refuses its first edge."
  (%check-relation relation)
  (or (st:claim-link-class 'belief relation)
      (st:create-claim-link
       'belief (intern (string-upcase relation) (%links-package)))))

(defun link-relations ()
  "The relations declared links, sorted."
  (sort (mapcar #'st:claim-link-relation (st:claim-link-classes 'belief))
        #'string<))

(defun restore-link-relations
    (&optional (system-directory gdb:*system-directory*))
  "Bring back the link classes earlier images declared, from
SYSTEM-DIRECTORY's schema manifest.  Call it before opening a store:
the engine refuses to open one whose schema names a class the image
lacks.  Returns LINK-RELATIONS."
  (%links-package)
  (gdb:materialize-schema system-directory
                          :namespaces (list +links-package+))
  (link-relations))
