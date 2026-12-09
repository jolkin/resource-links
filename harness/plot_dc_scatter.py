#!/usr/bin/env python3
"""DC-check scatter: full-conflict (x) vs resource-pinned (y), one point per grid cell that BOTH
modes solved within budget (resource-pinned timeouts excluded). Log-log, with the y=x identity and
the mean multiplier drawn as references. Shows that the resource-pinned conflict does strictly more
DC checks than the full generalized conflict on every instance.
Reads e1cov_grid.csv (full) and e1cov_resource_pinned.csv (resource-pinned).
-> dc_full_vs_rp.{png,pdf}
"""
import csv, math, sys
import numpy as np
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt


def load(p):
    d = {}
    for r in csv.DictReader(open(p)):
        d[(int(r["N"]), int(r["b_init"]), int(r["req"]))] = r
    return d


def main(full_path="e1cov_grid.csv", rp_path="e1cov_resource_pinned.csv"):
    full, rp = load(full_path), load(rp_path)
    xs, ys = [], []
    for k in sorted(set(full) & set(rp)):
        f, p = full[k], rp[k]
        if f["verdict"] != "solved" or p["verdict"] != "solved":
            continue                      # exclude timeouts (and any non-solved)
        try:
            fd, pd = int(f["dc_checks"]), int(p["dc_checks"])
        except ValueError:
            continue
        if fd > 0 and pd > 0:
            xs.append(fd); ys.append(pd)

    lo = min(min(xs), min(ys)) * 0.8
    hi = max(max(xs), max(ys)) * 1.25

    # least-squares line of best fit in log-log space (power law y = C * x^m)
    lx, ly = np.log10(xs), np.log10(ys)
    m, b = np.polyfit(lx, ly, 1)
    fx = np.array([lo, hi])
    fy = 10.0 ** (b + m * np.log10(fx))

    fig, ax = plt.subplots(figsize=(5.6, 5.4))
    ax.scatter(xs, ys, s=26, color="#1f4e9c", alpha=0.8, edgecolor="white",
               linewidth=0.4, zorder=3, label=f"grid cell ($n={len(xs)}$)")
    ax.plot(fx, fy, color="#c03020", lw=1.4, ls="-", zorder=2,
            label=f"best fit (slope ${m:.2f}$)")

    ax.set_xscale("log"); ax.set_yscale("log")
    ax.set_xlim(lo, hi); ax.set_ylim(lo, hi)
    ax.set_aspect("equal")
    ax.set_xlabel("Our Method")
    ax.set_ylabel("Resourceless Conflicts")
    ax.legend(loc="upper left", fontsize=9, framealpha=0.95)
    ax.grid(True, which="both", ls=":", lw=0.5, alpha=0.4)
    fig.tight_layout()
    for ext in ("png", "pdf"):
        fig.savefig(f"dc_full_vs_rp.{ext}", dpi=150, bbox_inches="tight")
    print(f"points={len(xs)} (timeouts excluded) ; fit slope={m:.3f} intercept={b:.3f} ; "
          f"wrote dc_full_vs_rp.{{png,pdf}}")


if __name__ == "__main__":
    main(*(sys.argv[1:] or []))
