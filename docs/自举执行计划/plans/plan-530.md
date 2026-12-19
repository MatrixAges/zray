# Plan 530 — Pure-ZX `std:math` & Pure-ZX `std:crypto`

- **Gate**: `--wave-gate` (`AUDIT=PASS POW=PASS`, `>= 3,000` raw / `>= 1,500` effective production `.rx`/`.zx` lines, zero padding/wrappers).
- **Pinned `stage0`**: `.zig-cache/verification-tmp/w529-stage3/bin/zxc-bootstrap` (`12.48 MB`, SHA-256 `f4729e55493b63a1088e98b888321017925887aef2caa74f885e0572bb15329c`).
- **Bootstrap transition**:
    - `std:math` has 0 bootstrap imports: switch to `kind: "source"` and retire `packages/std/src/math.zig` + `packages/std/interfaces/math.d.zx` + `packages/std/src/root.zig` `math` export immediately.
    - `std:crypto` has ~25 bootstrap callers (`sha256`/`sha256Parts`): implement pure-ZX `packages/std/src/crypto/**`, switch `std:crypto` to `kind: "source"`, add `"std:crypto"` to `bootstrap_modules`, and retain existing `packages/std/src/crypto/*.zig` + `crypto.d.zx` + `root.zig`/`standard_types.zig`/`cli/build/standard.zig` entries until next `stage0` promotion.
    - Leave `std:crypto/blake3` untouched (Effect Module `export declare capability Blake3`).

## Checklist

- [x] **Track 1 (`std:math` pure ZX)**: Implement all 12 IEEE-754 `f64` functions (`sqrt`, `abs`, `floor`, `ceil`, `round`, `min`, `max`, `ln`, `exp`, `pow`, `sin`, `cos`) under `packages/std/src/math/` using `std:float.bits`/`fromBits` and FDLIBM/musl algorithms, zero `throws`, lint + `zxc build --mode lib` clean.
- [x] **Track 2 (`std:crypto/{hash,compare,kdf,scrypt}` pure ZX)**: Implement stack-based SHA-256/SHA-512, `timingSafeEqual`, HMAC-SHA256/SHA512, zero-alloc `verifyHmacSha256`/`verifyHmacSha512`, HKDF-SHA256/SHA512, PBKDF2-SHA256/SHA512, and RFC 7914 `scrypt` (`ScryptOptions`) with exact error tags & validation, lint + `zxc build --mode lib` clean.
- [x] **Track 3 (`std:crypto/aead` pure ZX)**: Implement AES-128-GCM, AES-256-GCM (NIST SP 800-38D), and ChaCha20-Poly1305 (RFC 8439) with exact length/key/nonce/tag validation, constant-time tag verification, and OOM cleanup, lint + `zxc build --mode lib` clean.
- [x] **Main integration**:
    - [x] Create `packages/std/src/crypto/index.zx` and verify `zxc format --write`, `zxc lint`, and `zxc build --mode lib`.
    - [x] Switch `std:math` and `std:crypto` to `kind: "source"` in `packages/std/modules.json`.
    - [x] Add `"std:crypto"` to `bootstrap_modules` in `packages/compiler/build/standard.zig`.
    - [x] Remove `math` from `packages/std/src/root.zig` and `git rm packages/std/src/math.zig packages/std/interfaces/math.d.zx`.
    - [x] Update `packages/cli/build/cache_identity.zig` if `std/src/path` is listed there.
    - [x] Wire `math_zx_impl.zig` + `math_test.zig` (keep existing assertions + IEEE-754 edge cases) and `crypto_zx_impl.zig` + `crypto_test.zig` (keep existing assertions + `sha512`/`timingSafeEqual`/`verifyHmac*`/`scrypt`).
- [x] **Verification**:
    - [x] Serial rebuild/test: `compiler` (`bootstrap-stage test`), `pkgs`, `cli`.
    - [x] `packages/test`: `test-standard-resources -j1`, `test-standard-runtime -j1`, `test-toolchain test-library-publish test-ergonomics -j1`.
    - [x] Workspace `unref == 0`, `check_repo_rules.py`, `format.mjs --check`, 15s cooldown + isolated `smoke_stage1.py`.
    - [x] `audit_wave.py --base HEAD --wave-gate --check-serve --unreferenced-bin "$STAGE0"` (`AUDIT=PASS POW=PASS`).
    - [x] Update `wave-530.md`, `HANDOFF.md`, `todos_self_hosted.md` (`math` note), commit & push.

## Disjoint Ownership Table

| Track   | Subagent Role                                 | Strictly Owned Paths (`--owns`)                                                                                                                                                                                                                                                          |
| ------- | --------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Track 1 | `Std Math Pure-ZX Engineer`                   | `packages/std/src/math/` (new `.zx` / `*.const.zx` only)                                                                                                                                                                                                                                 |
| Track 2 | `Std Crypto Hash/KDF/Scrypt Pure-ZX Engineer` | `packages/std/src/crypto/hash/`, `packages/std/src/crypto/compare/`, `packages/std/src/crypto/kdf/`, `packages/std/src/crypto/scrypt/` (new `.zx` / `*.const.zx` only)                                                                                                                   |
| Track 3 | `Std Crypto AEAD Pure-ZX Engineer`            | `packages/std/src/crypto/aead/` (new `.zx` / `*.const.zx` only)                                                                                                                                                                                                                          |
| Main    | Main Agent                                    | `packages/std/src/crypto/index.zx`, `packages/std/modules.json`, `packages/std/src/root.zig`, `packages/std/src/math.zig` (rm), `packages/std/interfaces/math.d.zx` (rm), `packages/compiler/build/standard.zig`, `packages/cli/build/cache_identity.zig`, `packages/test/**`, `docs/**` |
