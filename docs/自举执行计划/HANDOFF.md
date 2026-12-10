# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-10 (after Wave 233 = `docs/zx_namespace_consolidation_plan.md` Phase 1 / Wave A: consolidated all Tier 1 top-level generated runtime primitives into `pub const zx = struct { ... };`, replaced hardcoded `"zxConvert"` with structured AST `function_no_inline` / `node.Function.no_inline`, unified `runtime/ref.zx`, updated 3 precomputed AST node offsets, updated `type_shards/root_scope.zx` & `fingerprint` `v95`; `ZERO_LEGACY_IN_MAIN=PASS`, `DOD_GREP=PASS`, `FMT_AND_LINT=PASS`; `w233-stage2` **`10.99 MB`** [`11,519,216 B`, `__TEXT 11,319,737 B`], `sha256(w233-stage2) == sha256(w233-stage3) == 69d555e0...`; `smoke_stage1.py` **`6.53s / 254 MB`**, cold `main.json` **`6.68s / 298.7 MiB`**, cold `execution.json` **`7.84s / 336.6 MiB`**, `calc.zx` empty-cache **`4.17s / 308.8 MiB`** / `B1` **`1.33s / 310.5 MiB`** / warm fill **`4.11s / 310.3 MiB`** / warm reuse **`0.00s / 10.1 MiB`** [`166,248 B`, `'42'`]; promoted **`w233-stage2`** as line 1 default `stage0`; `test-ownership-contracts` **`118/118`**, `test-map-set` **`10/10`**, `test-loop-string-copy` **`4/4`**, `test-stores` **`236/236`**, `bytes-index`/`tagged-union`/`iterate-buffer`/`loop-initial-ownership`/`rx-inference`/`type-validation`/`module-generation` PASS, `compiler` `test-rx` **`380/380`** & `test` **`39/39`**, `cli` `test` **`35/35`**, `state_app_test.ts` [`ReleaseSmall`] **`8/8`**)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w233-stage2/bin/zxc-bootstrap` (`w233-stage2`, `10.99 MB` / `11,519,216 B`, SHA-256 `69d555e04e5b48e9aed98526aabc718bb522507bcc4ff2ca36add9292277b312`, bitwise `stage2 == stage3` fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- **`docs/zx_namespace_consolidation_plan.md` (User Immediate Priority)**:
    - **`[x]` Phase 1 / Tier 1A (Wave A — Wave 233)**: Tier 1 top-level generated runtime primitives (`Slice`, `Map`, `Set`, `Arena`, `allocate`, `reserve`, `reserveExclusive`, `renew`, `convert`, private `convertFields`/`convertValue`, `copy`, private `copySlice`/`copyFields`/`copyUnion`/`copyMap`) consolidated into `pub const zx = struct { ... };` (non-`pub` outer `const zx` in single-module mode), structured `function_no_inline` eliminating `"zxConvert"` hardcoding, unified `packages/genz/src/analysis/runtime/{const,ref}.zx`, 3 precomputed AST node offsets updated, `type_shards/root_scope.zx` & `fingerprint` `v95` updated, 8 test files + local `const zx` shadowing test green, 3-stage fixpoint verified.
    - **`[ ]` Phase 1 / Tier 1B (Immediate Next, Wave 234)**: Consolidate hashed generated artifact filenames & type symbols to `<3字符type>_<8位base36>` (`packages/core/src/hash/base36.zx`, `mod_<8b36>.zig`, `typ_<8b36>`, `val_<8b36>`, `viw_<8b36>`, `ini_<8b36>.zig`, `pub_<8b36>.zig`, `types/abi_<id>_<8b36>.zig`, preserving `zxc_partition_<N>.o`), collision checks, and Tier 1B test assertions.
    - **`[ ]` Phase 2 (Wave B — Wave 235)**: Consolidate the 7 Store `Request`/`Adapter` protocol methods (`zxScratchBacking`, `zxStoreClaim`, `zxResolveStoreSlot`, `zxReadStoreSlot`, `zxObserveStore`, `zxCommitPrepared`, `zxApplyPreparedEdits`) into nested `pub const zx = struct { ... };`, updating static call sites `@TypeOf(ctx.*).zx.<method>(ctx, ...)`, `packages/genz/src/analysis/store/has_method.zx` (`@hasDecl`), and 3 store tests (`batch_observe.zig`, `sparse_observe.zig`, `sparse_request_test.zig`).
    - **`[ ]` Phase 3 (Wave C — Optional / Separate Waves)**: Tier 3a (`@"zx.constants"` -> `zx.constants` via 2-stage bootstrap bridge) and Tier 3b (internal `zx_*` file-private helpers).
- `docs/todos_self_hosted.md`:
    - **P0 Strict Annotation-Free Ownership & Lifecycle Model**:
        - **`[x]` Mechanism 1 (Step A Pilots 1–2e-4 + `.omit([...])`)**
        - **`[x]` Mechanism 4 (Step B Pilot 2 / Wave 231 + Wave 232 CLI/census wiring)**: `compiler.loop_copy.analyzeOwnershipConflicts`/`formatConflict`, `zxc check --check-ownership` (including `.rx` & cross-file attribution), and `ZXC_CHECK_OWNERSHIP=1|strict` bootstrap audit hook.
        - **`[ ]` Mechanism 3 (Step A Pilots 3a–3c done; Pilot 3d remaining `ListOperation` loop temporaries)**.
        - **`[ ]` Step B Pilot 3 (Phase 1 census done in Wave 232 -> Phase 2 resumes cleanly after `zx_namespace_consolidation_plan.md`)**: Baseline census `807` (`main=452`, `execution=353`, `io=0`, `host=2`) ready for false-positive tightening + `copy(...)` migration + hard-error enforcement & `zx_weaken` retirement.
    - Checked `[x]` in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked `[x]` in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.

