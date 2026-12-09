#!/usr/bin/env bash
# run_e1_coverage_grid.sh -- multi-lever E1 coverage grid for the combined scenario. Sweeps the actual
# lever space (N x b_init x req) rather than one hardest case per N, so the coverage curve is over a
# real DISTRIBUTION of instances (easy .. hard). deadline = 115*N, feasibility, 90 s budget.
#   N in {1..14} x b in {6,9,12} x req in {1,3,5} (req clamped to [1, min(N,6)], deduped).
# -> e1cov-<stamp>/results.csv  (then plot with plot_coverage.py <full csv> <rp csv>)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; source "$HERE/drun.sh"
NLIST="${NLIST:-1 2 3 4 5 6 7 8 9 10 11 12 13 14}"; BLIST="${BLIST:-6 9 12}"; REQLIST="${REQLIST:-1 3 5}"
BUDGET="${BUDGET:-90}"; DSS="${DSS:-8192}"; IMG="${IMG:-resource-repro-kirk}"; PAR="${PAR:-2}"; CM="${CM:-full}"
STAMP="$(date +%Y%m%d_%H%M%S)"; OUT="${OUT:-$HERE/e1cov-${CM}-$STAMP}"; mkdir -p "$OUT/inst"
CSV="$OUT/results.csv"
echo "N,K,b_init,deadline,req,resource_links,free_aem,verdict,solve_s,dc_checks" > "$CSV"
printf '%-16s %-11s %9s %8s\n' cell verdict solve_s free

one() {  # N b req
  local n="$1" b="$2" req="$3" k=$(( $1 + 1 )) dl=$(( 115 * $1 ))   # 115*N: consistent with scaling result
  local id="N${n}_b${b}_r${req}" rmpl="$OUT/inst/N${n}_b${b}_r${req}.rmpl" log="$OUT/N${n}_b${b}_r${req}.log"
  python3 "$HERE/gen_combined.py" -N "$n" -K "$k" --b-init "$b" --deadline "$dl" --req "$req" \
    -o "$rmpl" >/dev/null 2>&1 || { echo "GEN-FAIL $id" >&2; return; }
  drun_to $(( BUDGET + 30 )) "cov_${id}_$$" -v "$OUT/inst":/work:ro -v "$HERE/full_solve.lisp":/fs.lisp:ro \
    -e RMPL_FILE="/work/N${n}_b${b}_r${req}.rmpl" -e PKG=cogrob -e SEARCH=depth-first -e CONFLICT_MODE="$CM" \
    -e ORDERED_UNORDERED_LINKS=on -e SUN_PREFIX=on -e OUTPUT_VARS=triggers+choices \
    "$IMG" sbcl --dynamic-space-size "$DSS" --non-interactive --load /fs.lisp > "$log" 2>&1
  local rc=$? rl fa v s dc
  rl=$(grep -oE '### RESOURCE_LINKS=[0-9]+' "$log"|head -1|grep -oE '[0-9]+')
  fa=$(grep -oE 'free=[0-9]+' "$log"|head -1|cut -d= -f2)
  if grep -q '### SOLVED' "$log"; then v=solved
  elif grep -q '### NO SOLUTION' "$log"; then v=nosolution
  else { [ "$rc" = 137 ]||[ "$rc" = 124 ]; } && v=timeout || v=fail; fi
  s=$(grep -oE 'solve_s=[0-9.]+' "$log"|head -1|cut -d= -f2)
  dc=$(grep -oE 'dc_checks=[0-9]+' "$log"|tail -1|cut -d= -f2)
  echo "$n,$k,$b,$dl,$req,${rl:-},${fa:-},$v,${s:-},${dc:-}" >> "$CSV"
  printf '%-16s %-11s %9s %8s\n' "$id" "$v" "${s:-—}" "${fa:-—}"
}

gate() { while [ "$(jobs -rp|wc -l)" -ge "$PAR" ]; do wait -n 2>/dev/null||sleep 1; done; }
echo "E1 coverage grid: N={$NLIST} b={$BLIST} req={$REQLIST} par=$PAR budget=${BUDGET}s"
for n in $NLIST; do
  # req values clamped to forced-skip [1, min(N-1, 5)], deduped (N=1 -> req=1, the trivial/MILP cell)
  reqs=""; for r in $REQLIST; do rr=$r; [ $rr -ge $n ] && rr=$(( n - 1 )); [ $rr -gt 5 ] && rr=5; \
    [ $rr -lt 1 ] && rr=1; case " $reqs " in *" $rr "*) ;; *) reqs="$reqs $rr";; esac; done
  for b in $BLIST; do for r in $reqs; do gate; one "$n" "$b" "$r" & done; done
done
wait
echo; echo "CSV: $CSV"
echo "=== coverage tally ==="
tot=$(($(wc -l < "$CSV")-1)); sol=$(grep -c ',solved,' "$CSV"); ns=$(grep -c ',nosolution,' "$CSV"); to=$(grep -c ',timeout,' "$CSV")
echo "  total=$tot solved=$sol nosolution=$ns timeout=$to"
