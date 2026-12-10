# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-10 (after Wave 235 = `docs/zx_namespace_consolidation_plan.md` Phase 2 / Wave B: consolidated the 7 Store `Request`/`Adapter` protocol methods into nested `pub const zx = struct { ... };`, added `base_type.zx`/`invoke_zx.zx`/`request/mark_zx.zx`/`adapter/mark_zx.zx`, updated `has_method.zx` [`@hasDecl(Base, "zx") and @hasDecl(Base.zx, method)`], switched `Adapter.zx` methods to `self: anytype` with outer `@This()`, updated 10 generated call sites + `fingerprint` `v97` + 3 store loop tests; `TIER2_DOD_GREP=PASS`, `FMT_AND_LINT=PASS`; `w235-stage2` **`11.03 MB`** [`11,568,496 B`, `__TEXT 11,361,406 B`], `sha256(w235-stage2) == sha256(w235-stage3) == cc9c6a819...`; `smoke_stage1.py` **`6.62s / 245 MB`**, cold `main.json` **`6.33s / 243.6 MiB`**, cold `execution.json` **`7.54s / 334.5 MiB`**, `calc.zx` empty-cache **`5.13s / 311.7 MiB`** / `B1` **`0.89s / 242.4 MiB`** [`167,304 B`, `'42'`]; promoted **`w235-stage2`** as line 1 default `stage0`; `compiler` **`380/380`**, `cli` **`35/35`**, `packages/test` 12 Store & boundary suites green, `test-store-reclamation` 3 OOM failures verified identical to `w234-stage2` baseline)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` (`w235-stage2`, `11.03 MB` / `11,568,496 B`, SHA-256 `cc9c6a819d3c3a795b0794832e1f320546a7ce6c21d980cff6a966f5cafc4351`, bitwise `stage2 == stage3` fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- **`docs/zx_namespace_consolidation_plan.md` (Phase 1 & Phase 2 Complete; Phase 3 Optional/Deferred)**:
    - **`[x]` Phase 1 / Tier 1A (Wave A — Wave 233)**: Tier 1 top-level generated runtime primitives consolidated into `pub const zx = struct { ... };`.
    - **`[x]` Phase 1 / Tier 1B (Wave A2 — Wave 234)**: Hashed generated artifact filenames & type symbols consolidated to `<3字符type>_<8位base36>`.
    - **`[x]` Phase 2 (Wave B — Wave 235)**: Store `Request` & `Adapter` (`StoreContext_N`) internal protocol methods (`scratchBacking`, `storeClaim`, `resolveStoreSlot`, `readStoreSlot`, `observeStore`, `commitPrepared`, `applyPreparedEdits`) consolidated under `pub const zx = struct { ... };`, `has_method.zx` switched to `@hasDecl(Base, "zx") and @hasDecl(Base.zx, method)`, static call sites switched to `Base.zx.<method>(ctx, ...)`, 3 store loop tests updated & verified.
    - **`[ ]` Phase 3 (Wave C — Optional / Deferred)**: Tier 3a (`@"zx.constants"` -> `zx.constants` via 2-stage bootstrap bridge) and Tier 3b (internal `zx_*` file-private helpers) — deferred so execution returns immediately to Priority 1 P0 Strict Annotation-Free Lifecycle Model.
- `docs/todos_self_hosted.md`:
    - **P0 Strict Annotation-Free Ownership & Lifecycle Model**:
        - **`[x]` Mechanism 1 (Step A Pilots 1–2e-4 + `.omit([...])`)**
        - **`[x]` Mechanism 4 (Step B Pilot 2 / Wave 231 + Wave 232 CLI/census wiring)**: `compiler.loop_copy.analyzeOwnershipConflicts`/`formatConflict`, `zxc check --check-ownership` (including `.rx` & cross-file attribution), and `ZXC_CHECK_OWNERSHIP=1|strict` bootstrap audit hook.
        - **`[ ]` Mechanism 3 (Step A Pilots 3a–3c done; Pilot 3d remaining `ListOperation` loop temporaries)**.
        - **`[ ]` Step B Pilot 3 (Immediate Next)**: Resume Phase 2 of Step B Pilot 3 on Wave 232 `ZXC_CHECK_OWNERSHIP=1` `807` baseline (`main=452`, `execution=353`, `io=0`, `host=2`): tighten false positives (temporary/dead post-loop copies & pure scalar reads) -> explicit `copy(...)` migration on real remaining snapshots -> hard compile error on implicit COW & retiring `zx_weaken`.
    - Checked `[x]` in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked `[x]` in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.

## 2. Wave 235 Summary & Verified Metrics

