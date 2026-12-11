# Temporal Planning with Uncertainty and Resources through Ordering Constraints

Jake Olkin, Tiago Vaquero, Brian C. Williams. AAAI-27.

**Project page:** https://jolkin.github.io/resource-links/ (paper, supplement, poster)

This repository holds the experiments for the paper: the instance generator, the planner driver,
the 108 rover instances, the result tables reported in the paper, and a one-command script that
rebuilds everything from source in Docker.

The planner itself (Kirk / OpSat) lives in the MIT MERS enterprise repository and is not copied
here. The Docker build fetches it at the exact commit used for the paper:

> [gitlab.com/mit-mers/enterprise/enterprise @ `93ee10f9`](https://gitlab.com/mit-mers/enterprise/enterprise/-/tree/93ee10f9f06442764b03ef5d48cfe2590165ffc2)

---

## Quick start

```bash
./reproduce.sh
```

This builds the planner image from source, runs the 108-instance grid under both conflict modes,
and writes the two figures to `results/`:

- `e1comb_coverage_3way.png`: coverage within 90 s (the paper's results figure)
- `dc_full_vs_rp.png`: DC checks, full vs. resource-pinned (supplement)

To also run the MILP/CP baseline:

```bash
./reproduce.sh --milp
```

Force a clean image rebuild with `./reproduce.sh --rebuild`.

### Host requirements
- **Docker** and **bash**
- **Python 3** (standard library only; if `matplotlib` is not installed, the figures are rendered
  in a helper container)

### Grid and runtime
The grid is **N = 1..14 legs × b_init ∈ {6, 9, 12} × req ∈ {1, 3, 5}** (req clamped per N, 108
instances), each solved with a 90 s budget. The paper ran one instance at a time (`PAR=1`, the
default). The full mode takes about half an hour; the resource-pinned mode times out on about a
third of the grid and takes about two hours. `PAR=4 ./reproduce.sh` is faster, but
timings near the 90 s budget become noisier. For a smoke test, restrict the grid, e.g.
`NLIST="1 2 3 4 5 6" ./reproduce.sh`.

A cell counts as solved only if it finishes within 90 s (`solve_s` in the CSV). The container is
killed 30 s after the budget, so a few cells appear in the CSV as `solved` with `solve_s > 90`;
these are not counted as covered.

---

## Results reported in the paper

`paper-results/` holds the runs behind the camera-ready numbers (one instance at a time, on an
Apple-silicon Mac):

| Mode | Solved within 90 s | File |
|---|---|---|
| Full conflicts (ours) | 108 / 108, max 58.1 s | `paper-results/full/results.csv` |
| Resource-pinned (ablation) | 69 / 108 (64%) | `paper-results/resource-pinned/results.csv` |

Columns: `N, K, b_init, deadline, req, resource_links, free_aem, verdict, solve_s, dc_checks`.
DC-check counts are deterministic and should match exactly; solve times depend on the machine.
The instances in `instances/` are the generator's output for this grid
(`harness/gen_combined.py`, deterministic).

---

## Where the paper-relevant code lives

All links below point into the enterprise repository at the pinned commit.

Resource-link extraction is in **one file**:

> [`kirk-v2/src/planner/resource-links.lisp`](https://gitlab.com/mit-mers/enterprise/enterprise/-/blob/93ee10f9f06442764b03ef5d48cfe2590165ffc2/kirk-v2/src/planner/resource-links.lisp)

It compiles each resource *requirement*, together with the *modifiers* that act on that resource,
into CSP constraints. The entry point is **`construct-resource-constraint`** (line 222).

| Paper concept | Function(s) | What it builds |
|---|---|---|
| **Ordering constraints** (resource links) | **`create-ordering-constraints`** (line 363); the per-modifier trigger `a_em` is created in **`create-modifier-constraints`** (line 270) | one guarded precedence per modifier: a beneficial modifier is ordered before the requirement, a detrimental one after, and the alternative is no precedence |
| **Requirement constraint** (Eq. 3) | **`create-master-constraint`** (line 428) | one linear inequality over the modifiers' signed contributions, each counted when its trigger and guard hold |
| **Pruning** | see below | removes redundant links and orderings so the search does not branch on non-decisions |

Pruning:
- **Forced-order pruning** (in `create-modifier-constraints`): a modifier the network forces
  *after* the requirement cannot affect it and is skipped; one forced *before* always counts and is
  pinned. Precedence is an O(1) lookup via `build-precedence-closure` / `is-previous-event`
  (lines 517 / 501).
- **Prefix pruning** (`create-prefix-constraints`, line 393): consistency between forced orders
  collapses the 2^K forced-before subsets of a requirement to the K+1 meaningful prefixes.
- Optional and **off** in the paper's runs: worst-case discharge
  (`resource-requirement-worst-case-sufficient-p`, line 172) and window-based ordering
  (`distance-forced-order`, line 83).

These are controlled by special variables documented at the top of the file. The experiments enable
the ordered/unordered encoding (`ORDERED_UNORDERED_LINKS=on`) and prefix pruning (`SUN_PREFIX=on`).

### Conflict modes (the two planner curves)
The full vs. resource-pinned ablation is implemented in the STNU subsolver's conflict extraction:

> [`opsat-v3/src/subsolvers/temporal-networks/stnu.lisp`](https://gitlab.com/mit-mers/enterprise/enterprise/-/blob/93ee10f9f06442764b03ef5d48cfe2590165ffc2/opsat-v3/src/subsolvers/temporal-networks/stnu.lisp), `*conflict-mode*` (line 22)

`:full` returns the generalized negative-cycle conflict, in which both choices and resource
orderings generalize. `:resource-pinned` keeps the generalized cycle but pins the resource
orderings to their current assignment. The driver selects the mode with the `CONFLICT_MODE`
environment variable (`harness/full_solve.lisp`).

---

## The MILP/CP baseline

`./reproduce.sh --milp` encodes each calibrated instance (`harness/req_cliffs.csv`) as a MiniZinc
model and hands it to a solver. The encoding uses pairwise distance variables with shortest-path
and no-negative-cycle constraints, guarded temporal bounds, and auxiliary variables for the Eq. 3
terms. It omits the wait constraints of Cui et al. (2015), so it checks a relaxation of dynamic
controllability that can only favor the baseline (full model in the supplement).

The encoding grows very large: millions of constraints at N = 1 and multiple GB within a few legs.
Instances whose `.mzn` exceeds **`MAXMB` (default 1500 MB)** are recorded as `encode-explosion` and
not solved. Encode size is recorded in `results/milp/results.csv` (`constraints`, `mzn_MB`,
`encode_s`) either way.

The bundled solver is **HiGHS** (included in the stock MiniZinc image). The paper also reports
**OR-Tools CP-SAT**, which must be added from an architecture-matched OR-Tools release:

1. Download the OR-Tools release for your platform.
2. Point MiniZinc at its `share/minizinc/solvers` directory (`MZN_SOLVER_PATH`) and its `lib`
   (`LD_LIBRARY_PATH`), e.g. by extending `docker/Dockerfile.mzn`.
3. `SOLVERS="cp-sat highs" ./reproduce.sh --milp`

---

## No proprietary solvers

The experiments are solved entirely by the STNU dynamic-controllability checker plus integer
resource constraints; neither CPLEX nor IPOPT is ever called. The planner image omits both (the
CPLEX bindings are excluded from the ASDF source registry in `docker/Dockerfile.kirk`).

---

## Layout

```
reproduce.sh                one-command entry point
docker/
  Dockerfile.kirk           planner build (fetches enterprise at the pinned commit)
  Dockerfile.mzn            MiniZinc + HiGHS, for the MILP baseline
  Dockerfile.plot           matplotlib helper, used when the host lacks it
harness/
  gen_combined.py           instance generator (rover scenario)
  full_solve.lisp           planner driver: one full-horizon solve per instance
  run_grid.sh               the coverage grid (one conflict mode per call)
  run_milp.sh               the MILP/CP baseline (encode + solve, with size cap)
  o2m_test.lisp             RMPL to MiniZinc encoder driver (MILP baseline)
  plot_coverage.py          renders e1comb_coverage_3way.{png,pdf}
  plot_dc_scatter.py        renders dc_full_vs_rp.{png,pdf}
  drun.sh                   docker-run-with-timeout helper
  req_cliffs.csv            calibrated instances for the MILP baseline
instances/                  the 108 generated instances (.rmpl)
paper-results/              the runs reported in the paper
docs/                       project page (GitHub Pages)
```

## Citation

```bibtex
@inproceedings{olkin2027resourcelinks,
  title     = {Temporal Planning with Uncertainty and Resources through Ordering Constraints},
  author    = {Olkin, Jake and Vaquero, Tiago and Williams, Brian C.},
  booktitle = {Proceedings of the AAAI Conference on Artificial Intelligence},
  year      = {2027}
}
```

## License

BSD 3-clause; see `LICENSE` (same terms as the enterprise repository).
