# Plan 665: `[ ] DX-83` Bootstrap & Parser Diagnostics + `[ ] DX-84` Reduction & Bounds Consolidation / RSS Recovery

> **Mode**: Manual `/goal`, `CODEX_DELEGATION=off` (built-in `invoke_subagent` with `Model="Gemini Hydrogen (High)"`, `Workspace="inherit"`, 3 strictly disjoint tracks), `AR-31` strict separation (ZERO edits under `skills/blood-as-teacher/`), NEVER invoke macOS `sample` without hard timeouts.
> **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w659-stage3/bin/zxc-bootstrap` (`14,983,136 B` / `14.29 MiB`, `SHA-256 ece25a8c3a29086e4bf11527d91b583bf195be10473562ae86a5c26c70cf8a8f`)

## Parallel Tracks (Strictly Disjoint `--owns`)

### Track 1 (`DX-83 Bootstrap Diagnostics`)

**`--owns`**: `packages/compiler/build/bootstrap_tool.zig`, `packages/compiler/build/generate_parser.zig`, `packages/compiler/build/resident/service.zig`, `scripts/test_repo_rules.py`

- [x] Emit explicit stderr fallback warning in `bootstrap_tool.zig` when `stage0.len == 0` (`seed.tar.gz` fallback, both build-configure time and `build-seed` shell execution).
- [x] Add `failMain` and wrap `main()` (`args.toSlice`, `--report-unreferenced`, `.Missing`/`.Unknown`/`.Incomplete`, `.StandardAbi`, `.Manifest`/`.Partitioned`, `.Serve`/`.Warm`) and remaining bare `try`s in `generate()` (`EmptyEntrySet`, `prepare_request`, `alloc_batches`, `alloc_roots`, `clone_finalize`, `prepare_digests`, `materialize_interfaces`, `copy_summary`) inside `generate_parser.zig`.
- [x] Add `failService` and wrap bare `try`s in `run()` (`resident_forward`, `resident_init`, `write_summary`) and `serve()` setup inside `resident/service.zig`.
- [x] Preserve existing `23:03` uncommitted assertions in `scripts/test_repo_rules.py` and add minimal regression checks for `bootstrap_tool.zig`, `generate_parser.zig`, and `resident/service.zig`.

### Track 2 (`DX-84 Reduction Unifier` — Phase 1 landed, semantic pass-through split to follow-up)

**`--owns`**: `packages/genz/src/analysis/iteration/reduction/`

- [x] Deduplicate the duplicated `steps < 16` (`E.Identifier` / `Fn.As`) unwrapping loops in `ast_slices.zx` (`unwrapExpr` + `readPtrSlice` -> shared `peelExpr`) and streamline `collectBodyStatements` + `extractSingleSlice` (`353L -> 333L`, zero comments, `<= 360L`; semantic-layer slice path pass-through kept open in `DX-84`).
- [x] Deduplicate `widenType` and `popWidenType` in `vector.zx` (`L236–262` -> `257L`).
- [x] Verify `./zig-out/bin/zxc format --write`, `./zig-out/bin/zxc lint`, and `git diff --check`.

### Track 3 (`DX-84 Bounds Shrinker & CallerIndex Fix` — Phase 1 landed, deeper consolidation split to follow-up)

**`--owns`**: `packages/genz/src/analysis/bounds/`, `packages/genz/src/analysis/module/workflow/execute/driver/init_emit.zx`, `packages/genz/src/analysis/module/workflow/execute/driver/entry_init.zx`, `packages/genz/src/analysis/module/workflow/execute/driver/function_init.zx`

- [x] Add `single_target?: u32` / `target?: u32` fast path, internal-function early exit, and `totalExpressions > 65536` guard inside `buildSingleTarget` in `caller_index.zx` (raise module cap `16384 -> 65536`); update `init_emit.zx`, `entry_init.zx` (`build_caller_index: !in.program.shard_functions`), and `function_init.zx` (`caller_target: in.id`); remove dead `c_idx.is_null` linear fallback & duplicate `totalExpressions` from `entry_facts.zx`.
- [x] Fix cross-manifest RenderCache key soundness (`function_key.rx`, `request/index.zx`, `function_state.zx`, `bounds_seed.zx`, `cache.zig`, `request/model.zx`, `unit/model.zx`) by hashing own inferred `effects.errors` + non-empty interprocedural `bounds_seed`, add `cache_test.zig` cross-program test (`29/29`), and forward `stage0` / `generated-partitions` to `conformance` in root `build.zig`.
- [x] Consolidate duplicated `bounds/` logic: extract `cmp_emit.zx` for `extract_scaled.zx` & `extract_cmp.zx`, parameterize `check_min.zx` with `amount?: u64` for `check_sum.zx` & `check_var_len.zx`, share `sum_sub` matching in `witness_sum.zx`, fold `entry_unwrap.zx` into `unwrap_scopes.zx`, and share loop scalar updates in `loop_scalar_updates.zx` for `entry_measure_loop.zx` & `preserves_expand.zx` (deeper `bounds/` consolidation beyond `-87L` retained open in `DX-84`).
- [x] Verify `./zig-out/bin/zxc format --write`, `./zig-out/bin/zxc lint`, zero remaining references to removed files, and `git diff --check`.

## Orchestrator Serial Verification & Closeout Checklist

- [x] Kill all 3 subagents immediately on completion; verify `zxc lint`/`format --check`, `zig ast-check`, `test_repo_rules.py`, `git diff --check`, ZERO edits under `skills/blood-as-teacher/`
- [x] Pre-bootstrap verification with `w659-stage3`: `packages/compiler` (`zig build test`) and `packages/test` suites
- [x] Monolithic ReleaseSmall 3-stage `w665-stage1..3` (`-Dgenerated-partitions=0`, `stage2 == stage3`); verify `DX-83` stderr diagnostics and run 3x idle `smoke_stage1.py --bin "$S3"`
- [x] Rebuild ReleaseFast `./zig-out/bin/zxc` (`31,157,360 B`) with `$S3` and run full serial matrix (`packages/{compiler,pkgs,cli}` + all 16 `packages/test` suites)
- [x] Health check date (`2026-12-28 03:03`), `audit_wave.py --wave-gate --check-serve --unreferenced-bin "$S3"`, `check_repo_rules.py`, `test_repo_rules.py` BEFORE cache pruning; finalize docs (`[x] DX-83`, `[ ] DX-84` phase-1/2 split, `wave-665.md`, `HANDOFF.md`), clean old stages/caches, commit ALL workspace changes & push
