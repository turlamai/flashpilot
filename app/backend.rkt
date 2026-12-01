#lang racket/base

;; Legacy wire adapter; domain operations are directly callable by Glaze.
(require rivet/backend "domain.rkt")
(provide start)
(define-event plan-progress : String)
(define-state flash-count : Int64 0)

(define (relay-event name data)
  (emit-event! name data))

(define-rpc (bench-status : String)
  (parameterize ([current-domain-event-sink relay-event])
    (domain:bench-status)))

(define-rpc (bench-validate : String)
  (parameterize ([current-domain-event-sink relay-event])
    (domain:bench-validate)))

(define-rpc (verify-plan [planPath String] : String)
  (parameterize ([current-domain-event-sink relay-event])
    (domain:verify-plan planPath)))

(define-rpc (flash-plan [planPath String] : String)
  (parameterize ([current-domain-event-sink relay-event])
    (domain:flash-plan planPath)))

(define-rpc (flash-plan-remote [planPath String] [connection String] : String)
  (parameterize ([current-domain-event-sink relay-event])
    (domain:flash-plan-remote planPath connection)))

(define-rpc (dtc-read : String)
  (parameterize ([current-domain-event-sink relay-event])
    (domain:dtc-read)))

(define (start in-fd out-fd)
  (serve-fds in-fd out-fd))
