# Plan 590: BT-10 (Field Masks, Polonius Borrow Release, Private Helper Exclusivity, Recursive Aggregate Slot Fix & `zoekt_q8` Target)

## Scope & Goal

Complete `BT-10` in `docs/todos_self_hosted.md` (updating prerequisite note to `DX-32 + DX-33 [x]`) and pass `python3 skills/blood-as-teacher/scripts/run_subsystems.py --group BT-10 --assert-target` (`zoekt_q8 <= 1.06x` Blood, 12/12 parity) without regressing `scripts/smoke_stage1.py` (`<= 12.0s / 1200MB`).

## Concurrent Disjoint Tracks (`invoke_subagent`, `Gemini Hydrogen (High)`, `Workspace="inherit"`)

- [x] **Track 590A (`--owns`: `packages/genz/src/analysis/uniqueness/slots/{facts,layout}.zx`, `packages/genz/src/analysis/uniqueness/return_only_types.zx`, `packages/genz/src/analysis/uniqueness/function/summary/field_masks.zx`)**:
    - Fix forward-referenced / recursive aggregate slot counting and layout resolution in `slots/facts.zx`, `slots/layout.zx`, and `return_only_types.zx` (keeping zero-overhead `!forward` fast path and non-collection cycle safety guard) to resolve `visits.zig:466` `IndexOutOfBounds` when passing imported recursive slices such as `JsonMember[]`.
    - Add pure ZX 64-bit field-level read/write summary helper `uniqueness/function/summary/field_masks.zx`.
- [x] **Track 590B (`--owns`: `packages/genz/src/analysis/uniqueness/sites/{resolve_roles,call_slot_contests,call_slot_held,contested}.zx`, `packages/genz/src/analysis/uniqueness/function/plan/update_flags.zx`, `packages/genz/src/analysis/loop_copy/{classify_expr,inspect_call}.zx`)**:
    - Fix `resolve_roles.zx` / `call_slot_contests.zx` / `call_slot_held.zx` / `contested.zx` so `borrow_only` view calls whose output matrix was omitted still perform symmetric Polonius branch-exclusivity / early-exit release checks.
    - Set `in_place_flag` for unique non-headered `Push`/`Append`/`Concat` in `update_flags.zx` and recognize `in_place_flag` for those dynamic growth ops in `classify_expr.zx` (keeping `AppendAssumeCapacity` strictly on `frontier_flag`).
    - Wire `fieldMasks` and object field-slot resolution into `loop_copy/inspect_call.zx`.
- [x] **Track 590C (`--owns`: `packages/std/src/bytes/index_of_slice.zx`, `skills/blood-as-teacher/subsystems/zray_sub/rows/{zoekt_search,zoekt_unicode}.zx`, `skills/blood-as-teacher/scripts/run_subsystems.py`, `skills/codex-executor/scripts/audit_wave.py`, `scripts/test_repo_rules.py`, `packages/test/tests/ownership/returns_test.zig`)**:
    - Remove redundant `copy(hits0)` in `zoekt_search.zx:scanExact` and `copy(out0)` in `zoekt_unicode.zx:scanUnicodeDoc`.
    - Unroll `findPair` in `packages/std/src/bytes/index_of_slice.zx` with a 64B (4×16B) SIMD loop and `if (haystack.length < 2 || start >= haystack.length - 1) { return null }` guard for static `loadVec16` bounds proof.
    - Tighten `same_dir_consolidation` in `audit_wave.py` (`args.cap + deleted_lines_in_dir`) + unit test in `scripts/test_repo_rules.py`; align `BT-10` group assertions and `emit_zig_modules` scratch refresh in `run_subsystems.py`.
    - Add 4 regression tests in `packages/test/tests/ownership/returns_test.zig` covering `JsonMember[]`, Polonius early-exit release, field-disjoint non-inlined mutation, and cross-private-helper loop passthrough.

## Verification Checklist

- [x] `packages/compiler` `zig build test` + `bootstrap-stage -Doptimize=ReleaseSmall` PASS
- [x] `scripts/smoke_stage1.py` (`wall=11.77s`, `max_rss=427MB`, `bin=14.60MB`) PASS
- [x] `packages/cli` `zig build` + `zig build test` (HTTP 70/70, Stream 50/50, with `-Dzig-archive`) PASS
- [x] `packages/test` `test-ownership-contracts` (165/165), `test-bytes-index` (61/61), `test-m4`, `test-function-updates` (45s), `test-standard-resources` (17m32s) PASS
- [x] `run_subsystems.py --emit-zig zoekt_search` confirms zero `zx.copy` in `scanExact` and unchecked `load16` in `findPair`
- [x] `run_subsystems.py --group BT-10 --assert-target` PASS (`parity_ok=True` 12/12, `zoekt_q8=254.96us` vs Blood `391.61us` = `0.65x`, `zoekt_build` RSS `217.41 MiB`)
- [x] `format:check`, `test:rules` (56/56), `zxc lint`, `check_repo_rules.py`, `audit_wave.py --wave-gate` PASS
