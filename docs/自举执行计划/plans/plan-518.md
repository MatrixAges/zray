# Plan 518: `ST-9a` Standalone Pure-Zig 3-Container `CRoaring` Prototype, Tests & Benchmarks

- **Goal**: Build and verify an independent pure-Zig `0.17.1` 3-container `CRoaring` bitmap library (`Array`, `Bitmap`, `Run` containers with NEON/AVX2 SIMD bitmap/popcount/array ops and full 3×3 container matrix) + dense scalar baseline in `skills/simd-toolchain-benchmark/zsimd/`, proving 100% differential parity across the 3×3 matrix and 500 PRNG fuzz sets, verifying `x86_64` / `x86_64_v3` cross-compile and ARM64 NEON / AVX2 assembly, and measuring isolated throughput & memory compression before integrating into `zray` (`ST-9b`).
- **Pinned `stage0`**: `.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap` (untouched in `ST-9a`).

## Track & Verification Checklist

- [x] **Track 1 (`skills/simd-toolchain-benchmark/zsimd/src/{roaring.zig,root.zig}`) — 3-Container `CRoaring` Core**:
    - [x] Implemented `Array`, `Bitmap` (`*align(64) [1024]u64`), and `Run` (`[]Run`) containers enforcing `CRoaring` cardinality & adjacent-run invariants (`<= 4096` <-> `> 4096` auto promote/demote, `runOptimize`, `removeRunCompression`).
    - [x] Implemented SIMD vectorized Bitmap `OR`/`AND`/`ANDNOT`/`XOR`, fused byte-`@popCount` accumulator, vectorized `countRuns`, galloping/SIMD `Array ∩ Array`, and complete 3×3 container matrix for `union`, `intersect`, `difference`, `xor`, `andCardinality`, `orCardinality`, `equals`, `rank`, `select`, `toArray`, `stats`.
    - [x] Implemented independent dense scalar `[]u64` baseline `ScalarBitSet` and exported `pub const roaring` in `root.zig`.
- [x] **Track 2 (`skills/simd-toolchain-benchmark/zsimd/{tests/roaring_test.zig,build.zig,bench/main.zig}`) — Differential Tests & Benchmark**:
    - [x] Implemented `roaring_test.zig` testing exhaustive 3×3 container pairs (`containerKindForKey`), boundary transitions (`4096↔4097`, `u32` max, run coalescing/splitting, `runOptimize` round-trips), and 500-case PRNG differential fuzz vs `ScalarBitSet` with leak checking.
    - [x] Wired `tests/roaring_test.zig` in `build.zig` and added `--only-roaring` mode to `bench/main.zig`.
- [x] **Serial Verification, Cross-Compile, Disassembly & Isolated Benchmark (`ST-9a` Complete)**:
    - [x] Passed `zsimd` `zig build test` in both `Debug` and `ReleaseFast` (cache/out under `tmp/simd-toolchain-lab/`).
    - [x] Passed `x86_64-linux-gnu` and `x86_64_v3` cross-compilation and verified ARM64 NEON (`cnt.16b` + `add.16b`) and `x86_64_v3` AVX2 (`vpand` + `vpshufb` + `vpaddb`) vector instructions in `bitmapBinOp` via `objdump`.
    - [x] Cooled down 15s and passed isolated `zsimd_bench --only-roaring` (`2,097,152`-bit universe vs `262,144 B` dense baseline): `sparse=8,320 B` (**31.51x**), `runs=640 B` (**409.60x**); `dense_or` `38.168 GB/s` (**3.45x**), `dense_and` `38.072 GB/s` (**2.73x**), `sparse_and` `56.160 GB/s` (**4.02x**), `sparse_or` `61.774 GB/s` (**5.52x**), `sparse_dense_and` `95.599 GB/s` (**6.97x**), `sparse_dense_or` `43.467 GB/s` (**3.93x**), `runs_or` `336.608 GB/s` (**30.24x**), `runs_and` `347.772 GB/s` (**25.03x**), `runs_dense_or` `15.780 GB/s` (**1.43x**), `runs_dense_and` `34.971 GB/s` (**2.53x**), `and_card` `86.535 GB/s` (**2.91x**).
    - [x] Formatted with `node scripts/format.mjs`, re-verified `ReleaseFast` tests, wrote `wave-518.md`, updated `HANDOFF.md` (`todos_self_hosted.md` keeps `[ ] ST-9` until `ST-9b`), passed `check_repo_rules.py` & `audit_wave.py`, committed & pushed.
