# Plan 532 — `FS-2` Master Plan + `FS-2a` Value-Level Primitives + `w532-stage3` Promotion

- **Gate**: `--diagnosis-gate` (`AUDIT=PASS` — formal language-feature wave + 3-stage fixed-point `stage0` promotion).
- **Previous `stage0`**: `.zig-cache/verification-tmp/w531-stage3/bin/zxc-bootstrap` (`12.50 MB`).
- **New `stage0`**: `.zig-cache/verification-tmp/w532-stage3/bin/zxc-bootstrap`.

## Checklist

- [x] **Main (Step 2)**: Add `IntBitsToFloat` (42), `BytesToString` (43) to `UnaryOperator` and `SameStorage` (30) to `BinaryOperator` in `packages/core/` (`function_descriptors.d.zx`, `expression_table/model.zig`, `encode`/`decode`), format & lint.
- [x] **Track 1 (`FS-2` Plan + Compiler Semantics)**:
    - [x] Write `docs/zx_fs2_system_cabi_plan.md` covering `FS-2a..2d`.
    - [x] Update `docs/todos_self_hosted.md` `FS-2` section (link plan, decouple prereq to `S2/S3 + SJ-1..3 [x]`, split `FS-2a..2d`, no wave numbers).
    - [x] Implement `FS-2a` frontend/semantic/IR validation (`u32.toF32Bits`, `u64.toF64Bits`, `std/src/`-restricted `u8[].unsafeUtf8String`, `string`/`u8[]` `.sameStorage(b)`) in `packages/compiler/src/`.
- [x] **Track 2 (`genz` Lowering + Tests)**:
    - [x] Implement structured `genz` lowering (zero `RawCode`) for `IntBitsToFloat`, `BytesToString` (incl. `static_length.zx` and growth-wrapped `zx.Slice(u8)`), and `SameStorage` (`Mode.SameStorage`, `same_storage.zx`).
    - [x] Add positive & negative tests in `packages/test/tests/ergonomics/builtin_properties_test.zig`.
- [x] Kill both subagents; build & test `compiler` (`bootstrap-stage test` `ReleaseSmall`) and `test-ergonomics -j1` with `w531-stage3`.
- [x] Promote bit-exact 3-stage fixed point `w532-stage2 == w532-stage3` (`<= 13.00 MB`), clean intermediate stages, 15s cooldown + 3-run isolated smoke (`<= 12.00s / <= 1200MB / <= 13.00MB`).
- [x] Full verification with `w532-stage3`: `compiler`, `pkgs`, `cli` (`ReleaseSafe -j1`), `test-ergonomics`, `test-standard-resources`, `test-standard-runtime`, `test-toolchain test-library-publish`, `unref=0`, `REPO_RULES=PASS`, `format.mjs --check`.
- [x] Update `.zig-cache/.cleanup-keep` (replace `w531-stage3` with `w532-stage3`), write `wave-532.md`, update `HANDOFF.md` & `todos_self_hosted.md`, run `--diagnosis-gate` audit, commit & push.

## Disjoint Ownership Table

| Track   | Subagent Role                                | Strictly Owned Paths (`--owns`)                                                                                                                         |
| ------- | -------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Main    | Main Agent                                   | `packages/core/interfaces/memory/function_descriptors.d.zx`, `packages/core/src/expression_table/{model.zig,encode/*,decode/*}`, `docs/自举执行计划/**` |
| Track 1 | `FS-2 Design and Compiler Semantic Engineer` | `docs/zx_fs2_system_cabi_plan.md`, `docs/todos_self_hosted.md` (`FS-2` section), `packages/compiler/src/**`                                             |
| Track 2 | `Genz Lowering and Tests Engineer`           | `packages/genz/src/**`, `packages/test/tests/ergonomics/builtin_properties_test.zig`                                                                    |
