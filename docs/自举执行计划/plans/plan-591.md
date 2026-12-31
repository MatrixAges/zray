# Plan 591: Complete DX-38 (Spread Deadness, `test_doubles/fs` `require_dir` & `copy` Cleanup, State Diagnostic)

## Scope & Goal

Complete `DX-38` in `docs/todos_self_hosted.md` (`--diagnosis-gate`, zero new public syntax, no `stage0` rebuild required) by eliminating spread-only `Object.evaluation` false `SubsequentRef` positives while restoring whole-struct escape detection, replacing mutating `ensureDirs(..., false)` checks in `std:test/fs` with pure read-only `require_dir.zx`, removing all 20 redundant `copy(...)` calls across `test_doubles/fs` (16) and `test/src/verify` (4), and enriching the `DX-38(3)` stateful helper boundary diagnostic while preserving `enter.zx:55-75` semantics.

## Concurrent Disjoint Tracks (`invoke_subagent`, `Gemini Hydrogen (High)`, `Workspace="inherit"`)

- [x] **Track 591A (`--owns`: `packages/genz/src/analysis/loop_copy/find_subsequent_ref.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/imported/enter/enter.zx`)**:
    - Mask spread-only `ExpressionKind.Object` `evaluation` entries (not in the field value range) in `find_subsequent_ref.zx` when `in.root_field.is_not_null`, and remove the `in.expressions.lhs[s.idx] != in.related[0]` workaround so real whole-struct escapes (`return { orig: box, next }`) are reported as `SubsequentRef` while aliased spreads `{ ...r, field: next }` stay copy-free.
    - Preserve `enter.zx:55-75` `__zx_eff_defer`/`__zx_listener_` checks untouched and enrich only the capability diagnostic message with a pure-helper + `useState(state)` example.
- [x] **Track 591B (`--owns`: `packages/std/src/test_doubles/fs/{require_dir,children,rename_path,ensure_dirs,remove,move}.zx`)**:
    - Add pure read-only `require_dir.zx` (internal helper, not exported from `index.zx`) and use it in `children.zx`, `rename_path.zx`, and `ensure_dirs.zx` (when `!recursive`).
    - Remove all 16 redundant `copy(...)` calls across `ensure_dirs.zx` (3), `remove.zx` (6), and `move.zx` (7), using loop state `s.*` and `Map.delete`'s `[map, removed]` tuple in `move.zx` so reads never overlap mutations.
- [x] **Track 591C (`--owns`: `packages/test/src/verify/fsm/hit.zx`, `packages/test/src/verify/fsm/record_mutation.zx`, `packages/test/src/verify/suites/{fsm_suite,fsm_gateway,fsm_state_tx}.zx`, `packages/test/tests/ownership/returns_test.zig`, `packages/test/tests/ergonomics/dx123_diagnostics_test.zig`)**:
    - Remove 4 redundant `copy(...)` calls in `verify/{fsm/hit,fsm/record_mutation,suites/fsm_suite}.zx` and pass independent `createReach(tags)` trackers to `normal` and `mutant` in `fsm_gateway.zx` / `fsm_state_tx.zx` so `hit.zx` updates `seen` in place without sharing between runs.
    - Add `DX-38` regression tests in `returns_test.zig` (aliased spread passes with 0 conflicts; whole-struct escape fails with `Reason.subsequent_ref`) and in `dx123_diagnostics_test.zig` (`DX-38(3)` CLI RX+ZX check for the enriched `.capability` message).

## Verification Checklist

- [x] `packages/compiler` `zig build test` + `bootstrap-stage -Doptimize=ReleaseSmall` PASS (`1m57s`)
- [x] `scripts/smoke_stage1.py` (`wall=11.72s`, `max_rss=426MB`, `bin=14.60MB`) PASS
- [x] `packages/cli` `zig build` + `zig build test` (with `-Dzig-archive`) PASS (`51s`)
- [x] `packages/test` `test-ownership-contracts` (166/166), `test-dx123` (25/25), `test-m4` (with `-Dzig-archive`) PASS
- [x] `packages/test` `test-standard-test-doubles` (9/9), `test-standard-bt8-security` (4/4), `test-verify` (8/8), `test-library-rx-boundary` (8/8) (with `-Dzig-archive`) PASS
- [x] `packages/test` `test-function-updates -j2` isolated (with `-Dzig-archive`) PASS (`44s`)
- [x] `npm run format:check`, `npm run test:rules` (56/56), `zxc lint`, `check_repo_rules.py --check-serve`, `audit_wave.py --diagnosis-gate --check-serve` PASS
