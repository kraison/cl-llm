;;;; openai.lisp -- OpenAI-compatible chat completions.
;;;;
;;;; Targets llama.cpp, Ollama, vLLM, and LM Studio. The shape differs from
;;;; Anthropic in ways worth naming: the system prompt is a message rather than
;;;; a field, content is a plain string rather than a parts array, tool
;;;; arguments arrive as a JSON *string* needing a second parse, and the stream
;;;; terminates with a literal [DONE] sentinel rather than a typed event.
;;;;
;;;; LIMITATION: streamed tool calls are not assembled. PARSE-STREAM-EVENT
;;;; below decodes far enough to terminate the stream cleanly and to pass
;;;; text deltas through, but a tool_calls delta in a streaming response is
;;;; silently ignored rather than accumulated into a TOOL-USE-PART. The
;;;; supported path for tool use on OpenAI-compatible endpoints is
;;;; non-streaming CHAT-REQUEST.

(in-package #:cl-llm)

;;; Encoding

(defun openai-encode-message (message)
  "Encode one message into a LIST of JSON message objects.
Anthropic bundles every tool result for a turn into ONE message with multiple
content parts; OpenAI instead requires ONE role \"tool\" message PER
tool_call_id. So a Lisp message whose parts are tool-result parts (exactly
what RUN-TOOL-LOOP produces after a parallel tool-call turn) must flat-map to
several JSON messages here, not one -- which is why this returns a list for
ENCODE-REQUEST to MAPCAN over, rather than a single object. A message with
co-present text and tool-result parts is not something the shared tool loop
ever produces (a tool-result message carries only tool-result parts), so
that combination is intentionally still resolved in favor of the tool
results, same as before this fix."
  (let* ((parts (message-content message))
         (tool-results (remove-if-not (lambda (p) (typep p 'tool-result-part)) parts)))
    (if tool-results
        (mapcar (lambda (tool-result)
                  (json:jobject :role "tool"
                                :tool_call_id (part-tool-use-id tool-result)
                                :content (princ-to-string (part-content tool-result))))
                tool-results)
        (let ((tool-uses (remove-if-not (lambda (p) (typep p 'tool-use-part)) parts))
              (text (with-output-to-string (out)
                      (dolist (part parts)
                        (when (typep part 'text-part)
                          (write-string (part-text part) out))))))
          (list
           (json:jobject
            :role (string-downcase (symbol-name (message-role message)))
            :content (if (string= text "") nil text)
            :tool_calls (when tool-uses
                          (map 'vector
                               (lambda (part)
                                 (json:jobject
                                  :id (part-id part)
                                  :type "function"
                                  :function (json:jobject
                                             :name (part-name part)
                                             :arguments (json:to-json
                                                         (or (part-arguments part)
                                                             (json:jobject))))))
                               tool-uses))))))))

(defun json-schema-format (schema &key (name "reply"))
  "The response_format object asking for a reply that matches SCHEMA, a
hash table of JSON Schema. NAME labels the schema for the server."
  (json:jobject :type "json_schema"
                :json_schema (json:jobject :name name :schema schema)))

(defun openai-chat-template-kwargs (kwargs)
  "KWARGS as a JSON object: a plist through JSON:JOBJECT, a hash table's values
through JSON:JVALUE, so :TRUE and :FALSE mean the same in both."
  (cond ((null kwargs) nil)
        ((hash-table-p kwargs)
         (let ((object (make-hash-table :test 'equal)))
           (maphash (lambda (key value)
                      (setf (gethash key object) (json:jvalue value)))
                    kwargs)
           object))
        (t (apply #'json:jobject kwargs))))

(defun openai-parameter-key (key)
  "KEY as a JSON object key: snake_case, as JSON:JOBJECT maps it."
  (if (stringp key)
      key
      (substitute #\_ #\- (string-downcase (string key)))))

(defun openai-parameter-object (parameters)
  "PARAMETERS, a plist, as a JSON object for a router's nested object.
A list value is a JSON array, T is true, and an explicit NIL is false --
unlike JSON:JOBJECT, which omits a NIL value (#101)."
  (when parameters
    (let ((object (make-hash-table :test 'equal)))
      (loop for (key value) on parameters by #'cddr
            do (setf (gethash (openai-parameter-key key) object)
                     (cond ((null value) nil)
                           ((listp value)
                            (map 'vector #'json:jvalue value))
                           (t (json:jvalue value)))))
      object)))

(defmethod encode-request ((provider openai-compatible-provider) conversation
                           &key stream tools)
  (let* ((parameters (conversation-parameters conversation))
         (system (conversation-system conversation))
         ;; MAPCAN, not MAP 'LIST: OPENAI-ENCODE-MESSAGE returns a list of
         ;; zero-or-more JSON messages per Lisp message, so this must flatten
         ;; rather than map one-to-one. Safe to NCONC -- each call returns a
         ;; freshly consed list with no shared structure.
         (messages (mapcan #'openai-encode-message
                           (conversation-messages conversation))))
    (json:to-json
     (json:jobject
      :model (model-for provider conversation)
      :messages (coerce (if system
                            (cons (json:jobject :role "system" :content system)
                                  messages)
                            messages)
                        'vector)
      ;; Optional here, unlike Anthropic: omit when unset.
      :max_tokens (getf parameters :max-tokens)
      :temperature (getf parameters :temperature)
      :top_p (getf parameters :top-p)
      :stop (when (getf parameters :stop)
              (coerce (getf parameters :stop) 'vector))
      :response_format (getf parameters :response-format)
      :grammar (getf parameters :grammar)
      :chat_template_kwargs
      (openai-chat-template-kwargs (getf parameters :chat-template-kwargs))
      :provider (openai-parameter-object (getf parameters :provider-routing))
      :reasoning (openai-parameter-object (getf parameters :reasoning))
      :usage (when (getf parameters :usage-accounting)
               (json:jobject :include :true))
      :tools (when tools
               (map 'vector (lambda (tool) (encode-tool provider tool)) tools))
      :stream (when stream :true)))))

(defmethod encode-tool ((provider openai-compatible-provider) tool)
  (json:jobject :type "function"
                :function (json:jobject :name (tool-name tool)
                                        :description (tool-description tool)
                                        :parameters (tool-schema tool))))

;;; Decoding

(defun openai-stop-reason (string)
  (cond ((null string) nil)
        ((string= string "stop") :end-turn)
        ((string= string "length") :max-tokens)
        ((string= string "tool_calls") :tool-use)
        (t nil)))

(defun openai-decode-tool-call (payload)
  "Decode one tool_call. ARGUMENTS is a JSON string requiring a second parse."
  (let ((arguments (json:jget payload "function" "arguments")))
    (make-tool-use-part
     (json:jget payload "id")
     (json:jget payload "function" "name")
     (if (and arguments (stringp arguments) (string/= arguments ""))
         (handler-case (json:parse arguments)
           (error ()
             (error 'c:llm-parse-error :payload arguments
                    :message "Could not parse tool_call arguments as JSON")))
         (json:jobject)))))

(defmethod decode-response ((provider openai-compatible-provider) payload)
  (let* ((choice (json:jget payload "choices" 0))
         (message (json:jget choice "message"))
         (content (json:jget message "content"))
         (tool-calls (json:jget message "tool_calls"))
         (usage (json:jget payload "usage")))
    (make-instance
     'response
     :content (append
               (when (and content (string/= content ""))
                 (list (make-text-part content)))
               (when tool-calls
                 (map 'list #'openai-decode-tool-call tool-calls)))
     :stop-reason (openai-stop-reason (json:jget choice "finish_reason"))
     :model (json:jget payload "model")
     :provider (json:jget payload "provider")
     :cost (json:jget payload "usage" "cost")
     :usage (when usage
              (make-instance 'usage
                             :input-tokens (json:jget usage "prompt_tokens")
                             :output-tokens (json:jget usage "completion_tokens")))
     :raw payload)))

;;; Requesting

(defmethod chat-request ((provider openai-compatible-provider) conversation &key tools)
  (let ((url (provider-endpoint provider)))
    (multiple-value-bind (body status)
        (request-with-retry url
                            :method :post
                            :headers (provider-headers provider)
                            :content (encode-request provider conversation :tools tools))
      (declare (ignore status))
      (decode-response provider (parse-body-or-signal body url)))))

(defmethod stream-request ((provider openai-compatible-provider) conversation &key tools)
  (request-with-retry (provider-endpoint provider)
                      :method :post
                      :headers (provider-headers provider)
                      :content (encode-request provider conversation
                                               :stream t :tools tools)
                      :stream t))

(defmethod parse-stream-event ((provider openai-compatible-provider) event)
  (let ((data (sse:sse-event-data event)))
    ;; The terminator is a literal sentinel, not a typed event.
    (if (string= data "[DONE]")
        (values :done nil)
        (let* ((payload (handler-case (json:parse data)
                          (error ()
                            (error 'c:llm-parse-error :payload data
                                   :message "Malformed SSE data from the OpenAI-compatible endpoint"))))
               (choice (json:jget payload "choices" 0))
               (delta (json:jget choice "delta"))
               (content (json:jget delta "content"))
               (finish (json:jget choice "finish_reason")))
          ;; FINISH is checked first, deliberately: PARSE-STREAM-EVENT returns
          ;; only one (kind . value) pair per chunk, so a chunk that somehow
          ;; bundles non-empty content with finish_reason together can only
          ;; report one of the two. In practice OpenAI-compatible servers
          ;; (llama.cpp, Ollama, vLLM, LM Studio) always send finish_reason on
          ;; its own trailing chunk with an empty delta, mirroring OpenAI's
          ;; own chunking, so this ordering costs nothing in the observed
          ;; case. But losing the terminal stop reason silently (leaving
          ;; RESPONSE-STOP-REASON NIL) is worse than losing one already-final
          ;; text delta, so if a chunk ever does bundle both, the stop reason
          ;; wins.
          (cond
            (finish (values :stop-reason (openai-stop-reason finish)))
            ((and content (string/= content "")) (values :text content))
            (t (values :ignore nil)))))))
