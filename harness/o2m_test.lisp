;;;; o2m_test.lisp -- emit MiniZinc from the ORIG (non-canonical) CSP of a reward TPNR,
;;;; and show the objective. Env: RMPL_FILE, PKG (default cogrob), OUT (default /work/out.mzn).
(require :asdf)
;; Muffle warnings during load: some sources recompile under the mount and their
;; style-warnings would otherwise abort the non-interactive load.
(handler-bind ((warning #'muffle-warning))
  (asdf:load-system :kirk-v2))
(defpackage #:o2 (:use #:cl)) (in-package #:o2)
(defun ht-vals (ht) (when ht (loop for v being the hash-values of ht collect v)))
(let* ((path (uiop:getenv "RMPL_FILE"))
       (pkg-name (or (uiop:getenv "PKG") "cogrob"))
       (out (or (uiop:getenv "OUT") "/work/out.mzn")))
  (rmpl:load-rmpl path)
  (let* ((rmpl:*environment* (rmpl:make-environment))
         (pkg (intern (string-upcase pkg-name)))
         (child (make-instance 'mtk-executive:echo-executive))
         (kirk (make-instance 'kirk-v2:kirk-executive :child-executive child :tolerance 5
                              :dynamic-p t :verbose nil :simulate-p t))
         (kirk-init (make-instance 'mtk-executive:rmpl-initial-state :env rmpl:*environment*
                                   :initial-state (find-symbol (string :start-state) (rmpl/package:find-package pkg))))
         (init-ht (rmpl/initial-states::initial-state-objects-ht
                   (rmpl:get-initial-state (mtk-executive::initial-state-of kirk-init))))
         (kirk-goal (make-instance 'mtk-executive:rmpl-control-program-goal :env rmpl:*environment*
                                   :function-args (ht-vals init-ht)
                                   :function-designator (find-symbol (string :main) (rmpl/package:find-package pkg))))
         (kirk-model (make-instance 'mtk-executive::rmpl-model :env rmpl:*environment*
                                    :model (find-symbol (string :test-model) (rmpl/package:find-package pkg))))
         (ctx (mtk-executive:make-execution-context kirk kirk-model kirk-goal kirk-init nil))
         (planner (mtk-executive:simple-executive-make-planner kirk ctx))
         (goal-func (mtk-executive:goal-function-of kirk-goal))
         (goal-args (mtk-executive:goal-function-args-of kirk-goal)))
    (handler-case
        (let* ((automaton (rmpl/control-programs::control-program-automaton goal-func goal-args))
               (plan (rmpl/state-plan/state-plan::automaton-to-state-plan automaton :horizon 100000))
               ;; ORIG (non-canonical) CSP -- carries the reward-terms annotation + original names.
               (csp (kirk-v2/planner::state-plan-to-csp planner plan)))
          (format t "~%### objective-goal=~S  reward-terms=~S~%"
                  (odo:objective-goal csp)
                  (length (or (odo:annotation csp :kirk/internal/reward-terms) nil)))
          (handler-bind ((error (lambda (e)
                                   (format t "~%### ERROR: ~A~%### BT:~%" e)
                                   (sb-debug:print-backtrace :count 18 :stream *standard-output*)
                                   (uiop:quit 3))))
            (odo:write-csp-as-mzn csp out))
          (format t "### wrote ~A~%" out))
      (error (e) (format t "~%### ERROR(outer): ~A~%" e)))))
(uiop:quit 0)
