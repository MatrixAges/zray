---
name: simd-toolchain-benchmark
description: Pure-Zig compiler & stdlib SIMD toolchain (UTF-8/UTF-16/UTF-32/Base64/Hex, StringZilla byte primitives, rapidhash + SWAR keywords, fast_float + Dragonbox, Xoshiro256++ 4x/8x, runtime CPU feature detection/FMV) with C++ oracle conformance and throughput benchmarks.
---

# `simd-toolchain-benchmark`

Standalone pure-Zig `0.17.1` reference library (`zsimd`) and C++ oracle/benchmark suite verifying Batch 1 of `zray`'s compiler & standard library SIMD toolchain against upstream C/C++ libraries (`simdutf`, `StringZilla`, `rapidhash`, `fast_float`, `dragonbox`) and Zig stdlib baselines.

## Directory Layout

- `zsimd/`: Standalone pure-Zig library (`src/`), 6 test suites (`tests/`), and benchmark harness (`bench/main.zig`).
    - `src/utf.zig`: 64-byte SIMD `validateAscii`, `validateUtf8` (lookup4), SIMD byte/code-unit counting, ASCII/CJK BMP fast paths for UTF-8 <-> UTF-16LE <-> UTF-32, BOM detection.
    - `src/encoding.zig`: SIMD Base64 standard & URL-safe encode/decode + SIMD Hex encode/decode with strict padding and full-position error checks.
    - `src/bytes.zig`: `ByteSet` 256-byte exact two-`tbl16` matcher, SIMD `countScalar`, `buildLineOffsets` (compiler `LineMap` acceleration), `indexOfScalar`, bounded-64 two-byte rare-pair substring `indexOf`, ASCII case conversion.
    - `src/hash.zig`: Zero-C-dependency pure-Zig `rapidhash` V3 (`rapidhash`, `rapidhashMicro`, `rapidhashNano`).
    - `src/keywords.zig`: SWAR `u64` jump-table matcher for `zray` keywords (`matchKeywordSwar` / `matchKeywordFast8`) vs `std.StaticStringMap` baseline.
    - `src/float_parse.zig` & `src/dragonbox.zig`: Fast SWAR 8-digit Eisel-Lemire `f64`/`f32` parser and exact Dragonbox shortest round-trip serializer.
    - `src/prng.zig`: Multi-lane vectorized `Xoshiro256PlusPlus4` / `Xoshiro256PlusPlus8` PRNGs.
    - `src/cpu.zig`: Cross-platform runtime CPU feature probing (macOS `sysctlbyname`, Linux HWCAP, x86_64 CPUID/XGETBV) & once-per-process `Dispatcher` (FMV).
- `cpp_bench/bench.cpp`: C++20 oracle generator & side-by-side upstream benchmark driver.
- `scripts/run_bench.py`: Automated runner placing all upstream clones, `.o` artifacts, oracles, `.zig-cache`, and binaries inside `--scratch-dir` (default `tmp/simd-toolchain-lab`).

## Quick Start

Run the full conformance + side-by-side benchmark suite (zero artifacts written under `skills/`):

```bash
python3 skills/simd-toolchain-benchmark/scripts/run_bench.py --scratch-dir tmp/simd-toolchain-lab --fetch-upstream
```

Run standalone pure-Zig unit tests directly without C++ build tools:

```bash
cd skills/simd-toolchain-benchmark/zsimd
zig build test --cache-dir ../../../tmp/simd-toolchain-lab/zig-cache --prefix ../../../tmp/simd-toolchain-lab/zig-out
```

Verify `x86_64` baseline and AVX2 (`x86_64_v3`) cross-compilation:

```bash
zig build -Dtarget=x86_64-linux-gnu -Doptimize=ReleaseFast --cache-dir ../../../tmp/simd-toolchain-lab/zig-cache-x86 --prefix ../../../tmp/simd-toolchain-lab/zig-out-x86
zig build -Dtarget=x86_64-linux-gnu -Dcpu=x86_64_v3 -Doptimize=ReleaseFast --cache-dir ../../../tmp/simd-toolchain-lab/zig-cache-x86v3 --prefix ../../../tmp/simd-toolchain-lab/zig-out-x86v3
```
