#!/usr/bin/env bash
# run_e1_mip_combined.sh -- MILP/CP baseline for the COMBINED scenario (SCENARIO_REDESIGN final).
# Same pipeline as run_e1_mip.sh: RMPL -> o2m -> .mzn (the cubic STNU->linear DC reduction) -> solve
# with CP-SAT / HiGHS. On this contingent-heavy, two-choice-axis set the reduction is enormous
# (N=2 already ~4.2M constraints / ~340MB), so the MIP can't even FLATTEN, let alone solve -- the
# encode-size explosion + UNKNOWN/timeout verdicts ARE the data vs OpSat (which solves the whole grid).
# Reads req_cliffs.csv (the calibrated combined instances). One instance at a time; rm .mzn right after
# (multi-GB files at larger N would fill the Docker VM). Guard: skip solve if encode exceeds MAXMB.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; source "$HERE/drun.sh"
CLIFFS="${CLIFFS:-$HERE/req_cliffs.csv}"; BUDGET="${BUDGET:-120}"; DSS="${DSS:-8192}"
SOLVERS="${SOLVERS:-cp-sat highs}"; KIMG="${KIMG:-resource-repro-kirk}"; MIMG="${MIMG:-resource-repro-mzn}"
BLIST="${BLIST:-6}"    # which battery cells to run (default: the b=6 column, one per N)
MAXMB="${MAXMB:-1500}" # skip solving if the .mzn exceeds this (encode already lost)
[ -f "$CLIFFS" ] || { echo "missing $CLIFFS" >&2; exit 1; }
STAMP="$(date +%Y%m%d_%H%M%S)"; OUT="${OUT:-$HERE/e1mipcomb-$STAMP}"; mkdir -p "$OUT/inst"
CSV="$OUT/results.csv"
echo "inst,N,K,b_init,deadline,req,constraints,mzn_MB,encode_s,solver,verdict,solve_s,note" > "$CSV"
printf '%-22s %11s %7s %8s | %-8s %-9s %8s %s\n' inst constraints mzn_MB encode_s solver verdict solve_s note

one() {  # N K b deadline req
  local n="$1" k="$2" b="$3" dl="$4" req="$5"
  local id="N${n}K${k}_b${b}_req${req}"
  local rmpl="$OUT/inst/${id}.rmpl" mzn="$OUT/inst/${id}.mzn"
  python3 "$HERE/gen_combined.py" -N "$n" -K "$k" --b-init "$b" --deadline "$dl" --req "$req" \
    -o "$rmpl" >/dev/null 2>&1 || { echo "GEN-FAIL $id" >&2; return; }
  # --- encode: RMPL -> .mzn via o2m ---
  local t0=$(date +%s)
  drun_to $(( BUDGET + 120 )) "mc_enc_${id}_$$" -v "$OUT/inst":/work -v "$HERE/o2m_test.lisp":/o2.lisp:ro \
    -e RMPL_FILE="/work/${id}.rmpl" -e PKG=cogrob -e OUT="/work/${id}.mzn" \
    "$KIMG" sbcl --dynamic-space-size "$DSS" --non-interactive --load /o2.lisp > "$OUT/${id}_encode.log" 2>&1
  local enc=$(( $(date +%s) - t0 ))
  local ncon mb
  ncon=$(grep -c '^constraint' "$mzn" 2>/dev/null || echo 0)
  mb=$(( $(stat -f%z "$mzn" 2>/dev/null || echo 0) / 1000000 ))
  if [ ! -s "$mzn" ] || [ "$ncon" = 0 ]; then
    echo "$id,$n,$k,$b,$dl,$req,${ncon:-0},$mb,$enc,encode,fail,,encode-failed" >> "$CSV"
    printf '%-22s %11s %7s %8s | %-8s %-9s %8s %s\n' "$id" "${ncon:-0}" "$mb" "$enc" encode fail — encode-failed
    rm -f "$mzn"; return; fi
  if [ "$mb" -gt "$MAXMB" ]; then
    echo "$id,$n,$k,$b,$dl,$req,$ncon,$mb,$enc,mzn,skip-solve,,encode-explosion(${mb}MB)" >> "$CSV"
    printf '%-22s %11s %7s %8s | %-8s %-9s %8s %s\n' "$id" "$ncon" "$mb" "$enc" mzn skip-solve — "encode>${MAXMB}MB"
    rm -f "$mzn"; return; fi
  # --- solve the .mzn ---
  for slv in $SOLVERS; do
    local note="" v ss
    drun_to $(( BUDGET + 40 )) "mc_${slv}_${id}_$$" -v "$OUT/inst":/work "$MIMG" \
      minizinc --solver "$slv" --output-objective --statistics --time-limit $(( BUDGET*1000 )) \
      "/work/${id}.mzn" > "$OUT/${id}_${slv}.log" 2>&1
    local rc=$?
    if   grep -q '=====UNSATISFIABLE=====' "$OUT/${id}_${slv}.log"; then v=UNSAT; ss=
    elif grep -q '=====UNKNOWN=====' "$OUT/${id}_${slv}.log"; then v=UNKNOWN; ss=; note="no-answer@budget"
    elif grep -q -- '----------' "$OUT/${id}_${slv}.log"; then v=SAT
      ss=$(grep -oE 'solveTime=[0-9.]+' "$OUT/${id}_${slv}.log"|tail -1|cut -d= -f2)
    else { [ "$rc" = 137 ]||[ "$rc" = 124 ]; } && v=timeout || v=fail
      grep -qiE "out of memory|bad_alloc|memory" "$OUT/${id}_${slv}.log" && note="oom"; ss=; fi
    echo "$id,$n,$k,$b,$dl,$req,$ncon,$mb,$enc,${slv},$v,${ss:-},$note" >> "$CSV"
    printf '%-22s %11s %7s %8s | %-8s %-9s %8s %s\n' "$id" "$ncon" "$mb" "$enc" "$slv" "$v" "${ss:-—}" "$note"
  done
  rm -f "$mzn"
}

echo "E1-MIP-combined: $CLIFFS ; batteries={$BLIST} solvers={$SOLVERS} budget=${BUDGET}s maxmb=$MAXMB"
tail -n +2 "$CLIFFS" | while IFS=, read -r n k b dl req sk; do
  for wb in $BLIST; do [ "$b" = "$wb" ] && one "$n" "$k" "$b" "$dl" "$req"; done
done
echo; echo "CSV: $CSV"
