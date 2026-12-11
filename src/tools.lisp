;;;; tools.lisp -- deftool and JSON schema derivation.
;;;;
;;;; A tool is an ordinary Lisp function: deftool expands to a plain DEFUN plus
;;;; a registration form, and the tool loop calls it in-process. Tool bodies
;;;; therefore close over whatever a normal function closes over -- live
;;;; database handles, open transactions, special bindings.
;;;;
;;;; SECURITY: the MODEL chooses the arguments. A narrow tool is bounded by its
;;;; schema; a general escape hatch such as (deftool run-query (sql) ...) is
;;;; not, and grants the model arbitrary execution. Prefer narrow tools, and
;;;; treat every argument as untrusted input.

(in-package #:cl-llm)

(defclass tool ()
  ((name :initarg :name :reader tool-name :type string)
   (description :initarg :description :reader tool-description :type string)
   (schema :initarg :schema :reader tool-schema
           :documentation "A JSON Schema object describing the parameters.")
   (function :initarg :function :reader tool-function)
   (parameter-names :initarg :parameter-names :reader tool-parameter-names
                     :initform nil
                     :documentation "Parameter names, as downcased strings,
in the declaration order, computed by MAKE-TOOL when the tool is built.
CALL-TOOL uses this -- rather than re-deriving order from the schema's
\"required\" list plus an alphabetical sort of whatever remains -- because a
hash-table's iteration order is unspecified and an alphabetical sort does not
match the Lisp function's actual (declaration-order) lambda list. Both would
silently swap two optional parameters declared out of alphabetical order.")
   (parameter-specs :initarg :parameter-specs :reader tool-parameter-specs
                     :initform nil
                     :documentation "PARAMETER-SPEC structs, one per declared
parameter, in the same declaration order as PARAMETER-NAMES. Computed by
MAKE-TOOL when the tool is built, so POSITIONAL-ARGUMENTS never has to
re-derive requiredness or default values from the JSON schema -- which
cannot represent \"no default\" and \"default is NIL\" distinguishably once
the value has round-tripped through JSON.")
   (whole-arguments-p :initarg :whole-arguments-p :initform nil
                      :reader tool-whole-arguments-p
                      :documentation "True for a MAKE-SCHEMA-TOOL tool:
its function takes the decoded arguments object, not positional
arguments (#106)."))
  (:documentation "A Lisp function the model may call, plus its schema."))

(defstruct (parameter-spec (:constructor make-parameter-spec (name required-p default)))
  "One DEFTOOL parameter's binding contract: its downcased NAME, whether the
model must supply it (REQUIRED-P), and the Lisp-side value to bind when it is
omitted (DEFAULT -- meaningless when REQUIRED-P is true)."
  (name "" :type string)
  (required-p t)
  (default nil))

(defvar *tools-registry* (make-hash-table :test 'equal)
  "Maps tool name (string) to TOOL.")

(defun register-tool (tool)
  (setf (gethash (tool-name tool) *tools-registry*) tool))

(defun unregister-tool (name)
  (remhash (string-downcase (string name)) *tools-registry*))

(defun find-tool (designator)
  "Resolve DESIGNATOR -- a TOOL, a symbol, or a string -- to a TOOL."
  (etypecase designator
    (tool designator)
    ((or symbol string)
     (let ((name (string-downcase (string designator))))
       (or (gethash name *tools-registry*)
           (error 'c:llm-tool-error
                  :tool-name name
                  :underlying "No such tool is registered. Define it with deftool."))))))

;;; Schema derivation

(defun json-type-name (type)
  "Map a cl-llm parameter type to a JSON Schema type name."
  (case type
    (string "string")
    (integer "integer")
    (number "number")
    (boolean "boolean")
    (t (error "Unsupported tool parameter type ~s. Use string, integer, ~
               number, boolean, or (list <type>)." type))))

(defun type-schema (type)
  "The JSON Schema fragment for TYPE."
  (if (and (consp type) (eq (first type) 'list))
      (json:jobject :type "array"
                    :items (json:jobject :type (json-type-name (second type))))
      (json:jobject :type (json-type-name type))))

(defun enum-spec-p (spec)
  "True when SPEC is an enum, e.g. (units :celsius :fahrenheit).
A spec list is distinguished by its second element being :type, :default, or
:optional; anything else keyword-ish is an enum member."
  (and (consp spec)
       (cdr spec)
       (not (member (second spec) '(:type :default :optional)))))

(defun parameter-spec-of (spec)
  "Return the PARAMETER-SPEC describing one deftool parameter SPEC.
This is the single source of truth for both schema derivation and call-time
binding, computed once at DEFTOOL macroexpansion time -- rather than each
re-deriving requiredness or defaults independently (which is how a JSON
schema and the actual Lisp call convention drift apart)."
  (cond
    ;; Bare symbol: required string.
    ((symbolp spec)
     (make-parameter-spec (string-downcase (string spec)) t nil))
    ;; Enum: (units :celsius :fahrenheit)
    ((enum-spec-p spec)
     (make-parameter-spec (string-downcase (string (first spec))) t nil))
    ;; Spec list: (depth :type integer :default 1 :optional t)
    ((consp spec)
     (destructuring-bind (name &key (type 'string) (default nil default-p)
                                    (optional nil))
         spec
       (declare (ignore type))
       (make-parameter-spec (string-downcase (string name))
                             (not (or optional default-p))
                             default)))
    (t (error "Malformed tool parameter specification: ~s" spec))))

(defun parameter-schema (spec)
  "Return (values NAME SCHEMA REQUIRED-P) for one parameter SPEC."
  (cond
    ;; Bare symbol: required string.
    ((symbolp spec)
     (values (string-downcase (string spec)) (json:jobject :type "string") t))
    ;; Enum: (units :celsius :fahrenheit)
    ((enum-spec-p spec)
     (values (string-downcase (string (first spec)))
             (json:jobject :type "string"
                           :enum (map 'vector
                                      (lambda (v) (string-downcase (string v)))
                                      (rest spec)))
             t))
    ;; Spec list: (depth :type integer :default 1 :optional t)
    ((consp spec)
     (destructuring-bind (name &key (type 'string) (default nil default-p)
                                    (optional nil))
         spec
       (let ((schema (type-schema type)))
         ;; A NIL default (whether never declared, or declared explicitly as
         ;; :default nil) must not appear in the schema at all: writing it
         ;; straight into the hash-table bypasses JOBJECT/JVALUE's
         ;; nil-omission convention, and jzon would serialize it as the
         ;; nonsense "default": false (see src/json.lisp's header). Routing
         ;; a real default through JVALUE lets :true/:false serialize as
         ;; proper JSON booleans instead of erroring or uppercasing.
         (when default
           (setf (gethash "default" schema) (json:jvalue default)))
         (values (string-downcase (string name))
                 schema
                 (not (or optional default-p))))))
    (t (error "Malformed tool parameter specification: ~s" spec))))

(defun derive-schema (parameters)
  "Derive a JSON Schema object from a deftool lambda list."
  (let ((properties (make-hash-table :test 'equal))
        (required '())
        (all-optional nil))
    (dolist (spec parameters)
      (cond
        ((eq spec '&optional) (setf all-optional t))
        ((member spec '(&key &rest))
         (error "~s is not supported in a deftool lambda list. Tools are called ~
                 positionally from a decoded JSON object; use :optional or ~
                 :default to make a parameter optional." spec))
        (t
         (multiple-value-bind (name schema requiredp) (parameter-schema spec)
           (setf (gethash name properties) schema)
           (when (and requiredp (not all-optional))
             (push name required))))))
    (json:jobject :type "object"
                  :properties properties
                  :required (coerce (nreverse required) 'vector))))

;;; deftool

(defun parameter-lambda-variable (spec)
  "The Lisp variable name for one parameter SPEC."
  (if (symbolp spec) spec (first spec)))

(defun optional-spec-p (spec)
  "True when SPEC declares :default or :optional, and so cannot be a required
positional parameter."
  (and (consp spec)
       (not (enum-spec-p spec))
       (destructuring-bind (name &key type (default nil default-p) optional)
           spec
         (declare (ignore name type))
         (or default-p optional (and default t)))))

(defun parameter-lambda-list (parameters)
  "Convert a deftool lambda list into an ordinary Lisp lambda list.
An &OPTIONAL marker is inserted automatically before the first optional
parameter, because (defun f (a (b 10))) is a syntax error -- a default is only
legal after &optional."
  (let ((result '())
        (in-optional nil))
    (dolist (spec parameters (nreverse result))
      (cond
        ((eq spec '&optional)
         (unless in-optional (setf in-optional t) (push '&optional result)))
        ((member spec '(&key &rest))
         (error "~s is not supported in a deftool lambda list; use :optional or ~
                 :default instead." spec))
        (t
         (let ((variable (parameter-lambda-variable spec)))
           (cond
             ((optional-spec-p spec)
              (unless in-optional (setf in-optional t) (push '&optional result))
              (let ((default (getf (rest spec) :default)))
                (push (if default (list variable default) variable) result)))
             (in-optional (push variable result))
             (t (push variable result)))))))))

(defun parameter-names (parameters)
  "The Lisp variable names PARAMETERS declares, as downcased strings, in
declaration order. This is the order CALL-TOOL uses to turn the model's
decoded JSON object back into a positional argument list; it must match
PARAMETER-LAMBDA-LIST's variable order exactly, so it is derived the same way
-- by walking PARAMETERS once, skipping only the &OPTIONAL marker (DEFTOOL
rejects &KEY and &REST elsewhere)."
  (loop for spec in parameters
        unless (eq spec '&optional)
          collect (string-downcase (string (parameter-lambda-variable spec)))))

(defun make-tool (name description parameters function)
  "A TOOL from a DEFTOOL lambda list and a FUNCTION of those parameters
in declaration order.  Not registered: closure tools are built per
graph or per scope, not per image (agent-tools design SS4)."
  (check-type description string)
  (make-instance 'tool
                 :name (string-downcase (string name))
                 :description description
                 :schema (derive-schema parameters)
                 :function function
                 :parameter-names (parameter-names parameters)
                 :parameter-specs (mapcar #'parameter-spec-of
                                          (remove '&optional parameters))))

(defun make-schema-tool (name description schema function)
  "A TOOL whose arguments are given by SCHEMA, a JSON Schema object as a
hash table, sent to the provider as it is.  FUNCTION takes one argument:
the decoded arguments, a hash table with string keys, empty when the
model sent none.  For arguments a DEFTOOL lambda list cannot say: an
array of objects, an object in an object.  Not registered (#106)."
  (check-type description string)
  (check-type schema hash-table)
  (make-instance 'tool
                 :name (string-downcase (string name))
                 :description description
                 :schema schema
                 :function function
                 :whole-arguments-p t))

(defun copy-tool (tool &key (function (tool-function tool)))
  "A new TOOL like TOOL -- name, description, schema, argument order --
with FUNCTION as its body.  Not registered (the harness wraps tools
this way, #85)."
  (make-instance 'tool
                 :name (tool-name tool)
                 :description (tool-description tool)
                 :schema (tool-schema tool)
                 :function function
                 :parameter-names (tool-parameter-names tool)
                 :parameter-specs (tool-parameter-specs tool)
                 :whole-arguments-p (tool-whole-arguments-p tool)))

(defmacro deftool (name parameters docstring &body body)
  "Define NAME as an ordinary function AND register it as a tool the model may
call. The JSON schema is derived from PARAMETERS and DOCSTRING.

PARAMETERS entries are one of:
  city                          -- required string
  (units :celsius :fahrenheit)  -- required enum
  (depth :type integer)         -- required integer
  (limit :type integer :default 10) -- optional, defaulted
  (ids :type (list string))     -- required array of strings
  (note :type string :optional t)   -- optional

Types: string, integer, number, boolean, (list <type>).

The expansion is a plain DEFUN plus a REGISTER-TOOL call -- nothing is hidden,
and the function remains callable directly from Lisp."
  (check-type docstring string "a docstring: the model relies on it to decide
when to call this tool")
  (let ((lambda-list (parameter-lambda-list parameters)))
    `(progn
       (defun ,name ,lambda-list
         ,docstring
         ,@body)
       (register-tool
        (make-tool ',name ,docstring ',parameters #',name))
       ',name)))

;;; Calling

(defun positional-arguments (tool arguments)
  "Order ARGUMENTS (a hash-table of decoded JSON arguments, string keys, or
NIL) to match TOOL's declared parameter order, per TOOL's PARAMETER-SPECS.
The model returns a JSON object; the Lisp function takes positional
arguments, so DEFTOOL's declaration order -- recorded on TOOL at
macroexpansion time, not reconstructed from the schema's hash-table property
order -- is the contract.

Each declared parameter is looked up by its own (string) name via GETHASH's
second, present-p, return value -- not the truthiness of the value -- so a
supplied JSON false (which reads as NIL) is distinguishable from an omitted
argument. An omitted required parameter signals LLM-TOOL-ERROR naming the
tool and the missing parameter, rather than silently passing NIL into the
tool body. An omitted optional gets its declared default -- the same value
DEFUN's lambda list would supply -- never a bare NIL substituted for it.
Matching is done directly against ARGUMENTS' string keys, so no
model-supplied key, recognized or not, is ever interned (see the SECURITY
note at the top of this file: tool arguments are untrusted input, and
keywords are not garbage-collected)."
  (loop for spec in (tool-parameter-specs tool)
        collect
        (multiple-value-bind (value presentp)
            (if arguments (gethash (parameter-spec-name spec) arguments) (values nil nil))
          (cond
            (presentp value)
            ((parameter-spec-required-p spec)
             (error 'c:llm-tool-error
                    :tool-name (tool-name tool)
                    :underlying (format nil "Missing required parameter ~s."
                                        (parameter-spec-name spec))))
            (t (parameter-spec-default spec))))))

(defun call-tool (tool arguments)
  "Invoke TOOL with ARGUMENTS, a hash-table of decoded JSON arguments.
Signals LLM-TOOL-ERROR if the tool body signals, or if a required argument is
missing, so a misbehaving model or tool cannot crash the loop opaquely."
  (handler-case
      (if (tool-whole-arguments-p tool)
          (funcall (tool-function tool)
                   (or arguments (make-hash-table :test 'equal)))
          (apply (tool-function tool)
                 (positional-arguments tool arguments)))
    (c:llm-error (e) (error e))
    (error (e)
      (error 'c:llm-tool-error :tool-name (tool-name tool)
                               :underlying (princ-to-string e)))))
