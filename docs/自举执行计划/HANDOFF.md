# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-08 (after Wave 199 = `docs/todos_self_hosted.md` `SH2-E` `loop_copy.zig` + `string_append.zig`)
> **Baseline Commit**: pending Wave 199 push on `master` (parent: `f4894ea98`, Wave 198)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w198-stage2/bin/zxc-bootstrap` (`w198-stage2`, `12.00 MB`, SHA-256 `7817b7e152f9826c0ecd31e4c27bd99cb5ea0585fccad6dc86363b406247aa70`, Tier 2 clean-cache bitwise fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - Reconciled `SH-0` prerequisite (`Lower` / `AstSink` removal depends on `SH-2`) and added `loop_copy.zig`, `string_append.zig`, `map_runtime.zig` to `SH2-E`.
    - Checked **`[x]`**: `packages/genz/src/zx/loop_copy.zig` (`-604L`) and `packages/genz/src/zx/string_append.zig` (`-1,099L`).

## 2. Wave 199 Summary (`SH2-E` `loop_copy.zig` + `string_append.zig` -> Pure ZX)

- **`loop_copy` (`packages/genz/src/analysis/loop_copy/`, 10 pure ZX files)**:
    - Migrated loop/string-copy alias witness & formatting analysis from `packages/genz/src/zx/loop_copy.zig` (`-604L`) into pure ZX exported via `loop_copy_analyze` and `loop_copy_format`, keeping `packages/genz/src/zx/render.zig` as a `+46L` thin adapter.
- **`string_append` (`packages/genz/src/analysis/string_append/`, 13 pure ZX files)**:
    - Migrated loop string-append plan analysis (`program_needs_growth`, `analyze_loop`, `collect_sites`, etc.) and structured AST emitters (`named_ref`, `wrap_buffers`, `emit_piece`, `emit_init`, `emit_copy`, `emit_append`) into pure ZX.
    - Added `force_growth: bool` to `packages/genz/src/analysis/types/definitions/{bundle_model.zx,build.rx,growth.rx}` so `types.zig` reuses `analysis/growth/` declarations without `emitGrowthDecls`.
    - Shared `appendAstFragment` in `packages/genz/src/zx/construction/publication.zig` (`+13L`) and replaced `string_append.zig` (`-1,099L`) with thin adapters in `types.zig` (`+21L`), `lower.zig` (`+19L`), `iteration.zig` (`+41L`), and `expressions/evaluate.zig` (`+35L`).
- **Verification & `--wave-gate` Proof of Work**:
    - `audit_wave.py --base HEAD --wave-gate --check-serve`: `AUDIT=PASS POW=PASS`, `PROD_ZIG: +205 -1733 NET=-1528`, `DEL_FILES=2`, `MAX_SINGLE=+46 (render.zig)`, `SEED_NET=+0`, `unref=0`.
    - `w199-stage1` smoke (`smoke_stage1.py`): **`wall=6.07s max_rss=235MB bin=12.16MB STAGE1_SMOKE=PASS`**.
    - Tier 1 (`w198-stage2`): `packages/test` (`test-loop-string-copy test-map-set`), `packages/compiler` (`test` & `test-rx`), `packages/cli` (`build` & `test`) -> `TIER1_ALL=PASS`; `zxc fmt`/`lint` -> `ZERO_WARN=PASS`; `check_repo_rules.py` -> `REPO_RULES=PASS`.

## 3. Next Wave Target (`SH2-E` `map_runtime.zig` or `SH-1`)

- Use `-Dstage0="$PWD/.zig-cache/verification-tmp/w198-stage2/bin/zxc-bootstrap"`.
- Continue `docs/todos_self_hosted.md` with **`SH2-E` `packages/genz/src/zx/map_runtime.zig` (`2,044L`)**: migrate `ZxMap`/`ZxSet` runtime declarations, literal lowering, length, and operation AST emission into pure `packages/genz/src/analysis/map_runtime/` ZX modules (`force_map` in `types/definitions` reusing shared AST declaration builders) and physically `git rm packages/genz/src/zx/map_runtime.zig`, or tackle `SH-1` (`pkgs`/`lint`/`dsl`). Remember `--wave-gate` requires `DELETED_PROD_ZIG >= 2` OR `PROD_ZIG_NET <= -1,800` for single large file deletion (`map_runtime.zig` is `2,044L`!).
