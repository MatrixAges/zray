# Plan 531 — Retire Zig `std:crypto` & Promote 3-Stage Fixed-Point `w531-stage3`

- **Gate**: `--diagnosis-gate` (`AUDIT=PASS` — pure `stage0` promotion & Zig retirement wave).
- **Previous `stage0`**: `.zig-cache/verification-tmp/w529-stage3/bin/zxc-bootstrap` (`12.48 MB`, SHA-256 `f4729e55493b63a1088e98b888321017925887aef2caa74f885e0572bb15329c`).
- **New `stage0`**: `.zig-cache/verification-tmp/w531-stage3/bin/zxc-bootstrap`.

## Checklist

- [x] Snapshot `w531-stage1` using `w529-stage3` (`ReleaseSmall`), record size & SHA-256.
- [x] Physically delete `packages/std/interfaces/crypto.d.zx` and `packages/std/src/crypto/{aead,compare,hash,kdf,scrypt}.zig` (keep `blake3.zig`, `random.zig`, `sha256.zig`, `root.zig`).
- [x] Trim `packages/std/src/crypto/root.zig` to only `blake3`, `randomBytes`, `randomUuidV4`.
- [x] Remove `pub const @"std:crypto" = main.native.@"std:crypto";` from `packages/compiler/build/standard_types.zig`.
- [x] Route `packages/test/tests/standard/resources/allocation_test.zig` `.sha256`/`.sha512` to `crypto_zx`.
- [x] Build `w531-stage2` from `w531-stage1` and `w531-stage3` from `w531-stage2`; verify `stage2 == stage3` SHA-256 bit-exact fixed point, size `<= 13.00 MB`, and Mach-O section sizes.
- [x] Clean up `w531-stage1` and `w531-stage2`.
- [x] Run 3-run isolated smoke on `w531-stage3` (`<= 12.00s / <= 1200MB / <= 13.00MB`).
- [x] Full verification with `w531-stage3`: `compiler` (`bootstrap-stage test` `ReleaseSmall`), `pkgs` (`ReleaseSmall`), `cli` (`install test -j1` `ReleaseSafe`; added `pub const simd = shared.simd;` to `packages/cli/build/standard.zig`), `test-standard-resources -j1`, `test-standard-runtime -j1`, `test-toolchain test-library-publish -j1`, `unref=0`, `REPO_RULES=PASS`, `format.mjs --check`.
- [x] Update `.zig-cache/.cleanup-keep` (replace `w529-stage3` with `w531-stage3`) and delete `w529-stage3`.
- [x] Update `wave-531.md`, `HANDOFF.md`, `todos_self_hosted.md`, run `--diagnosis-gate` audit, commit & push.