- **Scope (`PROD_ZIG NET=0`)**:
    - `packages/genz/src/analysis/store/{base_type,has_method,invoke_zx}.zx`: Added `baseType`, switched `hasMethod` to `@hasDecl(Base, "zx") and @hasDecl(Base.zx, method)`, added `invokeZx`.
    - `packages/genz/src/analysis/{allocator/scratch_names,store/claim/const}.zx` & 10 call sites: Renamed protocol methods (`scratchBacking`, `storeClaim`, `resolveStoreSlot`, `readStoreSlot`, `observeStore`, `commitPrepared`, `applyPreparedEdits`) and switched generated invocations to `Base.zx.<method>`.
    - `packages/genz/src/analysis/store/request/` (`model`, `prepare`, `mark_zx`, `container`, `build.rx`) & `packages/genz/src/analysis/store/adapter/` (`model`, `initialize`, `finish`, `mark_zx`, `parameters`, `begin`, `commit`, `observe`, `read_slot`, `resolve_slot`, `scratch_backing`, `container`, `build.rx`): Nested `pub const zx = struct { ... };` namespaces (`Request.zx.*` takes `*Request`; `Adapter` outer `begin`/`commit` take `@This()` and nested `Adapter.zx.*` take `self: anytype` since block-local `StoreContext_N` cannot self-reference inside struct method signatures).
    - `packages/compiler/src/backends/zig/fingerprint/const.zx` (`"zxc.zig.input.v97"`) & `packages/test/tests/stores/loop/{batch_observe,sparse_observe,sparse_request_test}.zig`.
- **Verified Smoke, Fixpoint, RSS & Benchmarks (`w235-stage2`)**:
    - `w235-stage2`: `11,568,496 B` (`11.03 MB`), `__TEXT = 11,361,406 B`; `sha256(w235-stage2) == sha256(w235-stage3) == cc9c6a819d3c3a795b0794832e1f320546a7ce6c21d980cff6a966f5cafc4351`; promoted to `.zig-cache/.cleanup-keep` line 1.
    - `smoke_stage1.py` (`main.json`): `w235-stage1` `7.82s / 244 MB / 11.03 MB`; `w235-stage2` **`6.62s / 245 MB / 11.03 MB`** (`infer 1886ms, emit 3877ms, write 283ms`, `STAGE1_SMOKE=PASS`).
    - `/usr/bin/time -l` cold runs (`--partitions 4`, empty `fn_cache`): `main.json` **`6.33s real / 243.6 MiB RSS`** (`peak 237.4 MiB`, **`-0.28s / -50.2 MiB`** vs W234); `execution.json` **`7.54s real / 334.5 MiB RSS`** (`peak 330.3 MiB`, **`-0.28s / -2.4 MiB`** vs W234).
    - `calc.zx` (`--mode app --optimize small`, `w235-stage2` `packages/cli/zig-out/bin/zxc`, `167,304 B`, `20 -> '42'`): empty-cache `--no-cache` **`5.13s / 311.7 MiB`** (`peak 73.9 MiB`); `B1` `--no-cache` **`0.89s / 242.4 MiB`**; warm fill **`0.66s / 168.9 MiB`**; incremental rebuild **`0.65s / 169.1 MiB`**.
    - Tests PASS (`-Dstage0=w235-stage2 -Dgenerated-partitions=4`): `compiler` **`380/380`** (`test-rx` **`39/39`**, `test` **`341/341`**), `cli` `test` **`35/35`**, `packages/test` 12 Store & boundary suites green (`test-stores`, `test-rx-store-loop`, `test-rx-store-runtime`, `test-rx-store-io`, `test-store-alias-lifetime`, `test-store-ownership-proof`, `test-rx-memory-state`, `test-ownership-contracts`, `test-library-store-publish`, `test-library-rx-boundary`, `test-scalar-wrapper`, `test-types-sharding`); `test-store-reclamation` (`readonly.zig` `2/2`, 3 OOM-injection failures matched `w234-stage2` baseline identically).

## 3. Next Wave Priority (Wave 236)

1. **P0 Strict Annotation-Free Lifecycle Model — Step B Pilot 3 (Baseline Census Triage & False-Positive Tightening)**:
    - Run `ZXC_CHECK_OWNERSHIP=1` on `w235-stage2` against the bootstrap manifests (`main`, `execution`, `io`, `host`) to capture/classify the `807` baseline warnings, eliminate false positives on non-escaping / scalar-only / dead post-loop references in `compiler.loop_copy` (`analyzeOwnershipConflicts`), then migrate remaining genuine snapshot sites to explicit `copy(...)` before promoting implicit COW to a hard compile error and retiring `zx_weaken`.
