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
         racket/async-channel
         json
         "verify.rkt"
         "../app/domain.rkt")

;; Keep the resource directory private: glaze's generated packaging
;; wrapper imports its own public-dir binding.
(provide api event-bus)

(define event-bus (make-event-bus))
;; The simulator starts its persistent CAN/ECU workers lazily. Execute
;; every domain operation on this application-owned thread, never under
;; the web server's per-connection custodian. A disconnected HTTP client
;; must not kill the shared simulator or strand a response producer.
;; The synchronous inbox also prevents an unbounded queued job backlog.
(struct domain-job (operation args reply) #:transparent)
(struct domain-failure (exception) #:transparent)
(define domain-inbox (make-channel))
(define domain-worker
  (thread
   (lambda ()
     (let loop ()
       (define job (channel-get domain-inbox))
       (define reply
         (with-handlers ([exn:fail? domain-failure])
           (parameterize ([current-domain-event-sink
                           (lambda (name data)
                             (bus-broadcast! event-bus name (string->jsexpr data)))])
             (string->jsexpr (apply (domain-job-operation job) (domain-job-args job))))))
       (async-channel-put (domain-job-reply job) reply)
       (loop)))))
(define (call-domain operation . args)
  (define reply (make-async-channel 1))
  (channel-put domain-inbox (domain-job operation args reply))
  (define result (async-channel-get reply))
  (if (domain-failure? result) (raise (domain-failure-exception result)) result))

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

(module+ test
  (require rackunit)
  ;; Reproduce the HTTP lifecycle without opening a native window: the
  ;; first caller and all resources owned by its custodian are destroyed.
  ;; The application-owned simulator must still answer the next request.
  (define first-request (make-custodian))
  (define result
    (parameterize ([current-custodian first-request])
      (call-domain domain:bench-validate)))
  (custodian-shutdown-all first-request)
  (check-true (hash-ref result 'ok))
  (define second-request (make-custodian))
  (define report
    (parameterize ([current-custodian second-request])
      (call-domain domain:flash-plan
                   (path->string (build-path examples-dir "plan.sim.json")))))
  (custodian-shutdown-all second-request)
  (check-true (hash-ref report 'ok))
  (check-equal? (hash-ref report 'schema) "flashpilot.report/v1")
  (check-true (pair? (hash-ref report 'steps)))
  (check-true (hash-ref (call-domain domain:bench-validate) 'ok)))
