# ST-11b Plan (`plan-523.md`): Pure RX/ZX `std:regex` (`Vectorscan` SIMD Shift-Mask NFA/DFA) & Parity Verification

## Scope

Port standalone pure-Zig `zsimd.regex` into a 100% pure RX/ZX standard library module `std:regex` (`packages/std/src/regex/**`, registered in `packages/std/modules.json`) using `Vec<u8, 16>`, `std:simd`, `std:bytes`, `std:bytes/scan`, and `Array.withCapacity`/`Array.filled` with zero `memory.write*`/`mutable_opaque`/`zig:*` escapes. Verify full unit/streaming/anti-ReDoS/RX-pipeline/E2E-app suites (`packages/test/tests/standard/regex/**`), `x86_64` cross-compilation, and isolated `bench-st11-regex` parity (`MIN_PARITY_RATIO >= 0.9400`, `ALL_PARITY_PASS=true`) against same-machine `zsimd.regex`, then tick `[x] ST-11` in `docs/todos_self_hosted.md`.

## Tracks & Checklist

- [x] **Phase 0 (Plan, Registry & Frozen Base Types)**:
    - Owns: `docs/自举执行计划/plans/plan-523.md`, `packages/std/modules.json`, `packages/std/src/regex/{const,model,raise}.zx`, `packages/std/src/regex/char_class/**`
- [x] **Track A1 (Parser & NFA ZX Port)**:
    - Owns: `packages/std/src/regex/parser/**`, `packages/std/src/regex/nfa/**`
- [x] **Track A2 (Shift-Mask `LimEx64`/`LimEx128` & `Teddy8`/`Truffle` SIMD ZX Port)**:
    - Owns: `packages/std/src/regex/shift_mask/**`, `packages/std/src/regex/teddy/**`
- [x] **Track A3 (Dense DFA, Engine Dispatch & Public `std:regex` Barrel)**:
    - Owns: `packages/std/src/regex/dfa/**`, `packages/std/src/regex/engine/**`, `packages/std/src/regex/index.zx`
- [x] **Track B1 (Test/Bench Build Wiring, Fixtures & E2E App)**:
    - Owns: `packages/test/build/standard_regex.zig`, `packages/test/build.zig`, `packages/test/tests/standard/regex/compile.zig`, `packages/test/tests/standard/regex/fixtures/**`, `packages/test/tests/standard/regex/app_e2e/**`
- [x] **Track B2 (Execution Tests, RX Pipeline Tests & Isolated Parity Benchmark)**:
    - Owns: `packages/test/tests/standard/regex/execution_test.zig`, `packages/test/tests/standard/regex/rx_execution_test.zig`, `packages/test/tests/standard/regex/bench.zig`
- [x] **Serial Verification, Optimization, Docs & Commit**:
    - `zxc lint --semantic --check-ownership`: exit 0 (`0` errors in `packages/std/src/regex/**`; zero越界写法).
    - `test-standard-regex` & `test-midend-opt` (`ReleaseSafe`, pinned `stage0`): all 15/15 `std:regex` + midend tests pass.
    - Compiler/SIMD first-principles fixes: `packages/std/src/simd.zig` (`shuffle_prev16_masks` table) + `packages/genz/src/analysis/iteration/supported.zx` (`Kind.Vector => true`), plus `smoke_stage1.py` (`STAGE1_SMOKE=PASS`, `wall=11.83s max_rss=412MB bin=12.67MB`).
    - `x86_64-linux-gnu` (`baseline` `6.1M` & `x86_64_v3` `5.9M`) cross-compile: `CROSS_COMPILE_X86_64_PASS=true`.
    - Isolated `bench-st11-regex` parity (`fnv1a=0x2c3ea95e50018850`, 100% match-count parity across all 11 workloads): `MIN_PARITY_RATIO=0.9825`, `ALL_PARITY_PASS=true` (beating `zsimd.regex` on 8/10 throughput workloads: `literal_rare_log` `1.0008`, `literal_miss_log` `0.9825`, `literal_canada` `0.9830`, `date_class_log` `1.0025`, `email_extract_log` `1.2540`, `ipv4_extract_log` `1.0885`, `http_req_shift_mask` `1.0878`, `multi_literal_8_log` `1.0191`, `case_insensitive_sql` `1.2451`, `stream_set_8kw_4k` `1.0739`; `redos_pathological` `1.17 us`).
    - `format:zray:check`, `format.mjs --check`, `test:rules`, `REPO_RULES=PASS`, `AUDIT=PASS`, ticked `[x] ST-11` in `docs/todos_self_hosted.md`, wrote `wave-523.md`, updated `HANDOFF.md`.
