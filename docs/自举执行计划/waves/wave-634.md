# Wave 634 Summary (`AR-31` Narrow `state/element_storage` `mut` Closure & Promote `w634-stage3`)

**Result**: Replaced the transitive `closure(placeRoot)` in `packages/genz/src/analysis/state/element_storage.zx` with explicit `markIndexedMut` indexing checks and gated scalar-child `use_storage`, stopping non-indexed `u8[][]`/`u32[][]` inside `mut` structs from forcing `allocator.alloc` (`OutOfMemory`) into read-only readers, added 2 end-to-end tests in `mut_lowering_test.zig` (`PROD_ZIG: +0 -0`), verified bit-exact 3-stage self-compile, and promoted `w634-stage3`.

- **Metrics (3-Stage Fixed Point, Smoke, & Tests)**:
    - Bootstrap: `w634-stage1 == w634-stage2 == w634-stage3` bit-exact (`17,435,600 B` / `16.63 MiB`, SHA-256 `9f07bdc50005d96f5c798862fba94a79c6146d42d78d8cf5d4d4ee25d112df0b`; `./zig-out/bin/zxc` `26,742,368 B`).
    - 3x idle `smoke_stage1.py`: `10.72s / 266MB`, `10.72s / 269MB`, `10.75s / 268MB` (`ast_check=PASS`).
    - Tests: `test-mut` (`w634-stage1` + `w634-stage3` w/ 2 new `MVS-6` tests) + `test-bt17` (normal & `ZXC_RT_SCRUB=1 ZXC_RT_GUARD=1`), `test-m2a`, `test-m2b`, `test-simd-semantics`, `test-map-set`, `test-ownership-contracts`, `test-zc-zero-copy`, `test-state`, `test-cz1` all passed (0 failures).
- **Key Changes**:
    - `packages/genz/src/analysis/state/element_storage.zx`: added `markIndexedMut` to track only `List` types traversed through `ExpressionKind.Index` on `MutRef`/`MutWrite`/`MutProject`/`exclusivePlace` chains, dropped transitive `mutable` `closure`, and narrowed `use_storage` to `state_elem || inline_rows`.
    - `packages/test/tests/ownership/mut_lowering_test.zig`: added regression tests covering internal-hidden `u8[][]`/`u32[][]`/`(u8[][]?)[]` read-only frozen structs (no injected `OutOfMemory`, OOB preserved) and real `mut` element indexing into `u8[][]` with bounded allocations.
    - Cleanup & Handoff: pruned stale `w629`–`w633` & `w634-stage{1,2}` verification dirs, pinned `w634-stage3`, preserved Plan 635 pilot archive in scratch.
- **Verification**: `zxc format --check`, `zxc lint`, `zig fmt --check`, `test_repo_rules.py` (`23/23`), `check_repo_rules.py` (`REPO_RULES=PASS`), and `audit_wave.py --diagnosis-gate --unreferenced-bin` (`AUDIT=PASS`, `EFF_RX_ZX: +15`, `PROD_ZIG: +0 -0`) all passed.
