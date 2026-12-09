#!/usr/bin/env bash
# reproduce.sh -- one-command reproduction of the experiments in "Temporal Planning with
# Uncertainty and Resources through Ordering Constraints" (AAAI-27): the coverage figure
# (e1comb_coverage_3way) and the DC-check scatter in the supplement (dc_full_vs_rp). Builds the CPLEX-free planner image from source, runs the
# full coverage grid under BOTH conflict-generalization modes (full vs resource-pinned),
# and renders both plots.
#
#   ./reproduce.sh            # OpSat grid (full + resource-pinned) + plot        [default]
#   ./reproduce.sh --milp     # ALSO run the MILP/CP baseline (encode blow-up + HiGHS solve)
#   ./reproduce.sh --rebuild  # force-rebuild the Docker image(s) before running
#
# Host requirements: Docker + bash + python3 (standard library only; matplotlib is
# supplied via a helper container when it is not present on the host).
#
# Advanced env overrides: NLIST BLIST REQLIST BUDGET PAR MAXMB SOLVERS MILP_BLIST
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; cd "$HERE"

KIRK_IMG=resource-repro-kirk
MZN_IMG=resource-repro-mzn
PLOT_IMG=resource-repro-plot
RESULTS="$HERE/results"
H="$HERE/harness"

RUN_MILP=0; REBUILD=0
for a in "$@"; do case "$a" in
  --milp)    RUN_MILP=1 ;;
  --rebuild) REBUILD=1 ;;
  -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
  *) echo "unknown argument: $a (try --help)"; exit 2 ;;
esac; done

# Full published grid by default (N=1..14 x b_init{6,9,12} x req{1,3,5}, 90 s budget).
export NLIST="${NLIST:-1 2 3 4 5 6 7 8 9 10 11 12 13 14}"
export BLIST="${BLIST:-6 9 12}"
export REQLIST="${REQLIST:-1 3 5}"
export BUDGET="${BUDGET:-90}"
export PAR="${PAR:-1}"   # the paper ran one instance at a time; PAR>1 is faster but noisier

command -v docker >/dev/null || { echo "ERROR: docker not found on PATH"; exit 1; }
command -v python3 >/dev/null || { echo "ERROR: python3 not found on PATH"; exit 1; }
need_build() { [ "$REBUILD" = 1 ] || ! docker image inspect "$1" >/dev/null 2>&1; }

echo "==> [1/4] Planner image ($KIRK_IMG)"
if need_build "$KIRK_IMG"; then
  docker build -f docker/Dockerfile.kirk -t "$KIRK_IMG" . || { echo "image build FAILED"; exit 1; }
else
  echo "    already built (pass --rebuild to force)"
fi

mkdir -p "$RESULTS"
echo "==> [2/4] Coverage grid -- full-conflict mode (C1)"
IMG="$KIRK_IMG" CM=full            OUT="$RESULTS/full" bash "$H/run_grid.sh"
echo "==> [2/4] Coverage grid -- resource-pinned mode"
IMG="$KIRK_IMG" CM=resource-pinned OUT="$RESULTS/rp"   bash "$H/run_grid.sh"

echo "==> [3/4] Render the coverage figure and the DC-check scatter"
if python3 -c "import matplotlib" >/dev/null 2>&1; then
  ( cd "$RESULTS" && python3 "$H/plot_coverage.py" "$RESULTS/full/results.csv" "$RESULTS/rp/results.csv" \
      && python3 "$H/plot_dc_scatter.py" "$RESULTS/full/results.csv" "$RESULTS/rp/results.csv" )
else
  echo "    host matplotlib absent -> rendering in a helper container"
  need_build "$PLOT_IMG" && docker build -f docker/Dockerfile.plot -t "$PLOT_IMG" .
  docker run --rm -v "$H":/h:ro -v "$RESULTS":/r -w /r "$PLOT_IMG" \
    sh -c "python3 /h/plot_coverage.py /r/full/results.csv /r/rp/results.csv \
      && python3 /h/plot_dc_scatter.py /r/full/results.csv /r/rp/results.csv"
fi
echo "    -> $RESULTS/e1comb_coverage_3way.png, $RESULTS/dc_full_vs_rp.png (+ .pdf)"

if [ "$RUN_MILP" = 1 ]; then
  echo "==> [4/4] MILP/CP baseline -- encode-size blow-up + HiGHS solve (capped at MAXMB)"
  echo "    NOTE: the STNU->MILP encoding grows untenably large; instances whose .mzn exceeds"
  echo "    MAXMB (default 1500 MB) are recorded as encode-explosion and not handed to the solver."
  need_build "$MZN_IMG" && docker build -f docker/Dockerfile.mzn -t "$MZN_IMG" .
  CLIFFS="$H/req_cliffs.csv" KIMG="$KIRK_IMG" MIMG="$MZN_IMG" \
    SOLVERS="${SOLVERS:-highs}" BLIST="${MILP_BLIST:-6}" BUDGET="${BUDGET:-90}" \
    MAXMB="${MAXMB:-1500}" OUT="$RESULTS/milp" bash "$H/run_milp.sh"
  echo "    -> $RESULTS/milp/results.csv"
fi

echo
echo "DONE."
echo "  Figures: $RESULTS/e1comb_coverage_3way.png , $RESULTS/dc_full_vs_rp.png"
echo "  Data   : $RESULTS/full/results.csv , $RESULTS/rp/results.csv"
echo "  Compare: paper-results/full/results.csv , paper-results/resource-pinned/results.csv"
[ "$RUN_MILP" = 1 ] && echo "  MILP   : $RESULTS/milp/results.csv"
