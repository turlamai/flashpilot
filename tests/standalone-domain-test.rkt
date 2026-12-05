#lang racket/base
(require rackunit json racket/runtime-path "../app/domain.rkt")

(define-runtime-path examples "../examples")

(module+ test
  (define status (string->jsexpr (domain:bench-status)))
  (check-equal? (hash-ref status 'mode) "simulator")
  (check-equal? (simplify-path (string->path (hash-ref status 'fixtures)) #f)
                (simplify-path examples #f))
  (check-true (hash-ref status 'ready))
  (parameterize ([current-fixtures-directory (lambda () #f)])
    (check-equal? (hash-ref (string->jsexpr (domain:bench-status)) 'fixtures)
                  'null))
  (parameterize ([current-fixtures-directory (lambda () (error 'fixture "unavailable"))])
    (check-equal? (hash-ref (string->jsexpr (domain:bench-status)) 'fixtures)
                  'null))
  (check-true (hash-ref (string->jsexpr (domain:bench-validate)) 'ok))
  (check-true (hash-ref (string->jsexpr (domain:verify-plan
                                         (path->string (build-path examples "plan.sim.json"))))
                       'ok))
  ;; Exercise the same domain operation as the new Glaze simulator route.
  (define events '())
  (define report
    (parameterize ([current-domain-event-sink
                    (lambda (name payload)
                      (set! events (cons (cons name (string->jsexpr payload)) events)))])
      (string->jsexpr
       (domain:flash-plan (path->string (build-path examples "plan.sim.json"))))))
  (check-equal? (hash-ref report 'schema) "flashpilot.report/v1")
  (check-true (hash-ref report 'ok))
  (check-equal? (hash-ref report 'transport) "sim-uds (embedded bench)")
  (check-true (positive? (length (hash-ref report 'steps))))
  (check-true (pair? events))
  (check-true (andmap (lambda (e) (and (eq? (car e) 'plan-progress)
                                       (hash? (cdr e)))) events))
  (define failed
    (string->jsexpr (domain:flash-plan
                     (path->string (build-path examples "missing-simulator-plan.json")))))
  (check-false (hash-ref failed 'ok))
  (check-equal? (hash-ref failed 'schema) "flashpilot.report/v1")
  (check-equal? (hash-ref failed 'steps) '()))