## 2. Wave 233 Summary & Verified Metrics

- **Scope**:
    - `packages/genz/`: Structured `node.Function.no_inline` + `function_no_inline: bool[]` column across AST/declaration/printer tables; created `analysis/runtime/{const,ref}.zx` and removed `string_append/named_ref.zx`; renamed Tier 1 constants & eliminated hardcoded `"ZxSlice"`/`"ZxMap"`/`"ZxSet"`; updated 3 precomputed AST node counts (`list_nodes = 5`, `definitions/construct` `map_or_set = pointer_nodes`, `abi/span` `map_set_nodes = 4`); wrapped `growth`/`maps`/`arena` outer declarations into `pub const zx = struct { ... };` in `zx/types.zig`.
    - `packages/compiler/`: Merged 6 root seeds into `"zx"` in `type_shards/root_scope.zx`; bumped `fingerprint/const.zx` domain to `"zxc.zig.input.v95"`.
    - `packages/test/`: Updated 8 test files + added `single-module local const zx and field zx coexist with zx runtime namespace` in `tests/ownership/returns_test.zig`.
- **Verified Smoke, Fixpoint, RSS & Benchmarks (`w233-stage2`)**:
    - `w233-stage2`: `11,519,216 B` (`10.99 MB`), `__TEXT = 11,319,737 B`; `sha256(w233-stage2) == sha256(w233-stage3) == 69d555e04e5b48e9aed98526aabc718bb522507bcc4ff2ca36add9292277b312`; promoted to `.zig-cache/.cleanup-keep` line 1.
    - `smoke_stage1.py` (`main.json`): `w233-stage1` `7.73s / 250 MB / 10.99 MB`; `w233-stage2` **`6.53s / 254 MB / 10.99 MB`** (`infer 1903ms, emit 3861ms, write 215ms`, `STAGE1_SMOKE=PASS`).
    - `/usr/bin/time -l` cold runs (`--partitions 4`, empty `fn_cache`): `main.json` **`6.68s real / 298.7 MiB`** (`peak 289.9 MiB`); `execution.json` **`7.84s real / 336.6 MiB`** (`-7.8 MiB` vs W231).
    - `calc.zx` (`--mode app --optimize small`, `w233-stage2` `packages/cli/zig-out/bin/zxc`, `166,248 B`, `'42'`): empty-cache `--no-cache` **`4.17s / 308.8 MiB`**; `B1` `--no-cache` **`1.33s / 310.5 MiB`**; warm fill **`4.11s / 310.3 MiB`**; warm reuse **`0.00s / 10.1 MiB`**.
    - Tests PASS (`-Dstage0=w233-stage2 -Dgenerated-partitions=4`): `test-ownership-contracts` **`118/118`**, `test-map-set` **`10/10`**, `test-loop-string-copy` **`4/4`**, `test-stores` **`236/236`**, `test-iterate-buffer`/`test-loop-initial-ownership`/`test-bytes-index`/`test-tagged-union`/`test-type-validation`/`test-rx-inference`/`test-module-generation` PASS, `compiler` `test-rx` **`380/380`** & `test` **`39/39`**, `cli` `test` **`35/35`**, `state_app_test.ts` (`ReleaseSmall`) **`8/8`**. (`test-state-threading` `4/5` & `ReleaseSafe` `test-rx-state-app` match `w231-stage2` baseline identically.)

## 3. Next Wave Priority (Wave 234)

1. **`docs/zx_namespace_consolidation_plan.md` Phase 1 / Tier 1B (`<3字符type>_<8位base36>` Short Naming for Generated Artifacts & Hash Symbols)**:
    - Create `packages/core/src/hash/base36.zx` (`fromBytes`, `fromHex`, fixed 8-char lowercase `[0-9a-z]`).
    - Rename `zxc_module_` -> `mod_`, `zx_type_` -> `typ_`, `value_` / `view_value_` -> `val_` / `viw_` (avoiding `viw_val_`), `zxc_store_initial_` -> `ini_`, `public_` -> `pub_`, and `types/abi_<id>_<64hex>.zig` -> `types/abi_<id>_<8b36>.zig` (keeping `zxc_partition_<N>.o` untouched for bootstrap continuity).
    - Add deterministic collision checks in `names/{functions,types}.zx`, bump fingerprint version, update Tier 1B test assertions (`scalar_wrapper`, `library/bundle_test`, `library_publish/entry_test`) + add `base36` tests, and verify 3-stage fixpoint + perf/RSS.
2. **Wave 235**: `docs/zx_namespace_consolidation_plan.md` Phase 2 (Wave B: Store `Request.zx`/`Adapter.zx`).
3. **Subsequent**: Phase 3 (Wave C) as needed, then resume **P0 Step B Pilot 3** (`ZXC_CHECK_OWNERSHIP=1` `807` baseline -> false-positive tightening -> explicit `copy(...)` migration -> hard compile error & retiring `zx_weaken`).
