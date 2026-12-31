# Plan 596: AR-16 + BT-12 Zero-SMT Deterministic Bounds/Overflow Proof Kernel, Replay Verifier, and Dual-Backend Differential Hook

## Goal

Implement `AR-16` (symbol-indexed bounds facts, budgeted unsigned interval/bitmask propagation, loop induction & length-invariant derivation) and `BT-12` (`Mode.Infer` / `Mode.Check` + zero-search/zero-alloc `bounds/witness.zx` replay verifier + `ZXC_BACKEND_DIFF=1` dual-backend differential verification hook).

- `BT-12` benchmarks: `run_bench.py --group BT-12 --assert-target` & `run_subsystems.py --group BT-12 --assert-target`. Only tick `[x] BT-12` in `docs/todos_self_hosted.md` if BOTH pass; always record exact metrics cleanly.

## Step 0: Probe, Policy Update, & Plan

- [x] Probe `--backend self-hosted` on `aarch64-macos` (`zxc build --backend self-hosted` hits `8 GB` OOM guard on `aarch64-macos`, confirming Track B should follow `start.zx` (`host_arch == "x86_64" && host_linker` or explicit `ZXC_BACKEND_DIFF_ALT`) and compare `llvm` vs alternate optimize channel on unsupported `self-hosted` hosts while keeping `-fno-llvm` ready for `x86_64`/`CB-3`).
- [x] Remove obsolete default 50-line single-file `.zig` cap in `AGENTS.md`, `audit_wave.py` (`default --cap 0`), and `scripts/test_repo_rules.py`, and close `[x] DX-41` in `docs/todos_self_hosted.md` per user directive (keeping `.zx` 360-line limit and all architectural anti-regression gates intact).

## Tracks (Strictly Disjoint `--owns`)

### Track A (`OWNS: packages/genz/src/analysis/bounds/`)

- [x] Extend `model.zx` (`FactKind.SameLength`, `FactKind.LengthEqVar`) and add `fact_index.zx` (`O(1)` push / `O(popped)` checkpoint restore symbol-indexed lookup, `AR-16`).
- [x] Resolve `Reference` aliases and unary `!` in `extract.zx` / `extract_cmp.zx`; fix `sameExpr` literal + `ExpressionKind.Length` matching and add conditional arm fact push/pop in `upper_bound.zx`.
- [x] Add `alias_facts.zx`, `loop_field_bound.zx`, `loop_scalar_bound.zx`, `loop_return.zx`, `destructure_facts.zx`, `entry_facts.zx`, `entry_measure.zx`, and upgrade `captures.zx` / `array_facts.zx` / `check*.zx` / `prove*.zx` for `min(a,b)`, `Array.filled(n, v)`, `copy(...)`, loop-invariant length, masked/decreasing loop scalars, returned loops/objects, dynamic `%` remainder bounds, destructured binds, and sound internal-callee entry intersection.
- [x] Add `witness_model.zx` & `witness*.zx` (`Mode.Infer` / `Mode.Check`, independent zero-search/zero-recursion/zero-alloc replay verifier, fail-closed verification in `prove_access.zx`).

### Track B (`OWNS: packages/cli/src/cli/build/diff/, packages/cli/src/cli/build/native.zig`)

- [x] Implement `ZXC_BACKEND_DIFF=1` (with `ZXC_BACKEND_DIFF_RUN=1` & `ZXC_BACKEND_DIFF_ALT` support, zero overhead when unset, host-safe channel selection, `native.zig` `+9L`).

### Track C (`OWNS: packages/test/tests/bounds/, packages/test/build.zig`)

- [x] Add `test-bounds-proof` (`bounds_elimination_test.zig`, `bounds_soundness_test.zig`, `backend_diff_test.ts`) covering BVR/`compress` patterns, negative soundness, and `ZXC_BACKEND_DIFF=1` E2E.

## Caller Integration & Verification

- [x] Wire `functions` / `entry_expressions` / `entry_control` / `function_index` / `internal_functions` (including `exported` & `c_exports` exclusion) identically across `facts/internal.zx`, `facts/collect.rx`, `facts/sources/collect.zx`, `functions/body/execute/lower_with_plan.rx`, `functions/errors/query.zx`, and fix `ListUpdate` error parity in `core/src/error_effects/expression/collection_bits.zx`.
- [x] Build & test `packages/compiler` + `packages/cli` + `packages/test` (`test-bounds-proof`, `test-midend-opt`, `test-ownership-contracts`, `test-collections-find-append`, `test-std-bundle`, `test-dx46`, `289/289` passing) + `backend_diff_test.ts` (`2/2`).
- [x] Inspect emitted Zig `IndexOutOfBounds` counts across `BT-12` workloads and `gzip_bench.zig`, fix `gen_json.zx` public `std:encoding` API, run isolated `run_bench.py --group BT-12` + `run_subsystems.py --group BT-12` (ticking `[x] AR-16` and keeping `[ ] BT-12` unticked until downstream `BT-*` items close shared multi-factor rows), and run 3x isolated `smoke_stage1.py` (`11.35–11.50s / 518–529MB`).
- [x] Run `node scripts/format.mjs`, scoped `zxc format --write` / `zxc lint`, `npm run format:check`, `npm run test:rules` (`56/56`), `check_repo_rules.py`, and `audit_wave.py --wave-gate --check-serve`.
