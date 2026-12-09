# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-09 (after Wave 208 = `SH4-H`/`SH3-A` `compiler` `signature_plan`/`regular_calls` & dead lexer/analysis removal + `core` dead trims + `SH5-E`–`SH5-I` `cli` `store/cache/stamp`, `lint/batch`, `watch/events`, `observation`, `publication/stat_probe`, `rx/load`, `native_sources` literal decode: `PROD_ZIG NET=-1,008`, `DEL_FILES=4`)
> **Baseline Commit**: pending Wave 208 push on `master` (parent: `b34f2b8b4`)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w204-stage2/bin/zxc-bootstrap` (`w204-stage2`, `12.47 MB`, SHA-256 `0cc460d9a9778655a4f9f56a4549c247199c3fe5e65489ea3708fbd5c921fb12`, Tier 2 clean-cache bitwise fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - Checked **`[x]`** in `SH2-E`: `packages/genz/src/zx/loop_copy.zig`, `string_append.zig`, `map_runtime.zig`.
    - Checked **`[x]`** in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.
    - Advanced **`SH4-H`**, **`SH3-A`**, **`SH5-E`–`SH5-I`**:
        - Added pure ZX `backends/zig/signature_plan/*` and `regular_calls/*` to absorb signature selection/assembly (`library.zig`) and regular call grouping/scanning (`modules.zig` `-154L`); physically `git rm`'d `compiler/build/lexer.zig`, `zx/analysis/binding_path.zig`, `zx/analysis/types/view.zig`, `zx/frontend/lex.zig`, and unused `.rx`/`.zx` wrappers, plus trimmed dead `pub fn`s in `packages/core` and `packages/compiler`.
        - Migrated CLI package store verification stamps (`store/cache/stamp/*`, `store.zig` `-165L`), batch lint directory collection (`lint/batch/*`, `batch.zig` `-113L`), watch event path collection (`watch_paths.zx`, `events.zig` `-65L`), directory listing/digest/receipt/presence (`watch/observation/read.zig` `-77L`, `git rm content_request.zx`), publication directory probes (`stat_probe.zx`, `directory.zig` `-20L`), RX project root reuse (`reuse_root.zx`, `load.zig` `-28L`), and Zig string literal escape decoding (`literal.zx`/`decode_escape.zx`, `native_sources.zig` `-24L`).
- **Remaining in `packages/compiler/`**:
    - `rx/` (`~4.6K`: `rx/{modules,root,schema,steps}.zig`, `rx/analysis/{flow_compile,program,expression,store/initializer}.zig`, `rx/analysis/project/{prepare,flow,constraints,mixed,source_graph,contracts,signatures,history}.zig`)
    - `zx/{frontend,analysis,ir,modules}` & `backends/zig/{modules,library,cache,output}.zig`
- **Remaining in `packages/genz` (`~6.2K` production Zig)**:
    - `zx/expressions/evaluate.zig`, `zx/uniqueness/{program/{visits,driver},trace,root,memo,summaries}.zig`, `zx/render.zig`, `zx/types.zig`, `zx/modules.zig`, `node/import_payloads.zig`, `zx/module/execution/frame.zig`, `zx/functions/{body,scope,context}.zig`, `zx/construction/publication.zig`.
- **Verification Temp Directory**: `.zig-cache/verification-tmp/` retains pinned `w204-stage2/` and `w198-stage2/` (`w208-pilot-stage1` removed cleanly).

## 2. Wave 208 Summary (`SH4-H`/`SH3-A`/`core` + `SH5-E`–`SH5-I`)

- **Tier 1 Verification**:
    - Track 1 Pilot `smoke_stage1.py --bin .zig-cache/verification-tmp/w208-pilot-stage1/bin/zxc-bootstrap`: **`wall=5.87s max_rss=244MB bin=12.38MB STAGE1_SMOKE=PASS`**.
    - `packages/compiler` `zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=.../w204-stage2/bin/zxc-bootstrap test`: exit 0 (`12s`).
    - `packages/cli` `zig build` & `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=.../w208-pilot-stage1/bin/zxc-bootstrap`: exit 0 (`54s`); `zxc --help` and directory `zxc lint` smoke PASS.
    - `packages/test` (`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w208-pilot-stage1`): `test-package-store`, `test-package-archive`, `test-package-manifest`, `test-native-packages` (`4/4`), `test-watch-recovery`, `test-rx-watch`, `test-rx-cli` (`11/11`), `test-rx-project-cli` (`16/16`), `test-loop-string-copy`, `test-rx-inference`, `test-midend-opt`, `test-ownership-contracts`, `test-watch-library` (`1/1`), `test-native-aliases` (`10/10`), `test-rx-store-paths` (`16/16`), `test-rx-state-app` (`8/8`), `test-native-generation` (`1/1`) all PASS. (Baseline historical issues remain isolated: `test-backend-publish` missing `observed.zig`, `test-toolchain` `standalone_test.ts` L56–58 `toolchains/<digest>` path mismatch, and `355fb9d00`-era `test-{scanner-metadata,expression-preparation,template-preparation,type-parser}` fixture ABI mismatch.)
    - `audit_wave.py --base HEAD --wave-gate --check-serve --verbose`: **`AUDIT=PASS POW=PASS`** (`PROD_ZIG: +188 -1196 NET=-1008`, `DEL_FILES=4`, `MAX_SINGLE=+6`, `SEED_NET=+0`, `EFF_RX_ZX=+705`, `unref=0`, `micro_wrap=0`, `ptrCast=+0`, `op_switch=-1`, `REPO_RULES=PASS`).

## 3. Next Wave Candidates (Use `-Dstage0="$PWD/.zig-cache/verification-tmp/w204-stage2/bin/zxc-bootstrap"` until next Tier 2 promotion)

1. **`SH-4` RX Consolidation (`SH4-B` / `SH4-C` / `SH4-A` / `SH4-F`)**:
    - Continue absorbing `rx/analysis/flow_compile.zig` + `program.zig`, `rx/analysis/project/{prepare,flow,constraints}.zig`, or `rx/{modules,root,schema}.zig` + `syntax_adapter`.
2. **`SH-2` `genz` Consolidation (`SH2-A` / `SH2-B` / `SH2-D`)**:
    - Absorb `zx/functions/{body,scope,context}.zig`, `zx/construction/publication.zig`, `node/{import_payloads,columns}.zig`, or `zx/uniqueness/{visits,driver}.zig`.
3. **100x Cold `zray -> bin` Performance & RSS Optimization**:
    - Continue end-to-end `zray -> bin` cold wall time & peak RSS improvements (`docs/perf_rss_100x_diagnosis.md`) toward the 100x target.
