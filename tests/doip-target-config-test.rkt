#lang racket/base

(require rackunit json racket/runtime-path racket/system
         "../app/domain.rkt")

(define-runtime-path cli "../app/cli.rkt")

(module+ test
  (for ([args (in-list '(("udid" "FD00" "--transport" "doiip")
                         ("udid" "FD00" "--host" "127.0.0.1")
                         ("udid" "FD00" "--transport" "doip" "--host")
                         ("udid" "FD00" "--transport" "doip" "--host" "127.0.0.1" "--port" "bad")
                         ("udid" "FD00" "--transport" "doip" "--host" "127.0.0.1" "--ecu" "0x10000")
                         ("udid" "FD00" "--transport" "doip" "--host" "127.0.0.1" "--reconnect" "-1")))])
    (define out (open-output-string))
    (define exit-code
      (parameterize ([current-output-port out])
        (apply system*/exit-code (find-system-path 'exec-file) (path->string cli) args)))
    (check-equal? exit-code 2)
    (define result (string->jsexpr (get-output-string out)))
    (check-false (hash-ref result 'ok))
    (check-equal? (hash-ref result 'code) "validation"))
  ;; Invalid connections must be rejected before even loading a plan.
  (for ([doc (in-list (list (hasheq 'host "127.0.0.1" 'port 0)
                            (hasheq 'host "127.0.0.1" 'ecu "invalid")
                            (hasheq 'host "127.0.0.1" 'tester #f)
                            (hasheq 'host "127.0.0.1" 'reconnectAttempts -1)))])
    (define result
      (string->jsexpr (domain:flash-plan-remote "nonexistent-plan.json" (jsexpr->string doc))))
    (check-false (hash-ref result 'ok))
    (check-equal? (hash-ref result 'steps) '())
    (check-regexp-match #rx"^DoIP (port|ecu|tester|reconnectAttempts) must be" (hash-ref result 'error))))
