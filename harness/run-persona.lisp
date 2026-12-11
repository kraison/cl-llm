;;;; harness/run-persona.lisp -- one persona run, start to record
;;;; (spec SS6.3).  docs/agent-harness.md

(in-package #:cl-llm.harness)

(defun %resolve-tools (persona offered)
  "PERSONA's tools as LLM:TOOLs: a name resolves against OFFERED first,
then the deftool registry."
  (mapcar (lambda (designator)
            (cond ((typep designator 'llm:tool) designator)
                  ((find designator offered
                         :key #'llm:tool-name :test #'string-equal))
                  (t (handler-case (llm:find-tool designator)
                       (error ()
                         (%persona-error "persona ~a: no tool named ~s"
                                         (persona-name persona)
                                         designator))))))
          (persona-tools persona)))

(defun %call-with-conversation (conversation persona provider fn)
  "Call FN with CONVERSATION, or a fresh one, set up for PERSONA.  A
supplied conversation lends its messages only: its system, provider,
model and parameters come back on every exit."
  (if (null conversation)
      (funcall fn (llm:make-conversation
                   :system (persona-system persona)
                   :provider provider
                   :parameters (copy-list (persona-parameters persona))))
      (let ((system (llm:conversation-system conversation))
            (lent (llm:conversation-provider conversation))
            (model (llm:conversation-model conversation))
            (parameters (llm:conversation-parameters conversation)))
        (unwind-protect
             (progn
               (setf (llm:conversation-system conversation)
                     (persona-system persona)
                     (llm:conversation-provider conversation) provider
                     ;; NIL: the persona's provider names the model.
                     (llm:conversation-model conversation) nil
                     (llm:conversation-parameters conversation)
                     (copy-list (persona-parameters persona)))
               (funcall fn conversation))
          (setf (llm:conversation-system conversation) system
                (llm:conversation-provider conversation) lent
                (llm:conversation-model conversation) model
                (llm:conversation-parameters conversation) parameters)))))

(defun %fail (run condition)
  (setf (run-stop-reason run) :error
        (run-error run) condition))

(defun %on-start (run on-start)
  "Call ON-START with the admitted RUN; true when the run goes on.  An
error of its ends the run with :error."
  (if (null on-start)
      t
      (handler-case
          (progn (funcall on-start run) t)
        (error (e) (%fail run e) nil))))

(defun %execute (run persona input conversation offered)
  "Run PERSONA on INPUT, recording onto RUN.  Never signals."
  (handler-case
      (let* ((tools (mapcar (lambda (tool) (%wrap-tool tool run))
                            (%resolve-tools persona offered)))
             (provider (make-instance 'guarded-provider
                                      :inner (persona-make-provider persona)
                                      :persona persona :run run)))
        (%call-with-conversation
         conversation persona provider
         (lambda (c)
           (let ((response (llm:send c input
                                     :tools tools
                                     :max-tool-turns
                                     (persona-max-turns persona))))
             (setf (run-text run) (llm:response-text response)
                   (run-response run) response
                   (run-stop-reason run)
                   (llm:response-stop-reason response))))))
    (run-stop (stop)
      (if (run-stop-error-of stop)
          (%fail run (run-stop-error-of stop))
          (setf (run-stop-reason run) (run-stop-reason-of stop))))
    (llm:llm-tool-error (e)
      ;; Core's give-up after MAX-TOOL-TURNS names no tool.
      (if (and (null (llm:llm-error-tool-name e))
               (>= (run-turns run) (persona-max-turns persona)))
          (setf (run-stop-reason run) :max-turns)
          (%fail run e)))
    (error (e) (%fail run e))))

(defun run-persona (persona input &key conversation producer tools
                                          stop-when on-start)
  "Run PERSONA on INPUT (a string) and return a RUN recording what
happened and how it stopped.  CONVERSATION, when given, is continued:
the turn stays on success and is rolled back otherwise.  TOOLS are
LLM:TOOLs the caller offers; the persona's names choose among them.
STOP-WHEN, a function of no arguments, is asked before each request
and tool body and while waiting for a slot; true stops the run with
:stopped.  ON-START, a function of one argument, is called with the
admitted RUN before its first request; an error of its stops the
run with :error, as an error of STOP-WHEN's does.  Every failure is a
returned run; only an uncanonical PRODUCER signals."
  (let* ((id (make-run-id))
         (run (make-instance 'run
                             :id id :persona-name (persona-name persona)
                             :producer (run-producer-for
                                        (persona-name persona) id
                                        :producer producer)
                             :input input
                             :started (get-universal-time)))
         (start (%now))
         (*deadline* (and (persona-max-seconds persona)
                          (+ start (persona-max-seconds persona))))
         (*stop-when* stop-when)
         ;; STOP-WHEN is asked while a run waits: its error is the
         ;; run's, as anywhere else.
         (admission (handler-case (%admit persona)
                      (error (e) (%fail run e) :error))))
    (if (eq admission :ok)
        (unwind-protect
             (when (%on-start run on-start)
               (%execute run persona input conversation tools))
          (%release persona))
        (setf (run-stop-reason run) admission))
    (setf (run-finished run) (get-universal-time)
          (run-elapsed run) (- (%now) start))
    run))
