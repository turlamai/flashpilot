#lang racket/base
;; Real native window + actual loopback API smoke. Only synthetic ECU
;; traffic; no external network, physical ECU or user files.
(require glaze/app glaze/webview/main
         net/http-client net/url json racket/file racket/port racket/runtime-path
         racket/path)

(provide verify-host!)

(define (verify-host! api event-bus public-dir examples evidence-dir)
(unless (complete-path? evidence-dir)
  (raise-argument-error 'verify-host! "absolute output directory" evidence-dir))
(make-directory* evidence-dir)
(define report-path (build-path evidence-dir "native-report.json"))
(define screenshot-path (build-path evidence-dir "bench.png"))
(for ([p (in-list (list report-path screenshot-path))])
  (when (file-exists? p) (delete-file p)))
(define checks '())
(define (record! name passed?)
  (set! checks (cons (hasheq 'name name 'passed (and passed? #t)) checks))
  (printf "[verify] ~a = ~a\n" name (and passed? #t)))
(define (call-route port token path #:body [body #f])
  (define-values (status headers in)
    (http-sendrecv "127.0.0.1" path #:port port
                   #:method (if body #"POST" #"GET")
                   #:headers (append (if token (list (string-append "X-Glaze-Token: " token)) '())
                                     (if body '("Content-Type: application/json") '()))
                   #:data (and body (jsexpr->bytes body))))
  (dynamic-wind void
                (lambda ()
                  ;; Missing routes may return a plain-text 404, not JSON.
                  ;; The security-negative checks assert the status alone.
                  (values status (if (regexp-match? #rx#" 200 " status)
                                     (read-json in)
                                     #f)))
                (lambda () (close-input-port in))))
(define (ok-status? status) (regexp-match? #rx#" 200 " status))
(define (check-route port token path body name pred)
  (define-values (status doc) (call-route port token path #:body body))
  (record! name (and (ok-status? status) (hash? doc) (pred doc)))
  doc)

(define-values (_kind stop)
  (run-app #:public-dir public-dir #:api api #:events event-bus
           #:transport 'http #:api-token #t #:title "FlashPilot"
           #:width 1200 #:height 800 #:window-state #f
           #:on-ready
           (lambda (wv base-url)
             (dynamic-wind
               void
               (lambda ()
                 (define deadline (+ (current-inexact-milliseconds) 20000))
                 (define loaded?
                   (let loop ()
                     (cond [(equal? (webview-title wv) "FlashPilot — Bench") #t]
                           [(>= (current-inexact-milliseconds) deadline) #f]
                           [else (sleep 0.1) (loop)])))
                 (record! "native-page-loaded" loaded?)
                 (record! "native-url" (equal? (webview-url wv) base-url))
                 (when loaded? (sleep 0.5))
                 (define shot (and loaded? (webview-capture! wv screenshot-path)))
                 (record! "native-screenshot" (and shot (file-exists? screenshot-path)
                                                    (positive? (file-size screenshot-path))))
                 (define port (url-port (string->url base-url)))
                 (define token (current-api-token))
                 (define plan (path->string (build-path examples "plan.sim.json")))
                 (define missing (path->string (build-path examples "missing-simulator-plan.json")))
                 (define-values (denied-status denied-doc)
                   (call-route port #f "/api/health"))
                 (record! "unauthenticated-api-denied" (regexp-match? #rx#" 401 " denied-status))
                 (check-route port token "/api/health" #f "simulator-health"
                              (lambda (d) (and (eq? #t (hash-ref d 'ok #f))
                                               (equal? (hash-ref d 'carrier #f) "glaze")
                                               (equal? (hash-ref d 'mode #f) "simulator"))))
                 (check-route port token "/api/bench/status" (hasheq) "bench-status"
                              (lambda (d) (and (equal? (hash-ref d 'mode #f) "simulator")
                                               (eq? #t (hash-ref d 'ready #f)))))
                 (check-route port token "/api/bench/validate" (hasheq) "bench-validation"
                              (lambda (d) (eq? #t (hash-ref d 'ok #f))))
                 (check-route port token "/api/plan/verify" (hasheq 'planPath plan) "verify-fixture"
                              (lambda (d) (eq? #t (hash-ref d 'ok #f))))
                 (check-route port token "/api/plan/verify" (hasheq 'planPath missing) "unreadable-plan-recovery"
                              (lambda (d) (and (eq? #f (hash-ref d 'ok #t))
                                               (equal? (hash-ref (hash-ref d 'error (hasheq)) 'kind #f)
                                                       "plan-unreadable"))))
                 (check-route port token "/api/simulator/execute" (hasheq 'planPath plan) "simulation-evidence"
                              (lambda (d) (and (eq? #t (hash-ref d 'ok #f))
                                               (equal? (hash-ref d 'schema #f) "flashpilot.report/v1")
                                               (equal? (hash-ref d 'transport #f) "sim-uds (embedded bench)")
                                               (pair? (hash-ref d 'steps '())))))
                 (check-route port token "/api/simulator/execute" (hasheq 'planPath missing) "simulation-failure-evidence"
                              (lambda (d) (and (eq? #f (hash-ref d 'ok #t))
                                               (equal? (hash-ref d 'steps #f) '()))))
                 (define-values (no-route-status no-route-doc)
                   (call-route port token "/api/flash/remote" #:body (hasheq)))
                 (record! "real-execution-route-absent" (regexp-match? #rx#" 404 " no-route-status)))
               (lambda () (webview-close wv))))))
(void (stop))
(call-with-output-file report-path #:exists 'truncate/replace
  (lambda (out) (write-json (hasheq 'scope "desktop-executable-window-and-loopback-api-smoke"
                                    'hardware "simulator-only"
                                    'checks (reverse checks)) out)))
(unless (and (= (length checks) 12)
             (andmap (lambda (c) (hash-ref c 'passed)) checks))
  (error 'verify "Glaze native window / API smoke failed")))
