# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-08 (after Wave 205 = `genz` Lowering Execution Consolidation: 4 Zig files deleted, 12 Facade ops & 4 exports retired, `PROD_ZIG NET=-1,044`)
> **Baseline Commit**: pending Wave 205 push on `master` (parent: `9763b6cc5`)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w204-stage2/bin/zxc-bootstrap` (`w204-stage2`, `12.47 MB`, SHA-256 `0cc460d9a9778655a4f9f56a4549c247199c3fe5e65489ea3708fbd5c921fb12`, Tier 2 clean-cache bitwise fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- `docs/todos_self_hosted.md`:
    - Checked **`[x]`** in `SH2-E`: `packages/genz/src/zx/loop_copy.zig` (`-604L`), `packages/genz/src/zx/string_append.zig` (`-1,099L`), and `packages/genz/src/zx/map_runtime.zig` (`-2,044L`).
    - Checked **`[x]`** in `SH4-E`: `packages/compiler/src/rx/analysis/inference/object_closure/replay.zig` (`-347L`) & `packages/compiler/src/rx/analysis/inference/bindings.zig` (`-75L`).
    - Retired in `SH2-A` / `SH2-D` (Wave 202): `node/import_module.zig` (`-164L`), `zx/uniqueness/ahead.zig` (`-501L`), `zx/uniqueness/work.zig` (`-203L`); `driver.zig` & `visits.zig` slimmed (`-111L` / `-141L`).
    - Retired in `SH2-B` / `SH2-C` (Wave 203): `zx/statements/traversal/host.zig` (`-205L`), `zx/transform/execution.zig` (`-235L`), `zx/scope.zig` (`-217L`), `zx/scope/reuse.zig` (`-96L`), `zx/value_call/locals.zig` (`-119L`), and `zx/invocation/execute.zig` (`-295L`); slimmed `iteration_value/root.zig` (`-38L`), `expression_map.zig` (`-36L`), `lower.zig` (`-9L`).
    - Retired in `SH2` (Wave 205): `zx/growth.zig` (`-154L`), `zx/iteration.zig` (`-396L`), `zx/iteration/execution/frame.zig` (`-166L`), `zx/iteration_value/types.zig` (`-55L`), 12 Facade ops (`LoopFields`, `StoreState`, `ExecuteLoopLayout`, `EntryFlags`, `LowerLoop`, `GrowthDelivery`, `IterationTypesEmit`, `Construction`, `StateEntryEmit`, `StableTypeNames`, `AppendReferences`, `PublicExports`) and 4 exports (`string_append_program_needs_growth`, `reference_thread`, `scalar_type`, `borrow_eligible_input`); slimmed `lower.zig` (`-133L`), `modules.zig` (`-64L`), `render.zig` (`-61L`), `names.zig` (`-37L`), `references.zig` (`-27L`), `evaluate.zig` (`-22L`).
- **Remaining in `packages/genz` (`~6.2K` production Zig)**:
    - Largest remaining targets: `zx/expressions/evaluate.zig`, `zx/uniqueness/{program/{visits,driver},trace,root,memo,summaries}.zig`, `zx/render.zig`, `zx/types.zig`, `zx/modules.zig`, `node/import_payloads.zig`, `zx/module/execution/frame.zig`, `zx/functions/{body,scope,context}.zig`, `zx/construction/publication.zig`.
- **Archived Pilot Note**: Initial `SH4-D` + `SH4-F` Pilot Slice 1 remains archived at `.zig-cache/verification-tmp/w204-sh4df-pilot1.patch` and `.zig-cache/verification-tmp/w204-sh4df-pilot1-untracked.tar.gz` (unlocked by `w204-stage2` `out_held`).

## 2. Wave 205 Summary (`genz` Lowering Execution Consolidation)

- **Changes**:
    - Absorbed `LowerLoop`, non-sort `Transform`, `string_append`, `GrowthDelivery`, and `IterationTypesEmit` into `LowerParallel` (`tasks/parallel/execute/run.rx`) and `SharedState` (`types/cache/prepare.rx`), deleting `growth.zig`, `iteration.zig`, `iteration/execution/frame.zig`, and `iteration_value/types.zig` and fixing `evaluate.zig` `need_call` for `value_mode != null` `.call`.
    - Merged `Construction` + `StateEntryEmit` into `StateConversionEmit` (`state/conversion/emit/run.rx`), folded `string_append_program_needs_growth` into `AbiDefinitions` (`types/definitions/growth.rx`), `StableTypeNames` into `StableNames`, `reference_thread` into `ReferenceGraph`, `PublicExports` into `LowerEntryDeclarations` (`entry_resume.rx` covering both `Phase.Auxiliary` and `type_only` `Phase.Types`), `shouldBorrowInput` & `ValueMode` setup into `LowerFunctionBody` RX & `adapter_selection.zx`, and retired `AppendReferences` + `Scalar` + dead `node`/`import_payloads` helpers.
- **Tier 1 Verification**:
    - `smoke_stage1.py --bin .zig-cache/verification-tmp/w205-genz-pilot-stage1/bin/zxc-bootstrap`: **`wall=5.61s max_rss=240MB bin=12.18MB STAGE1_SMOKE=PASS`** (`infer 2009ms, emit 2793ms, write 263ms`; down `-0.80s / -2 MB / -0.29 MB bin` vs `w204-stage2`).
    - `packages/compiler` `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=.../w205-genz-pilot-stage1/bin/zxc-bootstrap`: exit 0.
    - `packages/test` `test-loop-string-copy test-map-set test-midend-opt test-ownership-contracts test-module-generation` (`-Dstage0=.../w205-genz-pilot-stage1/bin/zxc-bootstrap`): exit 0.
    - `audit_wave.py --base HEAD --wave-gate --check-serve --verbose`: **`AUDIT=PASS POW=PASS`** (`PROD_ZIG: +585 -1629 NET=-1044`, `DEL_FILES=4`, `MAX_SINGLE=+42`, `SEED_NET=+0`, `EFF_RX_ZX=+264`, `unref=0`, `micro_wrap=0`, `REPO_RULES=PASS`).

## 3. Next Wave Target (`SH4-D` + `SH4-F` OR Remaining `genz` `SH-2`)

- Use pinned `-Dstage0="$PWD/.zig-cache/verification-tmp/w204-stage2/bin/zxc-bootstrap"`.
- Ready parallel/orthogonal options:
    1. **`SH4-D` + `SH4-F` (`compiler/rx/analysis/inference` + `project/constraints`)**: apply archived Pilot Slice 1 (`w204-sh4df-pilot1.patch` + tarball) cleanly against `w204-stage2`, verify `zx_weaken_*` removal on `solve/iterate.rx` (`smoke_stage1.py <= 255 MB / <= 7.0s` + `test-rx`), then physically `git rm` `inference/{types,expression,nodes,scope,objects,sequences}.zig` + `constraints/step_scratch.zig`.
    2. **Continue `genz` `SH-2` cleanup**: absorb `zx/functions/body.zig` (`242L`) into `module/workflow/execute/` + `LowerFunctionDeclarations`, `node/import_payloads.zig`/`columns.zig` or `zx/uniqueness/{visits,driver}.zig` into `UniquenessProgram` RX/ZX (`SH2-D`).
