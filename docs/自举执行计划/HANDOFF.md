# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-08 (after Wave 200 = `docs/todos_self_hosted.md` `SH2-E` `map_runtime.zig` -> pure RX/ZX)
> **Baseline Commit**: pending Wave 200 push on `master` (parent: `d56c43ce6`, Wave 199)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w198-stage2/bin/zxc-bootstrap` (`w198-stage2`, `12.00 MB`, SHA-256 `7817b7e152f9826c0ecd31e4c27bd99cb5ea0585fccad6dc86363b406247aa70`, Tier 2 clean-cache bitwise fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - Checked **`[x]`** in `SH2-E`: `packages/genz/src/zx/loop_copy.zig` (`-604L`, Wave 199), `packages/genz/src/zx/string_append.zig` (`-1,099L`, Wave 199), and `packages/genz/src/zx/map_runtime.zig` (`-2,044L`, Wave 200).
    - Next priority: **`SH-0` / `SH-1` (`pkgs` + `lint` + `dsl` + `AstSink`/`collections.d.zx` boundary clearance)** or **`SH2-A`–`SH2-F`** (`packages/genz/src/zx/` remaining files).

## 2. Wave 200 Summary (`SH2-E` `map_runtime.zig` -> Pure RX/ZX)

- **Pure ZX Expression Lowering (`packages/genz/src/analysis/map_runtime/`, 7 files)**:
    - Migrated `programHasMaps`, `isExclusiveTarget`, `lowerArgToAbi`, `convertOptionalAbiToState`, `wrapPairResult`, `emitMapLiteral`, and `emitLength`/`emitOperation` (`MapOp` enum covering all 8 `Map`/`Set` ops) into pure ZX, exporting `map_runtime_emit_literal` and `map_runtime_emit_operation` in `facade/exports.zx`.
    - Replaced all 5 `map_runtime.zig` call sites in `packages/genz/src/zx/expressions/evaluate.zig` (`+33` net lines after `zig fmt`, `op_switch=+0`).
- **Pure RX/ZX `ZxMap`/`ZxSet` Container Declarations (`packages/genz/src/analysis/map_runtime/declarations/` + `types/definitions/`)**:
    - Built shared `model.zx`, `prepare.zx`, 16 modular `ast/` builders, `hash/` (13 `.zx` + `build_hash.rx`), `eql/` (6 `.zx` + `build_eql.rx`), `table/` (18 `.zx`), `mutate/` (26 `.zx`), `containers/` (4 `.zx`), `publish.zx`, and `build.rx`.
    - Wired `map_origin.zx` + `map.rx` into `packages/genz/src/analysis/types/definitions/build.rx` (`bundle_model.zx` `Rows.maps`), reduced `packages/genz/src/zx/types.zig` (`-9L`), and physically `git rm` `packages/genz/src/zx/map_runtime.zig` (`-2,044L`).
- **`--wave-gate` Proof of Work (`audit_wave.py`)**:
    - `AUDIT=PASS POW=PASS`, `PROD_ZIG: +65 -2085 NET=-2020`, `MAX_SINGLE=+33 (evaluate.zig)`, `SEED_NET=+0`, `EFF_RX_ZX=+7097 (new_files=98, unref=0, micro_wrap=0)`, `REPO_RULES=PASS`.

## 3. Next Wave Target (`SH-1` `dsl` / `lint` / `pkgs` or `SH-0` + `SH2-A`)

- Use `-Dstage0="$PWD/.zig-cache/verification-tmp/w198-stage2/bin/zxc-bootstrap"`.
- Notice `--wave-gate` requires **`PROD_ZIG_NET <= -1,000`** AND **`DELETED_PROD_ZIG >= 2`** (or `-1,800` for monolith single-file deletion). Pick orthogonal self-contained tracks from `SH-1` (`packages/dsl/` + `packages/lint/src/{root,source}.zig` + `packages/pkgs/src/root.zig`) or `SH-0` / `SH2-A`/`SH2-E`/`SH2-F` that together retire `>= 2` `.zig` files and cut `>= 1,000` prod Zig lines cleanly.
