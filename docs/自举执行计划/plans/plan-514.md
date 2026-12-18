# Plan 514: `ST-7a` Standalone Pure-Zig Compaction SIMD Lexer Pilot & Benchmark (`zsimd`)

- **Goal**: Implement a standalone pure-Zig 64-byte `@ctz` Compaction SIMD ZX lexer (`lexSimdInto` / `lexSimd`) alongside a scalar reference ZX lexer (`lexScalarInto` / `lexScalar`) in `skills/simd-toolchain-benchmark/zsimd/src/lexer.zig`, prove 100% token/comment/diagnostic parity across unit tests, 64B alignment shifts, and real repo `.zx` corpus files, verify NEON assembly, and benchmark `zsimd_lex` vs `scalar_lex` (`>= 1.8x` speedup) on a ~1 MB real ZX corpus before Phase B (`ST-7b`) integration into `packages/compiler`.
- **Compaction Optimization Architecture**:
    - `lexScalarInto` / `lexSimdInto` reuse caller-owned `ArrayList(Token)` and `ArrayList(Span)` buffers (with `lexScalar`/`lexSimd` as thin slice-owning wrappers).
    - Outer 64-byte loop ensures 64 tokens once per chunk (`appendAssumeCapacity`), performs fused single-pass `blk.isAscii()` check on already-loaded registers (deferring full UTF-8 validation to `saw_non_ascii`), and runs a tight `while (active != 0)` `@ctz(active)` bit-compaction inner loop with L1 256-byte dispatch table and out-of-line cold helpers.
- **Guardrails**: Zero inline `test` blocks in `src/*.zig`; zero artifacts inside `skills/` (`--cache-dir ../../../tmp/simd-toolchain-lab/zig-cache*`, `--prefix ../../../tmp/simd-toolchain-lab/zig-out*`).

## Track & Verification Checklist

- [x] **Track 1 (`skills/simd-toolchain-benchmark/zsimd/src/{lexer.zig,root.zig}`) — 64B `@ctz` Compaction SIMD & Buffer-Reusing API**:
    - [x] Implemented `lexScalarInto` / `lexSimdInto` (`!Diagnostic`) and thin slice-returning `lexScalar` / `lexSimd` wrappers, matching all 54 ZX `Keyword`s (SWAR `u64`), 43 `Symbol`s, numbers/hex/separators, strings/chars, comments, nested `${...}` templates, `line_break`, and diagnostic priorities.
    - [x] Rewrote `lexSimdInto` with once-per-chunk `ensureUnusedCapacity(allocator, 64)`, fused `blk.isAscii()` pass (lazy `UtfSimd.validateUtf8` on `saw_non_ascii` & before error returns), `while (active != 0)` `@ctz(active)` inner compaction loop, L1 `byte_action[256]` + `single_symbol[256]`, fast integer scan, and `@call(.never_inline, ...)` cold helpers.
    - [x] Exported `pub const lexer = @import("lexer.zig");` in `root.zig`.
- [x] **Track 2 (`skills/simd-toolchain-benchmark/zsimd/{build.zig,tests/lexer_test.zig,bench/main.zig}`) — Differential Tests & 1 MB Benchmark**:
    - [x] `build.zig`: added `-Dzx-corpus-dir` option and registered `tests/lexer_test.zig`.
    - [x] `tests/lexer_test.zig`: unit tests across keywords, contextual words, operators, numbers, strings/chars, comments, nested templates, negative diagnostics, `0..66` alignment shifts, and recursive repo `.zx` corpus differential checks.
    - [x] `bench/main.zig`: added `--zx-corpus` flag and `zsimd_lex` / `scalar_lex` `compaction_zx_1mb` benchmark rows reusing pre-allocated buffers after upfront parity check.
- [x] **Differential Verification, Assembly Audit & Isolated Benchmark**:
    - [x] Passed `zsimd` Debug tests (`-Dzx-corpus-dir=../../../packages/std/src`) and `ReleaseFast` tests (`-Dzx-corpus-dir=../../../packages/compiler/src` + `-Doracle-dir=.../oracle`), 100% parity across all real `.zx` files in both packages.
    - [x] Built native `ReleaseFast -Dcpu=native`, `x86_64-linux-gnu` baseline, and `x86_64_v3` AVX2 cross-compile targets (`exit 0`).
    - [x] Audited `_lexer.lexSimdInto` ARM64 NEON assembly via `xcrun objdump -d`: compact `6,708 B` (`1,683` asm lines, single classification block with `9` `movi.16b` loads, `umaxv.16b`/`cmeq.16b`/`cmhi.16b`/`addp`/`rbit`/`clz`).
    - [x] Isolated `zsimd_bench` on `1,081,844 B` (`186,991` tokens): `zsimd_lex` **`1.701 GB/s`** (`636.14 us`) vs `scalar_lex` **`0.799 GB/s`** (`1354.07 us`) = **`2.13x`** speedup; Batch 1 `run_bench.py --only-group float --assert-no-regression` exited `0` (`PASS`).
- [x] **Docs Update, Audit, Commit & Push (`ST-7a`)**:
    - [x] Updated `plan-514.md`, kept `[ ] ST-7` unchecked until `ST-7b`, wrote `wave-514.md`, updated `HANDOFF.md`.
    - [x] Ready for repo rules, audit gate, commit & push.
