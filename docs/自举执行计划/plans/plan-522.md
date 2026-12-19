# ST-11a Plan (`plan-522.md`): Standalone Pure-Zig Vectorscan Shift-Mask SIMD Regex (`zsimd.regex`)

## Scope

Implement standalone pure-Zig 0.17.1 Vectorscan-style shift-mask SIMD regex engine (`zsimd.regex` under `skills/simd-toolchain-benchmark/zsimd/`) with prefilters (`Teddy8` multi-literal SIMD, `Truffle` dual-`tbl16` `ByteSet`, `SingleLiteral` rare-pair/case-insensitive SIMD), `LimEx64`/`LimEx128` bit-parallel Glushkov NFA, equivalence-class forward & reverse Dense DFA (O(N) match spans), O(N) anti-ReDoS Thompson NFA fallback, and streaming `RegexSet` scanner. Verify exact match-count parity, throughput vs upstream C `libpcre2-8` (`PCRE2_JIT_COMPLETE`), chunk invariance, and anti-ReDoS immunity before pure RX/ZX `std:regex` integration (`ST-11b`). Keep `[ ] ST-11` open in `docs/todos_self_hosted.md` until `ST-11b`.

## Tracks & Checklist

- [x] **Shared Types & Plan**:
    - Owns: `docs/自举执行计划/plans/plan-522.md`, `skills/simd-toolchain-benchmark/zsimd/src/regex/types.zig`
- [x] **Track A1 (`parser`, `nfa`, `shift_mask`)**:
    - Owns: `skills/simd-toolchain-benchmark/zsimd/src/regex/parser.zig`, `skills/simd-toolchain-benchmark/zsimd/src/regex/nfa.zig`, `skills/simd-toolchain-benchmark/zsimd/src/regex/shift_mask.zig`
- [x] **Track A2 (`teddy`, `dfa`, `engine`, `regex`)**:
    - Owns: `skills/simd-toolchain-benchmark/zsimd/src/regex/teddy.zig`, `skills/simd-toolchain-benchmark/zsimd/src/regex/dfa.zig`, `skills/simd-toolchain-benchmark/zsimd/src/regex/engine.zig`, `skills/simd-toolchain-benchmark/zsimd/src/regex.zig`
- [x] **Track A3 (Unit/Conformance Tests & C++ PCRE2-JIT Benchmark)**:
    - Owns: `skills/simd-toolchain-benchmark/zsimd/tests/regex_test.zig`, `skills/simd-toolchain-benchmark/cpp_bench/regex_bench.cpp`
- [x] **Serial Integration, Cross-Compile, Assembly & Isolated Benchmark**:
    - Wired `root.zig`, `build.zig`, and `bench/main.zig` (`--only-regex`).
    - Verified `Debug` & `ReleaseFast` `zig build test` (all 10 suites including `regex_test.zig`, streaming chunk invariance `{1..512, full}` & 10 KB anti-ReDoS) with zero leaks under `tmp/simd-toolchain-lab/`.
    - Verified `x86_64-linux-gnu` (`baseline` & `x86_64_v3`) cross-compile + `xcrun objdump -d` (`1,205` `tbl.16b`/`ext.16b`/`umaxv.16b`/`cmeq.16b` SIMD ops).
    - Isolated `zsimd_bench --only-regex` vs `PCRE2-JIT`: bit-identical corpus (`fnv1a=0x2c3ea95e50018850`), **100% match-count parity** across all 9 workloads (`215/0/1/4087/781/2443/1106/538/879`), up to **9.50x** faster (`email` `17.75 vs 1.87 GB/s`, `ipv4` `8.84 vs 0.99 GB/s`, `multi_literal_8` `14.59 vs 2.79 GB/s`, `sql` `10.42 vs 2.00 GB/s`, `http` `7.84 vs 2.36 GB/s`), 4 KiB streaming `15.57 GB/s`, and `^(a+)+$` anti-ReDoS `0.24 us` (`O(N)`) vs `PCRE2-JIT` `463.66 us` `rc=-47` (`1,932x`, `11,421x` vs interp).
- [x] **Formatting, Rules, Docs & Commit**:
    - `node scripts/format.mjs --check`, `check_repo_rules.py --files --check-serve` (`REPO_RULES=PASS`), `audit_wave.py --base HEAD --diagnosis-gate --check-serve` (`AUDIT=PASS`), write `wave-522.md`, update `HANDOFF.md`, commit & push cleanly (`[ ] ST-11` kept open until `ST-11b`).
