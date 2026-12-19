# Plan 533 — Self-Host Remaining `FS-1` Pure-Value `std` Modules in Pure ZX

- **Gate**: `--wave-gate` (`AUDIT=PASS POW=PASS`, `>= 3,000` raw / `>= 1,500` effective production `.rx`/`.zx` lines, zero padding).
- **Pinned `stage0`**: `.zig-cache/verification-tmp/w532-stage3/bin/zxc-bootstrap` (`12.50 MB`).
- **2-Wave Bootstrap Rule**: Keep legacy `packages/std/src/{float,encoding,integer,string,bytes}.zig` (and `bytes/{fast,find,reader}.zig`) wired in `packages/std/src/root.zig` during this wave; Wave 534 (`--diagnosis-gate`) will promote `w534-stage3` (`stage1 -> stage2 -> stage3`) and physically `git rm` all 5 `.d.zx` and retired `.zig` files.

## Checklist

- [x] **Track 1 (`Float and Integer Std Engineer`)**:
    - [x] Implement pure-ZX `packages/std/src/float_std/` (all 9 functions from `interfaces/float.d.zx`, self-contained IEEE-754 parser with fast path + exact big-decimal slow path, zero import of `std:float`/`std:float/codec`).
    - [x] Update `packages/std/src/float/{eisel_lemire,eisel_lemire_slow,parse_f32,parse_f64}.zx` to use `FS-2a` `.toF64Bits` / `.toF32Bits`.
    - [x] Implement pure-ZX `packages/std/src/integer/` (`Wide64` + all 17 functions from `interfaces/integer.d.zx`, incl. exact `Wyhash` via `mulWide64`).
    - [x] Update `packages/lint/src/semantic/shortcut/narrow_append.zx` so `std:integer` `"kind": "source"` calls still trigger the `C3` semantic lint rule.
- [x] **Track 2 (`Encoding and String Std Engineer`)**:
    - [x] Implement pure-ZX `packages/std/src/encoding_std/` (all 8 functions from `interfaces/encoding.d.zx`, self-contained SIMD Base64/Hex + strict RFC 3629 UTF-8 validator, zero import of `std:encoding`/`std:encoding/codec`/`std:utf`).
    - [x] Update `packages/std/src/encoding/{encode_base64,encode_base64_url,encode_hex,encode_hex_upper}.zx` to use `.unsafeUtf8String` directly.
    - [x] Implement pure-ZX `packages/std/src/string/` (all 14 functions from `interfaces/string.d.zx`).
    - [x] Update `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/imported/enter/enter.zx` to keep `trustValidatedUtf8Slice` restricted to `std/src/` when `std:encoding` is `"kind": "source"`.
- [x] **Track 3 (`Bytes Std Engineer`)**:
    - [x] Implement pure-ZX `packages/std/src/bytes/**/*.zx` (all 38 functions from `interfaces/bytes.d.zx` + internal `wyhash.zx`, SIMD `Vec<u8, 16>` accelerated, exact `Wyhash`, LE/BE/native readers, zero edits to existing `.zig`).
- [x] **Main Integration**:
    - [x] Kill all 3 subagents immediately upon completion.
    - [x] Switch `std:float`, `std:encoding`, `std:integer`, `std:string`, `std:bytes` to `"kind": "source"` in `packages/std/modules.json`.
    - [x] Add all 5 specifiers to `bootstrap_modules` in `packages/compiler/build/standard.zig`.
    - [x] Add all 5 directories to `packages/cli/build/cache_identity.zig`.
- [x] **Serial Verification (`w532-stage3`, `ZXC_RESIDENT_GENERATOR=0`)**:
    - [x] `compiler` (`bootstrap-stage test` `ReleaseSmall`), `pkgs` (`ReleaseSmall`), `cli` (`install test -j1` `ReleaseSafe`).
    - [x] `packages/test` (`ReleaseSmall -j1`): `test-ergonomics`, `test-standard-resources`, `test-standard-runtime`, `test-toolchain test-library-publish`.
    - [x] `unref=0`, `REPO_RULES=PASS`, `format.mjs --check`, `audit_wave.py --base HEAD --wave-gate --check-serve` (`AUDIT=PASS POW=PASS`).
- [x] Update `plan-533.md`, `wave-533.md`, `HANDOFF.md`, `todos_self_hosted.md`, commit & push.

## Disjoint Ownership Table

| Track   | Subagent Role                      | Strictly Owned Paths (`--owns`)                                                                                                                                                                                                                            |
| ------- | ---------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Main    | Main Agent                         | `packages/std/modules.json`, `packages/compiler/build/standard.zig`, `packages/cli/build/cache_identity.zig`, `docs/自举执行计划/**`, `docs/todos_self_hosted.md`                                                                                          |
| Track 1 | `Float and Integer Std Engineer`   | `packages/std/src/float_std/**`, `packages/std/src/float/{eisel_lemire,eisel_lemire_slow,parse_f32,parse_f64}.zx`, `packages/std/src/integer/**`, `packages/lint/src/semantic/shortcut/narrow_append.zx`                                                   |
| Track 2 | `Encoding and String Std Engineer` | `packages/std/src/encoding_std/**`, `packages/std/src/encoding/{encode_base64,encode_base64_url,encode_hex,encode_hex_upper}.zx`, `packages/std/src/string/**`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/imported/enter/enter.zx` |
| Track 3 | `Bytes Std Engineer`               | `packages/std/src/bytes/**/*.zx`                                                                                                                                                                                                                           |
