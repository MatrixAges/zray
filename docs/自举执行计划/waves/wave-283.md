# Wave 283: `std:bytes` `readU16`/Native Readers + G1 `.splice(i, 1, [v])[0]` → `.with(i, v)` Cleanup

- **Date**: 2026-12-11
- **Promoted Stage0 Generator Used**: `.zig-cache/verification-tmp/w280-stage3/bin/zxc-bootstrap` (`11.27 MB`, SHA-256 `6dd435e5ef7978935ad69254d3daa2562dcfae15aa357d9a90be90b363f7287a`)
- **Wave Type**: Low-hanging cleanup Wave 1A (`docs/zx_low_hanging_cleanup_plan.md` G1 + G2-std; `SEED_NET=0`, `std_opaque=0`)

## 1. Track G2-std — `std:bytes` `readU16*` & Native-Endian Readers

- **`packages/std/src/bytes/reader.zig` & `packages/std/src/bytes.zig`**: Generalized `readScalar` helper and added pure value readers `readU16(source, offset, little_endian)`, `readU16Le(source, offset)`, `readU16Native(source, offset)`, `readU32Native(source, offset)`, and `readU64Native(source, offset)` using comptime `@import("builtin").target.cpu.arch.endian()`, preserving `error.IndexOutOfBounds` bounds semantics.
- **`packages/std/interfaces/bytes.d.zx`**: Declared all 5 new `concurrent` pure value functions (`readU16`, `readU16Le`, `readU16Native`, `readU32Native`, `readU64Native`).
- **Bootstrap deferral note**: `packages/compiler/build/standard.zig` embeds `bytes.d.zx` into `catalog.zig` at `zxc-bootstrap` build time, so migrating the 6 self-hosted callers (`core/src/column_view/{u16,u32,u64,list/u32}.zx`, `core/src/constant/payload_word.zx`, `genz/src/ast/rows/read_position.zx`) to `readU*Native` awaits the next merged `stage0` promotion.
- **Unit tests**: Added runtime endianness & bounds tests in [packages/test/tests/standard/resources/bytes_test.zig](../../../packages/test/tests/standard/resources/bytes_test.zig) (`zig test` `5/5` passed).

## 2. Track G1 — Single-Element `.splice(i, 1, [v])[0]` → `.with(i, v)`

- Rewrote **`88`** exact single-element `.splice(idx, 1, [val])[0]` sites across **`57`** `.zx` files (`cli` `1`/`1`, `compiler` `51`/`79`, `genz` `4`/`7`, `pkgs` `1`/`1`) to `.with(idx, val)`, preserving all **`41`** multi-element, deletion, insertion-only, or `[1]` splice expressions (`--verify-only` `0` remaining).
- **Latent aliasing bug exposed & fixed in `packages/compiler/src/rx/syntax/document/links.zx`**:
    - Switching `links.zx` to `.with()` exposed a pre-existing loop-state cross-field alias (`loop({ row: 0, first: zeros, next: zeros }, ...)`) during `compiler` `style: E5 handles RX attributes`: in-place `.with()` mutated the shared `zeros` backing array across `state.first` and `state.next`, which `[ownership-audit]` (`total=0`) did not catch.
    - Decoupled via `first: copy(zeros),` (keeping `next: zeros`) alongside `.with()`, restoring full formatting parity (`387/387` compiler tests passing). Queued the compiler loop-state cross-field alias check as a separate follow-up in `HANDOFF.md`.

## 3. Build, Smoke & Regression Verification

- **`w283-stage1` Build & Smoke (`-Dstage0=w280-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - `scripts/smoke_stage1.py`: **`wall=10.53s, max_rss=253MB, bin=11.25MB` (`STAGE1_SMOKE=PASS`)**.
    - `ZXC_CHECK_OWNERSHIP=1` (`w283-stage1`): **`[ownership-audit] total=0`** across `main`, `execution`, `io`, and `host`.
- **Regression Matrix & Formatting Check**:
    - `zig test packages/test/tests/standard/resources/bytes_test.zig`: **`All 5 tests passed.`**
    - `packages/test` (`test-ownership-contracts`, `test-collections-find-append`, `test-rx-inference`, `test-module-graphs`): **`exit 0`**.
    - `packages/compiler` (`test-rx`, `test` — all `387/387` incl. `E5 handles RX attributes`): **`exit 0`**.
    - `packages/cli` (`build`, `test`, `test-stores`) & `packages/pkgs` (`zig build`): **`exit 0`**.
    - `zxc fmt --check` across all `58` modified `.zx` files: **`0` errors**.
- Ticked `[x]` on `.with(i, v)` single-element cleanup in [docs/todos_self_hosted.md](../../todos_self_hosted.md).
