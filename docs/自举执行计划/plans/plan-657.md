# Plan 657: `[x] MP-2b` Prefix Formatting, Lint Rules, Expanded Barrel Checks, and Inspect Path Resolution

> **Mode**: Manual `/goal`, `CODEX_DELEGATION=off` (built-in `invoke_subagent` with `Model="Gemini Hydrogen (High)"`, `Workspace="inherit"`, 3 strictly disjoint tracks), `AR-31` strict separation (ZERO edits under `skills/blood-as-teacher/`), ZERO new syntax (`import prefix` / `<Prefix>` / `~scope/pkg` / `..N/` / `^dir/`) in self-hosting `.zx`/`.rx` until `MP-3` promotes `stage0`. Note: `fold_deep_relative` (`>=3` raw `../` -> `..N/`) stays `false` until `MP-4` after `MP-3` promotes `stage0`.
> **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w654-stage3/bin/zxc-bootstrap` (`14,950,224 B` / `14.26 MiB`, `SHA-256 e1c2baf2bc8a0f62a63109763ac4f6891264ac3ec0dfab285cdf91b14d57918a`)

## Shared Cross-Track Contract

- `packages/lint/src/source/model.zx` (`ImportItem`):
  `{ path: u8[], name: u8[], path_start: u64, path_end: u64, prefix: bool, type_only: bool, exported: bool, start: u64, end: u64 }`
- `packages/lint/src/imports/order/model.zx` (`Item`):
  `{ path: u8[], name: u8[], prefix: bool, type_only: bool, start: u64 }`
- `packages/lint/src/policy/const.zx` & `packages/cli/src/cli/lint/policy/const.zx`:
    - `prefix_decl: u8 = 16` (`text = local_name`, `extra = base_target`)
    - `unused_prefix: u8 = 17` (`text = local_name`)
    - `rx_import: u8 = 18` (`text = raw_path`, `extra = attr_name`)
    - `prefix_invalid: u8 = 19` (`text = diagnostic_message`)

## Parallel Tracks (Strictly Disjoint `--owns`)

### Track 1 (`Lint Package — Format Ordering, Path Rewrite & Policy Findings`)

**`--owns`**: `packages/lint/`

- [x] Update `ImportItem` (`source/model.zx`), `syntax/spacing_header.zx`, `spacing/header.zx` to merge `header.prefixes` with `header.imports` sorted by `start` offset (`source.zig` inspected, passes `view.storage` with `.prefixes`).
- [x] Update `imports/order/{model,category,numeric_parent,path_order}.zx` & `imports/plan/{less_than,normalize_path,section}.zx`: top `prefix` group (`0`, sorted by `name`), Group 1 (`std:`/`zig:`/`c:`/`~scope|pkg`), Group 2 (`@/` -> `@name/` -> `^dir/`), Group 3 (`..N/` desc N -> `../../` -> `../` -> `./`), Group 4 (`import type`), `..1/`/`..2/` -> `../`/`../../` normalization (including single-item sections), and `fold_deep_relative = false` helper for `MP-4`.
- [x] Update `policy/{const,prefix_match,zx_imports,rx_prefix,rx_check}.zx` and `imports/barrel/const.zx` to emit `prefix_decl`, `unused_prefix`, `rx_import`, `prefix_invalid` (skipping `<Prefix>` from RX import/deep scans) and update `msg_deep_relative`.
- [x] Format/lint modified `.zx`/`.rx` and `zig ast-check` modified `.zig` (NO `zig build`).

### Track 2 (`Compiler XML/Remap + CLI Lint Policy & Inspect map/show`)

**`--owns`**: `packages/compiler/src/zx/frontend/syntax/`, `packages/cli/src/cli/lint/`, `packages/cli/src/cli/inspect/`

- [x] Sync `remap_spacing.zx` to remap `path_start`/`path_end` and preserve `prefix`/`name`.
- [x] Add RX pre-layout pass in `zx/frontend/syntax/xml/` (`hoist_prefixes.zx`, `hoist_and_layout.rx`, `rewrite_paths.zx`, `rewrite_and_layout.rx`) hoisting `<Prefix as="..." from="..." />` to top of `<Module>` sorted alphabetically by `as` and rewriting `..1/`/`..2/` -> `../`/`../../` on non-expression `from`/`module`/`fn` attrs cleanly & idempotently.
- [x] Update `cli/lint/policy/` (`const.zx`, `model.zx`, `paths.zx`, `parse_prefixes.zx`, `alias_roots.zx`, `evaluate.zx`, `fs_checks.zx`, `resolve_target.zx`, `resolve_numeric.zx`, `resolve_ancestor.zx`): load `pkg.yaml` `prefixes`, detect `prefix-shadow-conflict`, `unused-prefix`, `ambiguous-ancestor-prefix`, run expanded-path Barrel checks on ZX + RX, and keep deep relative imports as warnings.
- [x] Update `cli/inspect/{references,callers,caller_paths,caller_prefixes,caller_ancestor,manifest}.zx` to skip `<Prefix>`/`import prefix` base paths in dependency refs and resolve `@<local>/`, `@<pkg>/`, `^<dir>/`, `..N/` (and dot-member `fn` / `~scope/pkg`) in `zxc show --callers`.
- [x] Format/lint modified `.zx`/`.rx` and `zig ast-check` modified `.zig` (NO `zig build`).

### Track 3 (`MP-2b Format, Lint & Inspect Tests`)

**`--owns`**: `packages/test/`

- [x] Sync `mp1_module_paths_test.zig` & `mp2_local_prefixes_test.zig` (`..1/`/`..2/` kept in `expectAnalyzeOk`, `..3/` in `compileProjectVerified`) and add ZX format tests in `packages/test/tests/formatting/zx/imports/{groups_test.zig,cli_cases.ts,cli_test.ts}` covering top `import prefix` sorting, new ordering groups, and `..1/`/`..2/` -> `../`/`../../` expansion (preserving existing 5040/132 tests).
- [x] Add RX format cases in `packages/test/tests/formatting/rx/cases.ts` for `<Prefix>` hoisting/sorting and `..1/`/`..2/` attribute expansion + idempotency.
- [x] Add `packages/test/tests/semantic_lint/mp2_prefixes_lint_test.ts` registered in `packages/test/build/semantic_lint.zig` covering `prefix-shadow-conflict`, `unused-prefix`, `ambiguous-ancestor-prefix`, expanded-path Barrel 6 checks, `zxc map --deps`, and `zxc show --callers`.
- [x] Run `zig ast-check` and `git diff --check` (NO `zig build`).

## Orchestrator Serial Verification & Closeout Checklist

- [x] Kill all 3 subagents on completion; integrate any glue; run `packages/pkgs` (`ReleaseSmall`), `packages/compiler` tests, `packages/cli` tests, root `./zig-out/bin/zxc` (`ReleaseFast`), and `packages/test` suites (`test-zx-import-order`, `test-rx-formatting`, `test-mp2-prefixes`, `test-mp1-paths`, plus `mp2_prefixes_lint_test.ts`, `barrel_test.ts`, `rx_test.ts`; note pre-existing `cli_help_test.ts` `'zxc test'` README mismatch in `test-semantic-lint`).
- [x] Build monolithic `ReleaseSmall` `w657-stage1` (`-Dgenerated-partitions=0`, `--max-rss-mb 12288`) and run 3x idle `smoke_stage1.py --bin .../w657-stage1/bin/zxc-bootstrap` (`<= 12s`, flat `~253–255 MB`, `ast_check=PASS`).
- [x] Check `docs/behavior_health_diagnosis.md`, update `plan-657.md`, `[x] MP-2` in `todos_self_hosted.md` & `zx_module_path_prefixes_plan.md`, write `wave-657.md`, update `HANDOFF.md` (`Next Queue -> MP-3`), run `audit_wave.py`, `check_repo_rules.py`, `test_repo_rules.py`, `git diff --check`, clean `w657-stage1`, commit & push.
