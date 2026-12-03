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
                       'ok)))
