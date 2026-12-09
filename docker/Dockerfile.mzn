# ─────────────────────────────────────────────────────────────────────────────
# MiniZinc image for the OPTIONAL MILP/CP baseline (`./reproduce.sh --milp`).
#
# The stock MiniZinc distribution bundles the HiGHS MILP solver, which is the
# portable off-the-shelf incumbent we compare against. (Our paper also reports
# OR-Tools CP-SAT; that solver is not bundled and must be grafted from an
# architecture-matched OR-Tools release — see README "Optional: CP-SAT".)
#
# Build (context = package root):
#   docker build -f docker/Dockerfile.mzn -t resource-repro-mzn .
# ─────────────────────────────────────────────────────────────────────────────
FROM minizinc/minizinc:latest

# (No changes needed — HiGHS is included. This thin wrapper just pins a stable
#  local tag so reproduce.sh does not depend on the upstream tag moving.)
