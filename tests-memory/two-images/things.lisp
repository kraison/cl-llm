;;;; A kind of thing, as a program's own source file declares it:
;;;; loaded by each image that writes or reads links.
(in-package #:link-restart)

(st:def-source restart-thing :cl-llm-memory
    ((thing-key :initarg :thing-key))
  :identity     (:namespace :restart-thing :key-slot thing-key)
  :space        :none
  :time         :none
  :attribution  :none
  :sensitivity  (:class :public)
  :registration :none
  :indexed-text :none)
