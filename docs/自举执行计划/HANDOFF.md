# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-08 (after Wave 202 = `SH2-A`/`SH2-D` `genz` dead-engine retirement, `shouldBorrowInput` unification & `UniquenessProgram` `Revisions`/`Work` absorption)
> **Baseline Commit**: pending Wave 202 push on `master` (parent: `f054b4cc0`, Wave 201)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w198-stage2/bin/zxc-bootstrap` (`w198-stage2`, `12.00 MB`, SHA-256 `7817b7e152f9826c0ecd31e4c27bd99cb5ea0585fccad6dc86363b406247aa70`, Tier 2 clean-cache bitwise fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - Checked **`[x]`** in `SH2-E`: `packages/genz/src/zx/loop_copy.zig` (`-604L`), `packages/genz/src/zx/string_append.zig` (`-1,099L`), and `packages/genz/src/zx/map_runtime.zig` (`-2,044L`).
    - Checked **`[x]`** in `SH4-E`: `packages/compiler/src/rx/analysis/inference/object_closure/replay.zig` (`-347L`) & `packages/compiler/src/rx/analysis/inference/bindings.zig` (`-75L`).
    - Retired in `SH2-A` / `SH2-D` (Wave 202): `packages/genz/src/node/import_module.zig` (`-164L`), `packages/genz/src/zx/uniqueness/ahead.zig` (`-501L`), and `packages/genz/src/zx/uniqueness/work.zig` (`-203L`); `driver.zig` & `visits.zig` slimmed (`-111L` / `-141L`).
    - Next high-leverage targets in `packages/genz/src/` and `packages/compiler/src/`:
        - `SH2-A` / `SH2-B` / `SH2-C` / `SH2-E` / `SH2-F`: `genz/src/node/{import_payloads,columns}.zig`, `genz/src/zx/{lower,expression_map,iteration,types,modules}.zig`, `genz/src/zx/{expressions,functions,state_value,invocation,construction,module/frame}.zig`.
        - `SH-3.1` / `SH-3.2` / `SH-4.2` / `SH-4.3`: `compiler/src/zx/modules/` (`link/`, `artifact/`, `parse_cache/`, `execution/`) or `compiler/src/rx/analysis/{inference/types,project/constraints,prepare,flow}.zig`.

## 2. Wave 202 Summary (`SH2-A`/`SH2-D` `genz` Dead Engine Retirement & `UniquenessProgram` `Revisions`/`Work` Self-Hosting)

- **Dead Code & Facade Cleanup (`packages/genz/src/`)**:
    - Physically `git rm` `node/import_module.zig` (`-164L`) and retired `NodeModuleCommit` (along with `emit_tagged/{unwrap,wrap}_node_module_commit.zx` and 6 files in `analysis/node_headers/module/`).
    - Added `borrow_eligible_input` in `analysis/facade/exports.zx` and rewrote `shouldBorrowInput` in `zx/lower.zig` (`-47L` net).
- **`UniquenessProgram` `Revisions`/`Work` Absorption & `ahead.zig`/`work.zig` Deletion**:
    - Physically `git rm` `zx/uniqueness/ahead.zig` (`-501L`) and replaced private worker pool with shared `zx.parallel.spread` (`Workers`) in `zx/uniqueness/root.zig` (`+48L`).
    - Retired `UniquenessMemoProbe`, merged `VisitBody` -> `VisitBatch` (removing 15 dead RX/ZX files), absorbed `Revisions` & `Work` queue/layer scheduling into `UniquenessProgram` RX/ZX, and physically `git rm` `zx/uniqueness/work.zig` (`-203L`), slimming `program/driver.zig` (`-111L`), `program/visits.zig` (`-141L`), and `summaries.zig` (`-12L`).
    - Fixed `const` slice binding in `compiler/src/rx/analysis/inference/types.zig:153` (`+1L`).
- **Verification & `--wave-gate` Proof of Work**:
    - `smoke_stage1.py --bin .zig-cache/verification-tmp/w202-stage1/bin/zxc-bootstrap`: `wall=6.35s max_rss=243MB bin=12.46MB STAGE1_SMOKE=PASS` (`infer 2171ms, emit 2871ms, write 294ms`).
    - `packages/compiler`: `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w198-stage2` passed (exit 0).
    - `packages/test`: `test-loop-string-copy`, `test-map-set`, `test-midend-opt`, `test-type-validation`, `test-module-generation`, `test-persistent-cache` all passed (exit 0, 5/5 persistent-cache).
    - `audit_wave.py`: `AUDIT=PASS POW=PASS`, `PROD_ZIG: +276 -1407 NET=-1131`, `DEL_FILES=3`, `MAX_SINGLE=+48 (root.zig)`, `SEED_NET=+0`, `EFF_RX_ZX=+111 (new_files=1, unref=0, micro_wrap=0)`, `ptrCast=-6`, `op_switch=-1`, `REPO_RULES=PASS`.

## 3. Next Wave Target (`compiler/zx/modules/link/` + `artifact/` or `genz` `node/`/`zx/`)

- Use `-Dstage0="$PWD/.zig-cache/verification-tmp/w198-stage2/bin/zxc-bootstrap"`.
- Notice `--wave-gate` requires **`PROD_ZIG_NET <= -1,000`** AND **`DELETED_PROD_ZIG >= 2`** (or `-1,800` for monolith single-file deletion), with **`MAX_SINGLE <= +50`**. Strictly protect end-to-end `zray -> bin` cold/warm wall-clock time and peak RSS (`<= 260 MB / <= 9.25s` on `smoke_stage1.py`).
