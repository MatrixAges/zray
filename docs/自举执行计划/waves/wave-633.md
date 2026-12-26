# Wave 633 Summary (`AR-31` Fix 3 `genz` `mut` Codegen Bugs & Promote `stage0`)

**Result**: Fixed 3 general `genz` codegen issues exposed when mutating multi-slice / `u8[][]` / wide (`>7`-field) structs via `mut` parameters (`entry/inlined.zx`, `state/element_storage.zx`, `state/grown_table.zx`, `state/duplicates.zx`, `tasks/parallel/execute/mutation/dispatch.zx`) plus 3 end-to-end tests in `mut_lowering_test.zig` (`PROD_ZIG: +0 -0`), reaching bit-exact 3-stage self-compile and promoting `w633-stage3`.

- **Metrics (3-Stage Fixed Point, Smoke, & Tests)**:
    - Bootstrap: `w633-stage2 == w633-stage3` bit-exact (`17,435,600 B` / `16.63 MiB`, SHA-256 `0b9dc6f90a28a524b1e4464cd6c84f04a5ac4fd58196aab62f39469c4b99ed2e`).
    - 3x idle `smoke_stage1.py`: `10.74s / 268MB`, `10.71s / 267MB`, `10.75s / 269MB` (`ast_check=PASS`).
    - Tests: 10 suites (`test-mut` `10/10`, `test-bt17` `16/16` normal + `ZXC_RT_SCRUB=1 ZXC_RT_GUARD=1`, `test-m2a`, `test-m2b`, `test-simd-semantics`, `test-map-set`, `test-ownership-contracts`, `test-zc-zero-copy`, `test-state`, `test-cz1`) passed (`116/116` steps, `482/482` tests).
- **Key Fixes**:
    - `entry/inlined.zx`: excluded `MutRef`/`MutWrite`/`MutProject` from forced inline promotion to prevent nested `pushExclusive` inline chains overflowing Zig's 1,000 comptime branch limit.
    - `state/element_storage.zx`: restricted nested `Kind.List` promotion in `nested_list`/`mutable_child` to `internal_hidden` while keeping `Kind.Object`/`Kind.Tuple` elements eligible, stopping `u8[][]` mutation from injecting `OutOfMemory` into read-only readers.
    - `state/grown_table.zx` & `state/duplicates.zx`: added `mut_only?: bool` scanning so wide `mut`-owned structs (`>7` fields) stay unboxed (`val_*`).
    - `mutation/dispatch.zx`: converted `MutWrite` RHS via `StateValueMode.Layout` when writing to `!selected` / non-`state_elements` targets.
- **Verification & Handoff**: `zxc format --check`, `zxc lint`, `zig fmt --check`, `test_repo_rules.py`, `check_repo_rules.py`, and `audit_wave.py --diagnosis-gate` (`AUDIT=PASS`) all passed; archived Plan 634 pilot in conversation scratch ready to apply onto `w633-stage3`.
