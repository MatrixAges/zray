# Plan 515: `ST-7b` Pure-ZX 64-Byte Compaction SIMD Lexer & SIMD UTF-8 Integration

- **Goal**: Upgrade `packages/compiler/src/zx/frontend/lexer/utf8/validate.zx` to 64-byte SIMD ASCII fast-path + `lookup4` UTF-8 validation, integrate the `ST-7a`-verified 64-byte `@ctz` Compaction SIMD lexer cleanly in pure ZX under `packages/compiler/src/zx/frontend/lexer/compaction/`, wire `scan.zx` to it (deleting `bytes.zx`, `skip.zx`, `publish.zx`, `utf8/step.zx`, `utf8/model.zx`), add `test-compaction-lexer` + `bench-st7-lexer-pilot` (`>= 94.0%` parity vs same-machine `zsimd_lex`), verify `w515-stage1` smoke and compiler tests, check `[x] ST-7`, and push cleanly.
- **Pinned `stage0`**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`12.20 MB`, SHA-256 `a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`).
- **Bootstrap Rule**: Inside `packages/compiler/src/`, use decimal literals only (NO `0x...` hex literals, NO top-level `export const T[]`, NO `*.const.zx`); use only `stage0`-supported `std:simd` primitives (`loadVec16`, `loadVec16Padded`, `tableLookup16`, `shufflePrev16`, `boolMask16`, `boolMaskBulk64`, `Vec.splat`, `.eq`, `.lt`, `.lteq`, `.gt`, `.select`, `.reduceMax`, `.reduceOr`).

## Track & Verification Checklist

- [x] **Track 1 (`packages/compiler/src/zx/frontend/lexer/utf8/**`, `compaction/{classify.zx,scan_string.zx,scan_comment.zx,scan_literal.zx,scan_template.zx}`) — SIMD UTF-8 & Compaction Helpers**:
    - [x] Replace `utf8/validate.zx` with 64-byte SIMD ASCII fast-path + `lookup4` validation; delete `utf8/{step,model}.zx`.
    - [x] Implement `compaction/classify.zx`, `scan_string.zx`, `scan_comment.zx`, `scan_literal.zx`, and `scan_template.zx` (decimal/hex/float numbers, chars `\xHH`, nested `${...}` templates up to `max_nesting_depth`), format & lint clean (`<= 360` lines each).
- [x] **Track 2 (`packages/compiler/src/zx/frontend/lexer/{compaction/{scan_tokens.zx,scan_tail.zx,scan_special.zx,scan_ident_tail.zx},match_keyword.zx,match_keyword_word.zx,generate_keywords.py,scan.zx,bytes.zx,skip.zx,publish.zx}`) — Compaction Main Loop, Inlining & Wiring**:
    - [x] Implement `compaction/scan_tokens.zx` (`Array.withCapacity(length + 1)`, L1 256-byte `action` lookup, 4x `simd.loadVec16` hitting `genz` `unchecked_load16`, 64-byte `@ctz` bit-compaction inner loop, fast keyword & inline compound-operator paths, lazy UTF-8 validation in `scan_tail.zx`, `matchShort` single length guard for auto-inline, and infallible `matchKeywordSpan`), wire `scan.zx`, delete `bytes.zx`, `skip.zx`, `publish.zx`, format & lint clean (`<= 360` lines each).
    - [x] Simplify `packages/std/src/{simd.zig,bytes/reader.zig}` bounds guards (`source.len >= n and off <= source.len - n`) and add `@branchHint`s on hot paths.
- [x] **Track 3 (`packages/test/{build/compaction_lexer.zig,build.zig,tests/lexer/**}`) — Differential Parity & Benchmark**:
    - [x] Register `test-compaction-lexer` and `bench-st7-lexer-pilot` in `packages/test/build/compaction_lexer.zig` and `build.zig`.
    - [x] `tests/lexer/parity_test.zig`: 9/9 differential parity tests passing (keywords, operators, numbers, strings/chars/comments, nested templates, diagnostics + `invalid_utf8` priority, `0..66` alignment shifts, compiler lexer + std ZX corpus).
    - [x] `tests/lexer/bench.zig`: isolated throughput benchmark verifying `zray_lex = 1.661 GB/s` (`best=1.674 GB/s`, `654.84 us`) vs `zsimd_lex = 1.618 GB/s` (`102.67%`, `PARITY_RATIO=1.0267`) and `scalar_lex = 0.758 GB/s` (**`2.19x`**) on 1,087,910 B corpus (`tok=199081, checksum=0xa671c5b0b109d390`).
- [x] **Serial Build, Verification, Stage1 Smoke & Push (`ST-7` Complete)**:
    - [x] Rebuilt `packages/cli` (`ReleaseSafe`), passed `packages/compiler` tests, `test-compaction-lexer`, `test-literals-patterns`, `test-simd-vectors`, `npm run format:zray:check`, `npm run test:rules` (55/55 OK), and `check_repo_rules.py` (`REPO_RULES=PASS`).
    - [x] Built `w515-stage1` (`ReleaseSmall`, `12.51 MB <= 13.00 MB`) and passed isolated `smoke_stage1.py` (`wall=11.43s <= 12.0s`, `max_rss=323MB <= 400 MB`, `STAGE1_SMOKE=PASS`).
    - [x] Passed final isolated `bench-st7-lexer-pilot` (`ReleaseFast -Dcpu=native` built with fresh `w515-stage1`: `zray_lex 1.661 GB/s`, `102.67%` of `zsimd_lex`, `2.19x` over scalar).
    - [x] Cleaned up temporary `w515-stage1`, checked `[x] ST-7` in `todos_self_hosted.md`, wrote `wave-515.md`, updated `HANDOFF.md`, passed `audit_wave.py --diagnosis-gate --check-serve`, commit & push.
