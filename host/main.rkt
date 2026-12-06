#lang racket/base

;; Glaze desktop API: initial read-only/simulator integration.
;; Real ECU writes remain unavailable here until the reviewed execution
;; confirmation and target binding are implemented in the new desktop UI.
(require glaze/app
         glaze/api
         glaze/api-macros
         glaze/types
         glaze/events
         racket/runtime-path
         json
         "verify.rkt"
         "../app/domain.rkt")

;; Keep the resource directory private: glaze's generated packaging
;; wrapper imports its own public-dir binding.
(provide api event-bus)

(define event-bus (make-event-bus))
(define operation-lock (make-semaphore 1))

(define (call-domain operation . args)
  (call-with-semaphore
   operation-lock
   (lambda ()
     (parameterize ([current-domain-event-sink
                     (lambda (name data)
                       (bus-broadcast! event-bus name (string->jsexpr data)))])
       (string->jsexpr (apply operation args))))))

(define-api-routes api
  [(GET "api/health" #:returns GValue)
   (health)
   (hasheq 'ok #t 'carrier "glaze" 'mode "simulator")]
  [(POST "api/bench/status" #:returns GValue)
   (benchStatus)
   (call-domain domain:bench-status)]
  [(POST "api/bench/validate" #:returns GValue)
   (benchValidate)
   (call-domain domain:bench-validate)]
  [(POST "api/bench/dtc-read" #:returns GValue)
   (dtcRead)
   (call-domain domain:dtc-read)]
  [(POST "api/plan/verify" #:returns GValue)
   (verifyPlan [planPath GString])
   (call-domain domain:verify-plan planPath)]
  ;; Explicit simulation only: no transport or target argument is accepted.
  [(POST "api/simulator/execute" #:returns GValue)
   (executeSimulator [planPath GString])
   (call-domain domain:flash-plan planPath)])

(define-runtime-path public-dir "web")
(define-runtime-path examples-dir "../examples")

(module+ main
  (define args (vector->list (current-command-line-arguments)))
  (cond
    [(and (= (length args) 2) (equal? (car args) "--verify"))
     ;; CI launches the real distribution in this explicit simulator-only
     ;; mode. It uses the same routes, assets and bundled examples.
     (verify-host! api event-bus public-dir examples-dir
                   (path->complete-path (cadr args)))]
    [(null? args)
     (define-values (_kind stop)
       (run-app #:public-dir public-dir
                #:api api
                #:events event-bus
                #:transport 'http
                #:api-token #t
                #:app-id "flashpilot"
                #:title "FlashPilot"
                #:width 1200
                #:height 800))
     (stop)]
    [else (error 'flashpilot "expected no arguments or --verify OUTPUT-DIR")]))
