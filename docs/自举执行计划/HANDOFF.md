# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-09 (after Wave 207 = `SH4-C` `RxLowerProgram` consolidation & `program/statements.zig` deletion + `SH4-F` `Signatures` fold into `Infer` + `SH5-F` `cli` `build/lru.zig` deletion / `modules_fingerprint` / `loop_copy_collect` migration: `PROD_ZIG NET=-1,041`, `DEL_FILES=2`)
> **Baseline Commit**: pending Wave 207 push on `master` (parent: `2620ea2cb`)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w204-stage2/bin/zxc-bootstrap` (`w204-stage2`, `12.47 MB`, SHA-256 `0cc460d9a9778655a4f9f56a4549c247199c3fe5e65489ea3708fbd5c921fb12`, Tier 2 clean-cache bitwise fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - Checked **`[x]`** in `SH2-E`: `packages/genz/src/zx/loop_copy.zig`, `string_append.zig`, `map_runtime.zig`.
    - Checked **`[x]`** in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.
    - Advanced **`SH4-C`**, **`SH4-F`**, and **`SH5-F`**:
        - Physically deleted `packages/compiler/src/rx/analysis/program/statements.zig` (`-298L`) and `packages/cli/src/cli/build/lru.zig` (`-154L`).
        - Consolidated `RxExecuteStatements`, `RxInlineExpression`, `RxProgramStoreBind`, and `RxControlLayout` into single `RxLowerProgram` facade and deleted 8 old wrapper files.
        - Folded `Signatures` zero-copy into `RxExecuteInference` (`InferOutcome` / `solve` / `assignment/validation`), deleting `wrap_signatures.zx`/`unwrap_signatures.zx`.
        - Migrated CLI build LRU (`build/lru/`), module workspace fingerprinting (`build/workspace/modules_fingerprint.zx`), and loop-copy file collection (`loop_copy/`) into pure RX/ZX.
- **Remaining in `packages/compiler/src/rx/` (`~4.6K` production Zig)**:
    - `rx/modules.zig`, `rx/root.zig`, `rx/schema.zig`, `rx/steps.zig`, `rx/analysis/flow_compile.zig`, `rx/analysis/program.zig` (`261L`), `rx/analysis/expression.zig`, `rx/analysis/store/initializer.zig` (`141L`), `rx/analysis/project/{prepare,flow,constraints,mixed,source_graph,contracts,signatures,history}.zig`.
- **Remaining in `packages/genz` (`~6.2K` production Zig)**:
    - `zx/expressions/evaluate.zig`, `zx/uniqueness/{program/{visits,driver},trace,root,memo,summaries}.zig`, `zx/render.zig`, `zx/types.zig`, `zx/modules.zig`, `node/import_payloads.zig`, `zx/module/execution/frame.zig`, `zx/functions/{body,scope,context}.zig`, `zx/construction/publication.zig`.
- **Verification Temp Directory**: `.zig-cache/verification-tmp/` retains pinned `w204-stage2/` and `w198-stage2/` (`w207-pilot-stage1` removed cleanly).

## 2. Wave 207 Summary (`SH4-C` + `SH4-F` + `SH5-F`)

- **Changes**:
    - `packages/compiler/src/rx/analysis/`: absorbed `program/statements.zig` (`-298L`) and `store/initializer.zig` (`-29L`) inline lowering into `RxLowerProgram` (`program/lower/`), removed `Condition.{assumeValue,Cases}` in `expression.zig` (`-48L`), folded `Signatures` zero-copy into `RxExecuteInference` (`project/constraints.zig` `-42L`), and slimmed `program.zig` (`-284L` to `261L`).
    - `packages/cli/`: migrated `build/lru.zig` (`-154L`), `modules_fingerprint` (`build/workspace/modules_fingerprint.zx`), and `loop_copy_collect` (`loop_copy/`) into pure RX/ZX with `rmdir` and zero-copy `readdirMetadata` added to `packages/cli/build/standard.zig` (`+5L`), slimming `build/native.zig` (`-36L`) and `loop_copy.zig` (`-157L`).
- **Tier 1 Verification**:
    - Track 1 Pilot `smoke_stage1.py --bin .zig-cache/verification-tmp/w207-pilot-stage1/bin/zxc-bootstrap`: **`wall=6.66s max_rss=246MB bin=12.36MB STAGE1_SMOKE=PASS`**.
    - `packages/compiler` `zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=.../w207-pilot-stage1/bin/zxc-bootstrap test`: exit 0 (`0 failures`).
    - `packages/cli` `zig build` (`41s`) & `zig build test` (`13s`) with `-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=.../w207-pilot-stage1/bin/zxc-bootstrap`: exit 0.
    - `packages/test` `zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=.../w207-pilot-stage1/bin/zxc-bootstrap test-rx-inference test-rx-text test-rx-cli test-rx-store-paths test-loop-string-copy test-midend-opt test-ownership-contracts`: exit 0 (`3m53s`; `RX CLI: 11 scenarios passed`, `test-rx-store-paths` 16/16, `RX native Store` 8/8, `RX disk project` 9/9).
    - `audit_wave.py --base HEAD --wave-gate --check-serve --verbose`: **`AUDIT=PASS POW=PASS`** (`PROD_ZIG: +262 -1303 NET=-1041`, `DEL_FILES=2`, `MAX_SINGLE=+5`, `SEED_NET=+0`, `EFF_RX_ZX=+156`, `unref=0`, `micro_wrap=0`, `ptrCast=-3`, `op_switch=+0`, `REPO_RULES=PASS`).

## 3. Next Wave Candidates (Use `-Dstage0="$PWD/.zig-cache/verification-tmp/w204-stage2/bin/zxc-bootstrap"` until next Tier 2 promotion)

1. **`SH-4` RX Consolidation (`SH4-B` / `SH4-C` / `SH4-A`)**:
    - Absorb `rx/analysis/flow_compile.zig` (`716L`) + remaining `program.zig` (`261L`), or `rx/analysis/project/{prepare.zig,flow.zig}` / remaining `constraints.zig` attribute packing, or `rx/{modules,root,schema}.zig` + `syntax_adapter`.
2. **`SH-2` `genz` Consolidation (`SH2-A` / `SH2-B` / `SH2-D`)**:
    - Absorb `zx/functions/{body,scope,context}.zig`, `node/{import_payloads,columns}.zig`, or `zx/uniqueness/{visits,driver}.zig`.
3. **100x Cold `zray -> bin` Performance & RSS Optimization**:
    - Investigate end-to-end `zray -> bin` cold wall time & peak RSS improvements (`docs/perf_rss_100x_diagnosis.md`) as dedicated focused waves without mixing refactor/feature tracks.
