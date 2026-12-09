;;;; full_solve.lisp -- monolithic FULL-HORIZON OpSat solve of a TPNR instance.
;;;; No receding-horizon expansion: the whole automaton is materialized at a large
;;;; horizon into one state-plan, one CSP is built, and it is solved once.
;;;; This is the C1 runner core. Env: RMPL_FILE (required), PKG (default cogrob),
;;;; SEARCH (branch-and-bound | a-star, default branch-and-bound), HORIZON (default 100000).
(require :asdf)
;; IPOPT=on: activate the :ipopt feature so the (feature-gated) num-opt ipopt backend loads.
;; Required in the IPOPT-enabled image (where num-opt/solvers :uses num-opt/solvers/ipopt);
;; must stay OFF in the base image, where the ipopt module was never compiled.
(when (let ((v (uiop:getenv "IPOPT"))) (and v (string-equal v "on")))
  (pushnew :ipopt *features*))
(handler-bind ((warning #'muffle-warning))
  (asdf:load-system :kirk-v2))
(defpackage #:fs (:use #:cl)) (in-package #:fs)
(defun ht-vals (ht) (when ht (loop for v being the hash-values of ht collect v)))

(let* ((path (uiop:getenv "RMPL_FILE"))
       (pkg-name (or (uiop:getenv "PKG") "cogrob"))
       (search (intern (string-upcase (or (uiop:getenv "SEARCH") "branch-and-bound")) :keyword))
       (horizon (parse-integer (or (uiop:getenv "HORIZON") "100000")))
       ;; C1 = :full (generalized negative-cycle conflict); C2 = :trivial (block only
       ;; the exact failed assignment). The ONLY difference between the two configs.
       (conflict-mode (intern (string-upcase (or (uiop:getenv "CONFLICT_MODE") "full")) :keyword))
       ;; PROTOTYPE resource-aware A* bound: an admissible upper bound on total reward derived
       ;; from the resource budget (computed by the runner from B0/N/M). NIL = off.
       (reward-cap (let ((rc (uiop:getenv "REWARD_CAP")))
                     (when (and rc (plusp (length rc))) (parse-integer rc))))
       ;; TIMING=on -> enable OpSat's built-in phase timing and print a report after solving,
       ;; so we can see the split between the discrete CSP search and the DC checker (and, within
       ;; the DC check, the whole-cloth STNU/constraint COPY vs the actual ITC/DC reasoning).
       (timing-on (let ((tv (uiop:getenv "TIMING"))) (and tv (plusp (length tv)))))
       (opsat-v3/timing:*timing-enabled-p* timing-on)
       (opsat-v3/timing:*current-timing-stats* (when timing-on (opsat-v3/timing:make-timing-stats)))
       ;; Copy-free per-check constraint extraction is now DEFAULT-ON; FAST_EXTRACT=off disables it (A/B).
       (fast-extract (let ((fe (uiop:getenv "FAST_EXTRACT"))) (not (and fe (string-equal fe "off")))))
       (opsat-v3/subsolvers/temporal-networks/common::*fast-constraint-extraction* fast-extract)
       ;; Opt-in worst-case discharge of always-satisfied resource requirements (DISCHARGE_WORST_CASE=on).
       (discharge-wc (let ((dw (uiop:getenv "DISCHARGE_WORST_CASE"))) (and dw (string-equal dw "on"))))
       (kirk-v2/planner::*discharge-worst-case-requirements* discharge-wc)
       ;; Opt-in ordered/unordered resource-link encoding (ORDERED_UNORDERED_LINKS=on).
       (ordered-unordered (let ((ou (uiop:getenv "ORDERED_UNORDERED_LINKS"))) (and ou (string-equal ou "on"))))
       (kirk-v2/planner::*ordered-unordered-links* ordered-unordered)
       ;; Opt-in sun-prefix implied constraints (SUN_PREFIX=on); SCENARIO_REDESIGN.md sec 8.10.
       (sun-prefix (let ((sp (uiop:getenv "SUN_PREFIX"))) (and sp (string-equal sp "on"))))
       (kirk-v2/planner::*sun-prefix-implied-constraints* sun-prefix)
       ;; Opt-in window/distance-graph forced-order pruning (WINDOW_PRUNE=on); SCENARIO_REDESIGN sec 5.
       (window-prune (let ((wp (uiop:getenv "WINDOW_PRUNE"))) (and wp (string-equal wp "on"))))
       (kirk-v2/planner::*window-prune-links* window-prune)
       (kirk-v2/planner::*window-prune-apsp* nil)
       (kirk-v2/planner::*window-prune-state-plan* nil)
       ;; Opt-in conflict dump (DUMP_CONFLICTS=on): print each learned nogood's reif vars.
       (dump-conflicts (let ((dc (uiop:getenv "DUMP_CONFLICTS"))) (and dc (string-equal dc "on"))))
       (opsat-v3/subsolvers/temporal-networks/stnu::*dump-conflicts* dump-conflicts)
       (opsat-v3/subsolvers/temporal-networks/stnu::*conflict-dump-count* 0)
       ;; reset the GLOBAL DC-check counter (the COUPLING metric) so it reflects only THIS solve; it
       ;; aggregates DC checks across the main search AND the consistency-checker's nested searches.
       (opsat-v3/subsolvers/temporal-networks/stnu::*dc-check-count* 0))
  (when discharge-wc (format t "### DISCHARGE_WORST_CASE = on~%"))
  (when ordered-unordered (format t "### ORDERED_UNORDERED_LINKS = on~%"))
  (when sun-prefix (format t "### SUN_PREFIX = on~%"))
  (setf opsat-v3/subsolvers/temporal-networks/stnu:*conflict-mode* conflict-mode)
  (when reward-cap (format t "### REWARD_CAP = ~A~%" reward-cap))
  (format t "~%========== FULL-HORIZON SOLVE ~A (search=~S conflict=~S horizon=~S) ==========~%"
          path search conflict-mode horizon)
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
    (handler-bind
        ((error (lambda (e)
                  (format t "~%### ERROR: ~A~%### BACKTRACE:~%" e)
                  (sb-debug:print-backtrace :count 40 :stream *standard-output*)
                  (uiop:quit 3))))
        (let* ((kirk-v2/planner::*reward-resource-cap* reward-cap)  ; dynamically bound; captured by state-plan-to-csp
               (kirk-v2/planner::*resource-link-count* 0)  ; reset; incremented during state-plan-to-csp
               (kirk-v2/planner::*resource-link-fixed-count* 0)  ; a_em pinned by the temporal network
               (kirk-v2/planner::*resource-link-free-count* 0)   ; a_em left as a free ordering decision
               (automaton (rmpl/control-programs::control-program-automaton goal-func goal-args))
               ;; Materialize the ENTIRE plan at a large horizon (no placeholders left).
               (plan (rmpl/state-plan/state-plan::automaton-to-state-plan automaton :horizon horizon))
               (csp (kirk-v2/planner::state-plan-to-csp planner plan))
               ;; TRUE search dimension: the solver searches the CANONICALIZED csp (enums->ints,
               ;; booleanized conjunctions/disjunctions/reifs). Count its variables -- total, and the
               ;; boolean subset (the discrete decisions the search actually branches on). OPT-IN
               ;; (CANON_COUNT=on): canonicalize-csp is a fresh canonicalization that must not perturb
               ;; the real solve, so it is OFF by default and only run when explicitly measuring size.
               (%canon-on (let ((cc (uiop:getenv "CANON_COUNT"))) (and cc (string-equal cc "on"))))
               (%canon-csp (when %canon-on
                             (ignore-errors
                              (opsat-v3/odo/canonicalize::canonicalize-csp
                               csp opsat-v3/all:*temporal-network-solving-constraint-system-description*))))
               (%canon-vars (when %canon-csp (odo:state-space-list %canon-csp)))
               ;; emit the resource-link count NOW (right after CSP build, before solving) so it is
               ;; captured even when the solve times out (N>=6 censored cells).
               (%rl-print (progn (format t "### RESOURCE_LINKS=~S~%"
                                         kirk-v2/planner::*resource-link-count*)
                                 (format t "### ORDERING_VARS fixed=~S free=~S~%"
                                         kirk-v2/planner::*resource-link-fixed-count*
                                         kirk-v2/planner::*resource-link-free-count*)
                                 (format t "### CANON_VARS total=~S boolean=~S~%"
                                         (if %canon-vars (length %canon-vars) :na)
                                         (if %canon-vars (count-if #'odo:boolean-domain-p %canon-vars) :na))
                                 (when window-prune
                                   (format t "### WINDOW_PRUNE apsp_built=~S hits=~S~%"
                                           kirk-v2/planner::*window-prune-apsp-built*
                                           kirk-v2/planner::*window-prune-hits*))
                                 (finish-output)))
               ;; DUMP_VARS=on: list the (non-canonical) CSP variables with name + trigger-annotation +
               ;; boolean-ness, to identify the decision set (a_em triggers + choice guards) for output-vars.
               (%var-dump (when (let ((dv (uiop:getenv "DUMP_VARS"))) (and dv (string-equal dv "on")))
                            (dolist (v (odo:state-space-list csp))
                              (format t "### VAR ~A trig=~A val=~A dom=~A range=~A~%"
                                      (odo:name v)
                                      (and (odo:annotation v :kirk/resource-trigger) t)
                                      (and (odo:annotation v :kirk/resource-val) t)
                                      (ignore-errors (type-of (odo:domain-type (odo:range v))))
                                      (ignore-errors (odo:range-list v))))
                            (finish-output)))
               ;; MEMBER_DUMP: count/list member-domain (enumerated) variables -- these are the
               ;; multi-support causal-link PRODUCER SELECTORS (odo:make-variable 'member in
               ;; causal-links.lisp). Detect via discrete AND (not integer) AND (not boolean).
               (%member-dump (when (let ((dv (uiop:getenv "DUMP_VARS"))) (and dv (string-equal dv "on")))
                               (let ((members (remove-if-not
                                               (lambda (v)
                                                 (ignore-errors
                                                  (and (odo:discrete-domain-p v t)
                                                       (not (odo:integer-domain-p v t))
                                                       (not (odo:boolean-domain-p v t)))))
                                               (odo:state-space-list csp))))
                                 (format t "### MEMBER_VARS count=~S~%" (length members))
                                 (dolist (v members)
                                   (format t "### MEMBER ~A vals=~A~%"
                                           (odo:name v) (ignore-errors (odo:value-list v))))
                                 (finish-output))))
               (has-obj (member (odo:objective-goal csp) '(:minimize :maximize)))
               ;; OUTPUT_VARS: restrict the discrete search to a decision subset (SCENARIO_REDESIGN
               ;; investigation). "triggers" -> branch only on the a_em reification booleans; the
               ;; derived vars (eff-vals, reifs) fall out by propagation / final consistency check.
               ;; NIL (default) -> branch on all variables (original behavior).
               (output-vars-mode (uiop:getenv "OUTPUT_VARS"))
               ;; the a_em reification booleans (annotated at creation in resource-links.lisp)
               (%trigger-vars (remove-if-not (lambda (v) (odo:annotation v :kirk/resource-trigger))
                                             (odo:state-space-list csp)))
               ;; the CHOICE variables: collect every variable appearing in an episode :kirk/guard
               ;; expression (the simple-choice branch selectors), mapped to their CSP counterpart.
               (%choice-vars
                (let ((gv nil))
                  (dolist (ep (odo:goal-episode-list plan))
                    (let ((g (odo:annotation ep :kirk/guard)))
                      (when g (ignore-errors (odo:copy g :var-map-fun (lambda (v) (pushnew v gv) v))))))
                  (remove nil (mapcar (lambda (v) (ignore-errors (odo:state-space-get csp (odo:name v))))
                                      (remove-duplicates gv)))))
               ;; multi-support causal-link producer SELECTORS (member-domain vars annotated
               ;; :kirk/causal-support in causal-links.lisp). Including them makes the chosen support
               ;; an explicit output decision, so the fired links are extractable/monitorable.
               (%support-vars (remove-if-not (lambda (v) (odo:annotation v :kirk/causal-support))
                                             (odo:state-space-list csp)))
               (output-vars
                (cond ((and output-vars-mode (string-equal output-vars-mode "triggers"))
                       %trigger-vars)
                      ((and output-vars-mode (string-equal output-vars-mode "triggers+choices"))
                       (remove-duplicates (append %trigger-vars %choice-vars)))
                      ((and output-vars-mode (string-equal output-vars-mode "triggers+choices+supports"))
                       (remove-duplicates (append %trigger-vars %choice-vars %support-vars)))
                      (t nil)))
               (%ov-print (when output-vars
                            (format t "### OUTPUT_VARS mode=~A count=~S (triggers=~S choices=~S supports=~S)~%"
                                    output-vars-mode (length output-vars)
                                    (length %trigger-vars) (length %choice-vars) (length %support-vars))
                            (finish-output)))
               ;; TEMPORAL: select the temporal-network subsolver. Default STNU dynamic controllability;
               ;; set TEMPORAL=pstn-cc-strong-controllability for chance-constraint (pStN) models
               ;; (requires the IPOPT-enabled image so Rubato's risk allocation can run).
               (temporal-solver (let ((ts (uiop:getenv "TEMPORAL")))
                                  (if (and ts (plusp (length ts)))
                                      (intern (string-upcase ts) :keyword)
                                      :stnu-dynamic-controllability)))
               (%ts-print (format t "### TEMPORAL_SOLVER=~S~%" temporal-solver))
               (start (get-internal-real-time))
               (solver (opsat-v3:make-csp-solver csp
                         :search-method search
                         :search-method-initargs '(:split-on-constraints-p nil)
                         :output-variables output-vars
                         :constraint-system-description opsat-v3/all:*temporal-network-solving-constraint-system-description*
                         :temporal-network-solver temporal-solver
                         :model-modification-callback (constantly t)))
               ;; Heartbeat watcher: poll the searcher's node-expansion counter every ~2s and
               ;; emit a PROGRESS line. This is what makes C2's explosion legible EVEN when it
               ;; is killed at the time budget -- the last PROGRESS line is the candidate count
               ;; C2 reached ("explored 2M+ candidates and still not done" vs C1's 69). Without
               ;; it, a timed-out run reports nothing (the process dies before the final print).
               (watcher (sb-thread:make-thread
                         (lambda ()
                           (handler-case
                               (loop
                                 (sleep 2)
                                 (let ((nc (ignore-errors
                                            (opsat-v3/search/defs::searcher/num-nodes-expanded
                                             (opsat-v3/csp-solver::csp-solver/search-tree solver))))
                                       (dcc (ignore-errors
                                             opsat-v3/subsolvers/temporal-networks/stnu::*dc-check-count*)))
                                   (format t "### PROGRESS num_candidates=~S dc_checks=~S t=~,1Fs~%" nc dcc
                                           (/ (float (- (get-internal-real-time) start))
                                              internal-time-units-per-second))
                                   (finish-output)))
                             (error () nil)))
                         :name "cand-watcher"))
               (solution (unwind-protect
                              (opsat-v3/timing:with-timing (:total)
                                (if has-obj
                                    (opsat-v3:optimal-solution solver)
                                    (opsat-v3:next-solution solver)))
                           (ignore-errors (sb-thread:terminate-thread watcher))))
               (elapsed (/ (float (- (get-internal-real-time) start)) internal-time-units-per-second))
               ;; dfs-counter only valid for dfs/bb searchers AND under-counts (misses
               ;; propagation-time checks). The reliable num_dc_iterations is the count of
               ;; "checker run time" lines on stdout (grepped by the sweep driver).
               (dc-iters (or (ignore-errors
                              (opsat-v3/search/depth-first::dfs/num-consistency-called
                               (opsat-v3/csp-solver::csp-solver/search-tree solver)))
                             :na))
               ;; num_candidates = discrete search nodes EXPANDED (auto-split branch
               ;; points). This is C2's pathology: without a generalized nogood the
               ;; discrete search re-explores exponentially between DC checks. The counter
               ;; lives on searcher-base (inherited by a-star + bb searchers), incremented
               ;; on every node expansion, and is independent of the timing subsystem.
               (num-candidates (or (ignore-errors
                                    (opsat-v3/search/defs::searcher/num-nodes-expanded
                                     (opsat-v3/csp-solver::csp-solver/search-tree solver)))
                                   :na))
               ;; dc_checks = GLOBAL count of DC checks fired (the COUPLING metric): how many candidate
               ;; plans the discrete layer handed to the temporal DC checker, across the main search AND
               ;; the consistency-checker's nested searches. num_dc_iterations (top-level tree only) reads
               ;; 0 under :output-variables -- dc_checks is the honest coupling number.
               (dc-checks (or (ignore-errors opsat-v3/subsolvers/temporal-networks/stnu::*dc-check-count*) :na))
               (reward (when (and solution has-obj)
                         (ignore-errors (funcall (odo:objective-function csp) solution)))))
          (format t "~%### objective-goal=~S  n-state-vars=~S~%" (odo:objective-goal csp)
                  (length (odo:state-space-list csp)))
          (if solution
              (progn
                (format t "### SOLVED  solve_s=~,3F  num_dc_iterations=~S  num_candidates=~S  dc_checks=~S  reward=~A~%"
                        elapsed dc-iters num-candidates dc-checks reward)
                ;; MISSING_VARS=on: for each episode :kirk/guard, look up its variables in the SOLUTION
                ;; and report the ones that are UNASSIGNED (-> csp-solution-to-state-plan would hit a
                ;; DOMAIN-ERROR evaluating that guard). These are the variables output-variables must
                ;; cover for plan reconstruction but currently doesn't.
                (when (let ((mv (uiop:getenv "MISSING_VARS"))) (and mv (string-equal mv "on")))
                  (let ((ov-names (mapcar #'odo:name output-vars)) (all-guard-vars nil) (missing nil))
                    (dolist (ep (append (odo:goal-episode-list plan)
                                        (ignore-errors (odo:value-episode-list plan))))
                      (let ((g (odo:annotation ep :kirk/guard)) (gvars nil))
                        (when g
                          (ignore-errors
                           (odo:copy g :var-map-fun
                                     (lambda (v) (when (odo:variable-p v)
                                                   (pushnew (odo:name v) gvars :test #'equal)
                                                   (pushnew (odo:name v) all-guard-vars :test #'equal)) v)))
                          (dolist (gname gvars)
                            (let ((solv (ignore-errors (odo:state-space-get solution gname nil))))
                              (when (and solv (not (ignore-errors (odo:assigned-p solv))))
                                (pushnew (list gname
                                               :range (ignore-errors (odo:range-list solv))
                                               :in-output-vars (and (member gname ov-names :test #'equal) t)
                                               :trigger (and (odo:annotation solv :kirk/resource-trigger) t))
                                         missing :test (lambda (a b) (equal (first a) (first b))))))))))
                    ;; Static gap: which guard vars are NOT in the output-variable set at all
                    ;; (deterministic; independent of which solution the search happens to find).
                    (let ((uncovered (remove-if (lambda (gn) (member gn ov-names :test #'equal))
                                                all-guard-vars)))
                      (format t "### GUARD_VARS total=~S in-output-vars=~S UNCOVERED=~S~%"
                              (length all-guard-vars)
                              (- (length all-guard-vars) (length uncovered)) (length uncovered))
                      (format t "### GUARD_VAR_NAMES ~S~%" all-guard-vars)
                      (dolist (gn uncovered)
                        (let ((cv (ignore-errors (odo:state-space-get csp gn nil))))
                          (format t "### UNCOVERED-GUARD-VAR ~A range=~A~%"
                                  gn (and cv (ignore-errors (odo:range-list cv)))))))
                    ;; Also dump the guard EXPRESSIONS so we can see whether they reference original
                    ;; semantic variables or canonicalization gensyms (#:VARnnn).
                    (dolist (ep (append (odo:goal-episode-list plan) (ignore-errors (odo:value-episode-list plan))))
                      (let ((g (odo:annotation ep :kirk/guard)))
                        (when g (format t "### GUARD_EXPR ~A~%" (ignore-errors (odo:constraint-expression (odo:make-constraint g)))))))
                    (format t "### MISSING_VARS count=~S (episode-guard vars unassigned in solution)~%"
                            (length missing))
                    (dolist (m missing) (format t "### MISSINGVAR ~S~%" m))
                    ;; CAUSAL-LINK / THREAT constraint guards: csp-solution-to-state-plan ALSO
                    ;; evaluates these (they gate whether a link is emitted). They reference support/
                    ;; producer selectors -- another place a state-plan guard var can escape output-vars.
                    (let ((cvars nil))
                      (dolist (c (odo:state-plan-constraint-list plan))
                        (let ((e (ignore-errors (odo:constraint-expression c))))
                          (when (and e (eql (ignore-errors (odo:operator e)) 'odo:->))
                            (let ((g (ignore-errors (first (odo:application-arguments e)))))
                              (when g
                                (ignore-errors
                                 (odo:copy g :var-map-fun
                                           (lambda (v) (when (odo:variable-p v)
                                                         (pushnew (odo:name v) cvars :test #'equal)) v))))))))
                      (let ((cuncov (remove-if (lambda (cn) (member cn ov-names :test #'equal)) cvars))
                            (cunassigned nil))
                        (dolist (cn cvars)
                          (let ((sv (ignore-errors (odo:state-space-get solution cn nil))))
                            (when (and sv (not (ignore-errors (odo:assigned-p sv))))
                              (pushnew cn cunassigned :test #'equal))))
                        (format t "### CONSTRAINT_GUARD_VARS total=~S UNCOVERED=~S unassigned-in-sol=~S~%"
                                (length cvars) (length cuncov) (length cunassigned))
                        (dolist (cn cuncov) (format t "### UNCOVERED-CONSTRAINT-GUARD-VAR ~A~%" cn))
                        (dolist (cn cunassigned) (format t "### UNASSIGNED-CONSTRAINT-GUARD-VAR ~A~%" cn))))
                    ;; Is full_solve's manually-built PLAN the SAME object as the planner's goal
                    ;; state-plan (what csp-solution-to-state-plan reconstructs from)? If not, PLAN_OUT
                    ;; solves one plan but reconstructs from another -> mismatched gensyms / DOMAIN-ERROR.
                    (let ((pgsp (ignore-errors (kirk-v2/planner::planner-goal-state-plan planner)))
                          (pgvars nil))
                      (format t "### PLAN-EQ-PLANNER-GOAL? ~A~%" (eq plan pgsp))
                      (when pgsp
                        (dolist (ep (append (odo:goal-episode-list pgsp)
                                            (ignore-errors (odo:value-episode-list pgsp))))
                          (let ((g (odo:annotation ep :kirk/guard)))
                            (when g (ignore-errors
                                     (odo:copy g :var-map-fun
                                               (lambda (v) (when (odo:variable-p v)
                                                             (pushnew (odo:name v) pgvars :test #'equal)) v))))))
                        (format t "### PLANNER_GOAL_GUARD_VARS ~S~%" pgvars)))
                    (finish-output)))
                ;; PLAN_OUT=<path>: serialize the solved state-plan to JSON for the plan visualizer
                ;; (same odo:serialize-to-string the Janeway /plan endpoint returns as goalPlan).
                (let ((plan-out (uiop:getenv "PLAN_OUT")))
                  (when (and plan-out (plusp (length plan-out)))
                    (handler-case
                        (let ((json (odo:serialize-to-string
                                     (kirk-v2/planner::csp-solution-to-state-plan planner solution))))
                          (with-open-file (s plan-out :direction :output
                                                      :if-exists :supersede :if-does-not-exist :create)
                            (write-string json s))
                          (format t "### PLAN_OUT wrote ~A (~D bytes)~%" plan-out (length json)))
                      (error (e) (format t "### PLAN_OUT ERROR: ~A~%" e))))))
              (format t "### NO SOLUTION  solve_s=~,3F  num_dc_iterations=~S  num_candidates=~S  dc_checks=~S~%"
                      elapsed dc-iters num-candidates dc-checks))
          (when timing-on
            (opsat-v3/timing:report-timing opsat-v3/timing:*current-timing-stats*))))))
(uiop:quit 0)
