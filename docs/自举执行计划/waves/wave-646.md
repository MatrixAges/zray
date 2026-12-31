# Wave 646 Summary (`brc_10m` Benchmark Verification & `[x] BT-21` / `[x] BT-24` Closeout)

**Result**: Restored `brc_10m` (`fs.mapFileBytes` + `std:simd` SWAR/SIMD 8-cursor scanner + worker-slab parallel merge) cleanly in a benchmark-only commit (`AR-31`, zero compiler/runtime changes) and passed all isolated `BT-21` and `BT-24` target assertions against Blood `v0.0.19` with 100% SHA-256 / checksum parity.

- **Metrics (`w645-stage3` / `./zig-out/bin/zxc`, completely idle host)**:
    - `brc_10m_1t`: `zray_fast=40.5ms` (`min=39.5ms`, `136.77 MiB`) vs `Blood=39.2ms` (`136.83 MiB`) -> `1.03x` (`sha_match=True`; standalone `41.0ms` / `zray_safe=41.5ms`).
    - `brc_10m_par`: `zray_fast=11.2ms–11.6ms` (`min=11.1ms`, `171.67 MiB`) vs `Blood=13.8ms` (`141.69 MiB`) -> `0.81x–0.84x` (`1.21x` RSS, `sha_match=True`; `zray_safe=11.7ms`).
    - `tasks_par`: `tasks_par_packed` `0.570ms` (`9.19 MiB`) vs `Blood=1.024ms` (`15.12 MiB`) -> `0.56x`; `tasks_par_nested` `0.475ms` (`9.75 MiB`), golden `12639980123957711825`.
    - `run_bench.py --group BT-21`: `nested_map_vec_mut` `2.182 vs 3.651 ms` (`0.60x`, `10.30 MiB`), `map_count_words` `5.053 vs 5.503 ms` (`0.92x`, `2.08 MiB`), `interner_100k` `0.343 vs 0.409 ms` (`0.84x`, `12.62 MiB`); `0` failures, `0` checksum mismatches.
- **Changes**:
    - Updated `skills/blood-as-teacher/subsystems/zray_sub/{dispatch,dispatch_more}.zx` and `rows/{index,brc_model,brc_table,brc_scan,brc_10m}.zx` with zero-copy `fs.mapFileBytes`, `std:simd` line scanning, indexed `mut` fast-table slots, and `parallelMap` merge.
    - Closed `[x] BT-21` and `[x] BT-24` in `docs/todos_self_hosted.md` while keeping `MVS-6` open pending remaining BVR benchmarks and `AstState` combinators.
- **Verification & Diff**: `plan-646.md`, `run_subsystems.py --group BT-21/BT-24 --assert-target`, `run_bench.py --group BT-21 --assert-target`, `audit_wave.py` (`AUDIT=PASS`), `check_repo_rules.py`, and `test_repo_rules.py` passed; zero non-benchmark/doc source files touched.
