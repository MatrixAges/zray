# Plan 520: `ST-10a` — Standalone Pure-Zig `libdeflate`-Style SIMD DEFLATE / Zlib / Gzip Engine (`zsimd`)

- **Goal**: Implement and verify a standalone pure-Zig 0.17.1 `libdeflate`-style SIMD DEFLATE / Zlib / Gzip engine (`zsimd.deflate`) in `skills/simd-toolchain-benchmark/zsimd/` with SIMD Adler-32, SIMD PMULL/PCLMULQDQ + slicing-by-8 CRC-32, 2-level packed-`u32` Huffman + 64-bit branchless bitreader + 16B SIMD match-copy decompressor, block-buffered LZ77 + length-limited canonical Huffman compressor (levels 0..12), full cross-engine parity against Zig `std.compress.flate`, cross-target builds (`x86_64` + `x86_64_v3` + `pclmul`), `objdump` SIMD verification, and isolated `--only-deflate` benchmarks. Keep `[ ] ST-10` in `docs/todos_self_hosted.md` until `ST-10b` integrates pure RX/ZX `std:compress`.
- **Pinned `stage0`**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (`a48057c2c10cbfbeec18bb8977d5b27365b2acc18b9ef7e82f2a10fd`).

## Track & Verification Checklist

- [x] **Track A (`skills/simd-toolchain-benchmark/zsimd/src/deflate/{tables,checksum}.zig`) — Tables & SIMD Checksums**:
    - [x] Implement RFC 1951 length/distance/fixed-tree/precode tables, fast `distToSlot`, and 16B SIMD `matchLength` in `tables.zig`.
    - [x] Implement zero-shuffle 64B-unrolled-column SIMD Adler-32 (`37.21 GB/s`, `8.07x` vs `std`), ARM64 `.aes` `pmull`/`pmull2` + `.crc` `crc32x` / x86_64 `.pclmul` + slicing-by-8 CRC-32 (`38.09 GB/s`, `60.11x` vs `std`), and portable scalar references in `checksum.zig`.
- [x] **Track B (`skills/simd-toolchain-benchmark/zsimd/src/deflate/inflate.zig`) — `libdeflate`-Style Inflate Engine**:
    - [x] Implement 64-bit LSB branchless bitreader, 2-level packed-`u32` Huffman decode tables (`LITLEN_TABLEBITS=10`, `OFFSET_TABLEBITS=8`, precode 7-bit), strict RFC 1951 tree validation, unrolled fastloop + 16B SIMD match copy, and RFC 1950/1952 Zlib/Gzip multi-member validation (`2.75–2.96 GB/s` 1MB / `1.38–1.43 GB/s` canada, `2.43x–2.64x` vs `std`).
- [x] **Track C (`skills/simd-toolchain-benchmark/zsimd/src/deflate/compress.zig`, `skills/simd-toolchain-benchmark/zsimd/src/deflate.zig`) — Compressor & Barrel**:
    - [x] Implement levels 0..12 (`-1` -> `6`), dual-hash (`hash4` chain + `hash3` single-probe) block-buffered LZ77 with greedy/lazy matching and `max_insert` skip optimization, length-limited canonical Huffman encoder (max 15 bits / 7 bits precode) + RLE precode encoding, per-block Dynamic vs Static vs Stored cost selection, 64-bit bitwriter, and Raw/Zlib/Gzip framing + `deflate.zig` re-exports.
- [x] **Track D1 (`skills/simd-toolchain-benchmark/zsimd/src/root.zig`, `build.zig`, `tests/deflate_test.zig`) — Unit & Differential Fuzz Suite**:
    - [x] Wire `deflate` in `zsimd/src/root.zig` and `zsimd/build.zig`; implement checksum parity, bidirectional `std.compress.flate` interop, 200-case PRNG differential fuzz + multi-member gzip, and strict negative RFC error matrix.
- [x] **Track D2 (`skills/simd-toolchain-benchmark/zsimd/bench/main.zig`) — Isolated `--only-deflate` Benchmark**:
    - [x] Add `--only-deflate` mode comparing SIMD Adler-32, CRC-32, Inflate (Raw/Zlib/Gzip), and Deflate (L1/L6/L9 + Gzip L6) throughput & compression ratio against Zig stdlib, and fix `runBench` `doNotOptimizeAway` calibration so slow stdlib benchmarks never collapse iteration timing.
- [x] **Serial Verification, Cross-Compile, Disassembly, Isolated Benchmark & Closure**:
    - [x] Format with `node scripts/format.mjs` (`--check` exit 0) and pass `zsimd` `Debug` + `ReleaseFast` full test suites (`tmp/simd-toolchain-lab/` caches only).
    - [x] Pass `x86_64-linux-gnu` baseline & `x86_64_v3+pclmul` cross-compilation builds; confirm `objdump -d` hardware SIMD instructions (`pmull.1q`/`pmull2.1q`/`crc32x`/`eor.16b`).
    - [x] Pass isolated `--only-deflate` benchmark (`DEFLATE_ALL_PARITY_PASS=true` in 23s):
        - `1mb`: `adler32 37.214 GB/s (8.07x)`, `crc32 38.084 GB/s (60.10x)`, `inflate_raw/zlib/gzip 2.962/2.748/2.758 GB/s (2.64x/2.45x/2.46x)`, `deflate_l1 0.607 GB/s (1.67x)`, `deflate_l6 0.284 GB/s (1.35x, 163KB vs 164KB)`, `deflate_l9 0.133 GB/s (1.23x, 151.9KB vs 156.5KB)`, `gzip_l6 0.289 GB/s (1.83x)`.
        - `canada.json`: `adler32 37.229 GB/s (8.07x)`, `crc32 38.092 GB/s (60.11x)`, `inflate_raw/zlib/gzip 1.425/1.375/1.397 GB/s (2.50x/2.43x/2.46x)`, `deflate_l1 0.358 GB/s (1.30x)`, `deflate_l6 0.139 GB/s (2.07x, 609KB vs 615KB)`, `deflate_l9 0.060 GB/s (8.89x, 596.6KB vs 603.8KB)`, `gzip_l6 0.138 GB/s (2.28x)`.
    - [x] Update `plan-520.md`, create `wave-520.md`, update `HANDOFF.md` (`[ ] ST-10` kept open until `ST-10b`), pass `check_repo_rules.py` & `audit_wave.py --diagnosis-gate --check-serve`, commit & push.
