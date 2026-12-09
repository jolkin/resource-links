#!/usr/bin/env python3
"""E1 extended coverage: cumulative % of the representative forced-skip grid (N=1..14) solved vs
runtime. OpSat clears all 14; the MILP/CP incumbents clear only the N=1 cell (1/14) -- so OpSat
climbs to 100% while the incumbents plateau at ~7%.
Reads e1tight_grid.csv (OpSat forced-skip grid). MILP N=1 solve times hard-coded (E1_MILP_COMBINED).
-> e1comb_coverage_ext.{png,pdf}
"""
import csv, sys
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

BUDGET = 90.0
STYLE = {"C1": ("Ours", "#1f4e9c", "o"),
         "highs": ("HiGHS", "#e08214", "s"),
         "cp-sat": ("OR-Tools", "#2a8a3e", "^")}
# MILP/CP solve only the smallest (N=1) cell of the grid; times from E1_MILP_COMBINED_RESULTS.
MILP_N1 = {"cp-sat": 22.7, "highs": 30.1}


def num(x):
    try: return float(x)
    except (TypeError, ValueError): return None


def main(path="e1cov_grid.csv", rp_path=None):
    rows = list(csv.DictReader(open(path)))
    # normalize verdict strings ("### SOLVED" or "solved")
    def vd(r):
        v = (r.get("verdict") or "").lower()
        return "solved" if "solved" in v else ("nosolution" if "nosolution" in v or "no solution" in v else v.strip())
    # keep only FORCED-SKIP cells (req < N; the observe-choice stays meaningful) for N>1; N=1 kept as the
    # smallest-mission / MILP-comparison cell. Excludes maximally-tight all-science (req=N) edge cells.
    rows = [r for r in rows if int(r["N"]) == 1 or int(r["req"]) < int(r["N"])]
    # coverage denominator = FEASIBLE cells (exclude proven-infeasible); timeouts/fails count as unsolved
    feas = [r for r in rows if vd(r) != "nosolution"]
    total = len(feas)
    # enforce the 90 s budget by solve_s (not the generous container-kill margin): a cell counts as
    # covered only if it SOLVED with solve_s <= BUDGET. Slower/timed-out cells are uncovered.
    opsat = sorted(s for r in feas if vd(r) == "solved"
                   and (s := num(r["solve_s"])) is not None and s <= BUDGET)
    n_ns = sum(1 for r in rows if vd(r) == "nosolution")
    # MILP solves only the N=1 cells (encodable size); count them among the feasible set
    n1_cells = sum(1 for r in feas if int(r["N"]) == 1)

    fig, ax = plt.subplots(figsize=(6.8, 4.7))
    # OpSat (full): step through solved times
    lab, col, mk = STYLE["C1"]
    xs = [0.04] + opsat
    ys = [0.0] + [100.0*(i+1)/total for i in range(len(opsat))]
    ax.step(xs, ys, where="post", color=col, lw=2.4, label=lab)
    ax.plot([opsat[-1]], [100.0*len(opsat)/total], marker=mk, color=col, ms=7)
    # optional rp_path: resource-pinned ablation (same denominator), drawn as a middle curve
    if rp_path:
        rp = sorted(s for r in csv.DictReader(open(rp_path))
                    if vd(r) == "solved" and (s := num(r["solve_s"])) is not None and s <= BUDGET)
        rlab, rcol = "Resourceless Conflicts", "#6a3d9a"
        rxs = [0.04] + rp; rys = [0.0] + [100.0*(i+1)/total for i in range(len(rp))]
        ax.step(rxs, rys, where="post", color=rcol, lw=2.2, ls="-.", label=rlab)
        ax.plot([rp[-1]], [100.0*len(rp)/total], marker="D", color=rcol, ms=6)
    # MILP peers: solve only the N=1 cells -> step to n1_cells/total then flat
    for name in ("highs", "cp-sat"):
        lab, col, mk = STYLE[name]
        t = MILP_N1[name]
        frac = 100.0*n1_cells/total
        ax.step([0.04, t, BUDGET], [0.0, frac, frac], where="post", color=col, lw=2.2, ls="--", label=lab)

    ax.set_xscale("log")
    ax.set_xlabel("runtime (s, log)")
    ax.set_ylabel("% solved")
    ax.set_ylim(-4, 104)
    ax.set_xlim(0.04, 130)
    ax.axvline(BUDGET, color="grey", ls=":", lw=1, alpha=0.7)
    ax.legend(loc="upper left", fontsize=9)
    fig.tight_layout()
    out = "e1comb_coverage_3way" if rp_path else "e1comb_coverage_ext"
    for ext in ("png", "pdf"):
        fig.savefig(f"{out}.{ext}", dpi=150, bbox_inches="tight")
    print(f"feasible cells={total} (excluded {n_ns} infeasible) ; "
          f"OpSat solved={len(opsat)} ({100.0*len(opsat)/total:.0f}%) ; MILP/CP {n1_cells}/{total} (N=1)")
    print(f"wrote {out}.{{png,pdf}}")


if __name__ == "__main__":
    main(*(sys.argv[1:] or []))
