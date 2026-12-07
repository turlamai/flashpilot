#lang racket/base
;; Host-owned adapter. The future native save action must pass the
;; snapshot associated with the displayed result, never client JSON or
;; a client-selected destination. No route is exposed by this module.
(require glaze/dialogs "../app/verification-save.rkt")
(provide save-displayed-verification!)
(define save-displayed-verification!
  (make-verification-saver dialog-supported?
    (lambda ()
      ;; No default-name override: pinned Glaze's Windows picker owns
      ;; its writable filename buffer when no initial name is supplied.
      (save-file-dialog #:title "Export verification evidence"
                        #:filters '(("JSON evidence" "*.json"))))))
