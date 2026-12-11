# Wave 274: Zero-Copy `extra_functions` Lookup Eliminating Per-Private-Function Global Table Copy Spike

- **Date**: 2026-12-11
- **Stage0 Used**: `w272-stage3` (`11.22 MB`, SHA-256 `df62316a8473700e031fdd77e04f12cca838db245cfa7ab82a8f6ee087592b9a`) -> validated with `w274-stage1` (`11.24 MB`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)
- **Result**: Eliminated a `+366 MB` `03e_compile_done` transient RSS spike (`298 MB -> 617–628 MB`) uncovered when private functions first entered `main.json`, by replacing per-private-function deep copying of the global ~4,000-row `Functions` table with zero-copy two-segment `extra_functions?: Complete` lookup (`PROD_ZIG +0/-0 NET=0`, `SEED_NET=0`, `0` ownership conflicts).

## 1. Root Cause & Fix

1. **Root Cause Discovered During Shortcut Lint Pilot**:
    - While piloting E6 shortcut lint modules (which introduced file-private helper functions inside `packages/lint/` inside `main.json`), `smoke_stage1.py` jumped from `298 MB` (`w273-stage1`) to `617–619 MB` (`w272-stage3` also jumped to `628 MB` on the same source tree).
    - `ZXC_PROFILE=1` isolated the `+366 MB` transient spike cleanly to `03e_compile_done` (`03d_solver_done max_rss=226 MB -> 03e_compile_done max_rss=592 MB`, dropping back to `98 MB` after `03f_compact_done`).
    - `packages/compiler/src/zx/analysis/analyzer/module/privates/combine.zx` deep-copied all 9 columns (`input_types`, `output_types`, `ownership`, `stores`, `expressions`, `control`, `roots`, `contracts`, `externals`) of the global ~4,000-entry `Functions` table via `copy(base.*).concat(extra.*)`: once per private function (`append_one.zx`), plus twice more for the default export (`module/body.rx` and `module/ownership.rx`), creating 23+ concurrent deep copies during `03e_compile_done` parallel compilation.
    - The in-progress E6 shortcut lint work was safely archived in `.zig-cache/verification-tmp/w275-shortcut-lint.tar` for immediate landing on top of this fix in the next wave.

2. **Two-Segment Zero-Copy `extra_functions?: Complete` Lookup (16 `.zx`/`.rx` files, `PROD_ZIG NET=0`)**:
    - Threaded `extra_functions?: Complete` alongside borrowed `functions: Functions` in `expressions/traversal/model.zx`, `statements/traversal/initial.zx`, `body.rx`, and `expressions/traversal/initial.zx` (keeping `expressions/traversal/initial.zx`'s `Input` unchanged so RX callers `constants/declarations/item/analyze.rx` and `expression_program/evaluate.rx` retain exact struct shapes).
    - Replaced direct indexing in `expressions/traversal/imported/enter.zx` with two-segment lookup across `work.functions` and `work.extra_functions` (using `fn_row` to avoid shadowing `core/type_table/row`).
    - Updated `ownership/request.zx` to pass `suffix` directly from `in.extra_functions` (only `K` private rows, borrowing when `self_function == null`) instead of copying the 4,000-row base table.
    - Removed per-step/per-module `privates/combine` calls from `module/privates/{model.zx,loop_init.zx,prepare_one.zx,step.rx,append_one.zx}`, `module/body.rx`, and `module/ownership.rx`, limiting `combine` strictly to rare cold paths (`projection.zx` capture errors, `asynchronous.zx`, `parallel/resume.zx`).

## 2. Verified Metrics, Regressions & Audits

- **`w274-stage1` Build (`46s`, `0` errors)**: `11.24 MB` (`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`).
- **`smoke_stage1.py` (`w274-stage1`, `main.json`)**: **`wall=11.22s, max_rss=298MB, bin=11.24MB`** (`infer 4987ms, emit 4193ms, write 260ms`), **`STAGE1_SMOKE=PASS`** (Peak RSS restored from `617–628 MB` spike back down to `298 MB` baseline!).
- **Tier 1 Regression Matrix (`-Dstage0=w274-stage1`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - `packages/test`: `12/12` suites passed (`test-private-functions`, `test-ownership-contracts`, `test-ergonomics`, `test-walk`, `test-collections-find-append`, `test-literals-patterns`, `test-rx-union-switch`, `test-rx-inference`, `test-integer-widening`, `test-loop-string-copy`, `test-map-set`, `test-rx-state-app`, `3m12s`, `exit 0`, `0` leaks).
    - `packages/compiler`: `zig build test-rx test` -> **`exit 0`**.
    - `packages/cli`: `zig build` + `zig build test test-stores` -> **`exit 0`**.
    - `packages/pkgs`: `zig build` -> **`exit 0`**.
- **Line & Rule Audits**:
    - `PROD_ZIG +0/-0 NET=0` (`MAX_SINGLE=+0`, `SEED_NET=+0`, `unref=0`).
    - `scripts/check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
    - `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS`**.
