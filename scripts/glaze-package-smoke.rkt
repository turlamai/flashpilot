#lang racket/base
;; Build the production entry with Glaze, then exercise the actual executable
;; from an empty working directory outside the checkout. This is packaged
;; simulator smoke, not an installed-package or physical-ECU qualification.
(require glaze/build json racket/file racket/list racket/path racket/port
         racket/runtime-path racket/string racket/system)
(define-runtime-path root "..")
(define-runtime-path entry "../host/main.rkt")
(define-runtime-path version-file "../VERSION")
(define-runtime-path evidence "../.glaze/acceptance/packaged")
(make-directory* evidence)
(define tmp (make-temporary-file "flashpilot-package-smoke-~a" 'directory))
(dynamic-wind
 void
 (lambda ()
   (define dist (build-path tmp "dist"))
   (define cwd (build-path tmp "clean-cwd"))
   (make-directory cwd)
   (for ([name '("native-report.json" "bench.png" "launch.log")])
     (define p (build-path evidence name))
     (when (file-exists? p) (delete-file p)))
   (define actual
     (parameterize ([current-directory root])
       (build-app #:entry entry #:name "FlashPilot"
                  #:version (string-trim (file->string version-file))
                  #:identifier "site.jrtx.flashpilot"
                  #:out-dir dist)))
   (define candidates
     (case (system-type 'os)
       [(macosx) (list (build-path actual "FlashPilot.app" "Contents" "MacOS" "FlashPilot"))]
       [(windows) (list (build-path actual "FlashPilot.exe")
                        (build-path actual "bin" "FlashPilot.exe"))]
       [else (list (build-path actual "FlashPilot")
                   (build-path actual "bin" "FlashPilot"))]))
   (define executable (findf file-exists? candidates))
   (unless executable (error 'package-smoke "packaged executable missing"))
   (call-with-output-file (build-path evidence "launch.log") #:exists 'truncate/replace
     (lambda (log)
       (parameterize ([current-directory cwd])
         (define-values (child stdout stdin stderr)
           (subprocess log #f 'stdout executable "--verify" (path->string evidence)))
         (close-output-port stdin)
         (unless (sync/timeout 120 child)
           (subprocess-kill child #t)
           (subprocess-wait child)
           (error 'package-smoke "packaged verification timed out"))
         (unless (equal? (subprocess-status child) 0)
           (error 'package-smoke "packaged verifier failed: ~a" (subprocess-status child))))))
   (define report (call-with-input-file (build-path evidence "native-report.json") read-json))
   (define checks (hash-ref report 'checks))
   (unless (and (equal? (hash-ref report 'hardware) "simulator-only")
                (= (length checks) 12)
                (andmap (lambda (c) (eq? #t (hash-ref c 'passed #f))) checks)
                (positive? (file-size (build-path evidence "bench.png"))))
     (error 'package-smoke "missing or failed packaged evidence"))
   (displayln "[package-smoke] real packaged executable: all 12 checks passed"))
 (lambda () (delete-directory/files tmp)))
