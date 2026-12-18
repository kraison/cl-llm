;;;; tests-harness/state-tests.lisp -- concurrency and daily budgets per
;;;; persona (spec SS6.4).  Real threads: every test releases and joins
;;;; its threads in an UNWIND-PROTECT.

(in-package #:cl-llm.harness/tests)
(in-suite :cl-llm-harness)

(defun blocking-provider (entered gate &key (in 10) (out 5))
  "A provider that signals ENTERED, then waits on GATE, then answers."
  (llm:make-mock-provider
   :responder (lambda (c)
                (declare (ignore c))
                (bt:signal-semaphore entered)
                (bt:wait-on-semaphore gate :timeout 30)
                (text-response "held" :in in :out out))))

(defun wait-until (predicate &key (timeout 10))
  "Poll PREDICATE until true or TIMEOUT seconds pass; its last value."
  (loop with end = (+ (get-internal-real-time)
                      (* timeout internal-time-units-per-second))
        for value = (funcall predicate)
        until (or value (> (get-internal-real-time) end))
        do (sleep 0.01)
        finally (return value)))

(defun waiting-count (name)
  (nth-value 3 (harness:persona-usage name)))

(test busy-when-full
  (harness:reset-persona-state)
  (let* ((entered (bt:make-semaphore)) (gate (bt:make-semaphore))
         (holder (harness:make-persona
                  :name "t-busy" :provider (blocking-provider entered gate)))
         (second (harness:make-persona
                  :name "t-busy" :provider (scripted (text-response "2"))))
         (thread (bt:make-thread
                  (lambda () (harness:run-persona holder "first")))))
    (unwind-protect
         (progn
           (is (bt:wait-on-semaphore entered :timeout 10))
           (is (eq :busy (harness:run-stop-reason
                          (harness:run-persona second "second")))))
      (bt:signal-semaphore gate)
      (is (eq :end-turn (harness:run-stop-reason (bt:join-thread thread)))))))

(test queued-run-proceeds
  (harness:reset-persona-state)
  (let* ((entered (bt:make-semaphore)) (gate (bt:make-semaphore))
         (holder (harness:make-persona
                  :name "t-queue" :max-queued 1
                  :provider (blocking-provider entered gate)))
         (second (harness:make-persona
                  :name "t-queue" :max-queued 1
                  :provider (scripted (text-response "2"))))
         (first-thread (bt:make-thread
                        (lambda () (harness:run-persona holder "first"))))
         (second-thread nil))
    (unwind-protect
         (progn
           (is (bt:wait-on-semaphore entered :timeout 10))
           (setf second-thread
                 (bt:make-thread
                  (lambda () (harness:run-persona second "second"))))
           (is (eql 1 (wait-until (lambda ()
                                    (let ((n (waiting-count "t-queue")))
                                      (and (= n 1) n)))))
               "the second run never queued"))
      (bt:signal-semaphore gate)
      (bt:join-thread first-thread)
      (when second-thread
        (is (eq :end-turn (harness:run-stop-reason
                           (bt:join-thread second-thread))))))))

(test deadline-while-queued
  (harness:reset-persona-state)
  (let* ((entered (bt:make-semaphore)) (gate (bt:make-semaphore))
         (holder (harness:make-persona
                  :name "t-queue-late" :max-queued 1
                  :provider (blocking-provider entered gate)))
         (late (harness:make-persona
                :name "t-queue-late" :max-queued 1 :max-seconds 1
                :provider (scripted (text-response "2"))))
         (thread (bt:make-thread
                  (lambda () (harness:run-persona holder "first")))))
    (unwind-protect
         (progn
           (is (bt:wait-on-semaphore entered :timeout 10))
           (let* ((start (get-internal-real-time))
                  (r (harness:run-persona late "second"))
                  (seconds (/ (- (get-internal-real-time) start)
                              internal-time-units-per-second)))
             (is (eq :deadline (harness:run-stop-reason r)))
             (is (< seconds 3) "waited ~,1f s in the queue" seconds)))
      (bt:signal-semaphore gate)
      (bt:join-thread thread))))

(test daily-run-budget
  (harness:reset-persona-state)
  (multiple-value-bind (provider calls) (scripted (text-response "ok"))
    (let ((p (harness:make-persona :name "t-day-runs" :provider provider
                                   :daily-run-budget 2)))
      (harness:run-persona p "1")
      (harness:run-persona p "2")
      (is (eq :daily-budget
              (harness:run-stop-reason (harness:run-persona p "3"))))
      (is (= 2 (funcall calls))))))

(test daily-budget-rolls-over
  (harness:reset-persona-state)
  (let* ((now (* 86400 20000))
         (harness:*wall-clock* (lambda () now))
         (p (harness:make-persona :name "t-day-roll"
                                  :provider (scripted (text-response "ok"))
                                  :daily-run-budget 1)))
    (harness:run-persona p "1")
    (is (eq :daily-budget
            (harness:run-stop-reason (harness:run-persona p "2"))))
    (incf now 86400)
    (is (eq :end-turn
            (harness:run-stop-reason (harness:run-persona p "3"))))))

(test daily-token-budget
  (harness:reset-persona-state)
  (let ((p (harness:make-persona
            :name "t-day-tokens" :daily-token-budget 50
            :provider (scripted (text-response "big" :in 40 :out 20)))))
    (is (eq :end-turn (harness:run-stop-reason (harness:run-persona p "1"))))
    (is (eq :daily-budget
            (harness:run-stop-reason (harness:run-persona p "2"))))))

(test spent-day-wakes-every-waiter
  ;; Final review: one notify per release, and a waiter that finds the
  ;; day spent must pass the vacancy on, or the next waits forever.
  (harness:reset-persona-state)
  (let* ((entered (bt:make-semaphore)) (gate (bt:make-semaphore))
         (holder (harness:make-persona
                  :name "t-wake" :max-queued 2 :daily-token-budget 50
                  :provider (blocking-provider entered gate :in 60)))
         (waiter (harness:make-persona
                  :name "t-wake" :max-queued 2 :daily-token-budget 50
                  :max-seconds 10
                  :provider (scripted (text-response "w"))))
         (first-thread (bt:make-thread
                        (lambda () (harness:run-persona holder "first"))))
         (threads '()))
    (unwind-protect
         (progn
           (is (bt:wait-on-semaphore entered :timeout 10))
           (dotimes (i 2)
             (push (bt:make-thread
                    (lambda ()
                      (let* ((start (get-internal-real-time))
                             (r (harness:run-persona waiter "queued")))
                        (cons (harness:run-stop-reason r)
                              (/ (- (get-internal-real-time) start)
                                 internal-time-units-per-second)))))
                   threads))
           (is (eql 2 (wait-until (lambda ()
                                    (let ((n (waiting-count "t-wake")))
                                      (and (= n 2) n)))))
               "both runs never queued"))
      (bt:signal-semaphore gate)
      (bt:join-thread first-thread)
      (dolist (thread threads)
        (destructuring-bind (reason . seconds) (bt:join-thread thread)
          (is (eq :daily-budget reason))
          (is (< seconds 5) "a queued run waited ~,1f s" seconds))))))

;;; STOP-WHEN and the persona's slot (#104)

(test a-stopped-run-frees-its-slot
  (harness:reset-persona-state)
  (multiple-value-bind (provider calls)
      (scripted (tool-response "tool-echo" "{\"text\":\"a\"}"
                               :in 40 :out 10)
                (text-response "done"))
    (let* ((askings 0)
           (p (harness:make-persona
               :name "t-stop-slot" :max-concurrent 1
               :tools (list (echo-tool)) :provider provider))
           (stopped (harness:run-persona
                     p "first"
                     :stop-when (lambda ()
                                  (incf askings)
                                  (>= askings 2)))))
      (is (eq :stopped (harness:run-stop-reason stopped)))
      (is (= 1 (funcall calls)) "the stopped run made ~d requests"
          (funcall calls))
      (let ((second (harness:run-persona p "second")))
        (is (eq :end-turn (harness:run-stop-reason second)))
        (is (eql 0 (nth-value 2 (harness:persona-usage "t-stop-slot")))
            "the persona still has a run active")
        (is (>= (nth-value 0 (harness:persona-usage "t-stop-slot")) 50)
            "the stopped run's tokens were not counted")))))

(test a-waiting-run-can-be-stopped
  ;; Asked while it waits, not only as it joins the queue: STOP-WHEN
  ;; turns true once the run is waiting.  The run is in a thread of
  ;; its own so that one never stopped fails here and hangs nothing.
  (harness:reset-persona-state)
  (let* ((lock (bt:make-lock "t-stop-queue"))
         (entered (bt:make-semaphore))
         (done (bt:make-semaphore))
         (holder (harness:make-persona
                  :name "t-stop-queue" :max-queued 1
                  :provider (llm:make-mock-provider
                             :responder (lambda (c)
                                          (declare (ignore c))
                                          (bt:signal-semaphore entered)
                                          (bt:with-lock-held (lock)
                                            (text-response "held"))))))
         (queued (harness:make-persona
                  :name "t-stop-queue" :max-queued 1
                  :provider (scripted (text-response "never"))))
         (asked nil)
         (result nil)
         (first nil)
         (second nil))
    (bt:acquire-lock lock)
    (unwind-protect
         (progn
           (setf first
                 (bt:make-thread
                  (lambda () (harness:run-persona holder "first"))))
           (is (bt:wait-on-semaphore entered :timeout 10))
           (setf second
                 (bt:make-thread
                  (lambda ()
                    (setf result
                          (harness:run-persona
                           queued "second"
                           :stop-when (lambda () asked)))
                    (bt:signal-semaphore done))))
           (loop repeat 100
                 until (eql 1 (waiting-count "t-stop-queue"))
                 do (sleep 0.02))
           (is (eql 1 (waiting-count "t-stop-queue")))
           (setf asked t)
           (is (bt:wait-on-semaphore done :timeout 5)
               "the waiting run was not stopped")
           (is (and result
                    (eq :stopped (harness:run-stop-reason result))))
           (is (eql 0 (waiting-count "t-stop-queue"))))
      (bt:release-lock lock)
      (when first (bt:join-thread first))
      (when second (bt:join-thread second)))))

(test a-waiting-run-whose-stop-when-fails-is-a-returned-run
  ;; In a thread of its own, as above: a run whose STOP-WHEN is never
  ;; asked while it waits fails here and hangs nothing.
  (harness:reset-persona-state)
  (let* ((lock (bt:make-lock "t-stop-queue-fail"))
         (entered (bt:make-semaphore))
         (done (bt:make-semaphore))
         (holder (harness:make-persona
                  :name "t-stop-queue-fail" :max-queued 1
                  :provider (llm:make-mock-provider
                             :responder (lambda (c)
                                          (declare (ignore c))
                                          (bt:signal-semaphore entered)
                                          (bt:with-lock-held (lock)
                                            (text-response "held"))))))
         (queued (harness:make-persona
                  :name "t-stop-queue-fail" :max-queued 1
                  :provider (scripted (text-response "never"))))
         (result nil)
         (first nil)
         (second nil))
    (bt:acquire-lock lock)
    (unwind-protect
         (progn
           (setf first
                 (bt:make-thread
                  (lambda () (harness:run-persona holder "first"))))
           (is (bt:wait-on-semaphore entered :timeout 10))
           (setf second
                 (bt:make-thread
                  (lambda ()
                    (setf result
                          (ignore-errors
                           (harness:run-persona
                            queued "second"
                            :stop-when
                            (lambda () (error "stop-when failed")))))
                    (bt:signal-semaphore done))))
           (is (bt:wait-on-semaphore done :timeout 5)
               "the waiting run did not return")
           (is (and result
                    (eq :error (harness:run-stop-reason result))))
           (is (and result (typep (harness:run-error result) 'error)))
           (is (eql 0 (waiting-count "t-stop-queue-fail"))))
      (bt:release-lock lock)
      (when first (bt:join-thread first))
      (when second (bt:join-thread second)))
    ;; The slot was never taken by the failed run: a third is admitted.
    (is (eq :end-turn
            (harness:run-stop-reason
             (harness:run-persona queued "third"))))))
