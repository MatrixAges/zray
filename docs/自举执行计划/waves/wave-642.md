# Wave 642 Summary (Persistent `ParallelPool`, Lock-Free `WorkerSlab`, & Unique `__zx_pm_work_N`)

**Result**: Upgraded `parallelMap` runtime (`PROD_ZIG: +0 -0`) with a lazy persistent futex thread pool (`ParallelPool`, inline fallback on nested re-entrancy via `busy` atomic guard, zero per-call thread spawn/join) and per-worker lock-free `65,472 B` bump slabs (`WorkerSlab`, strict `<= 16 KiB && <= 64 B align` partition invariant across retired slabs under `zx.Arena`); fixed sibling and nested `__zx_pm_work_N` collisions in `exit.zx`; added 3 `BT-24` regression tests (multi/nested unique workers, 16-round `CountingAllocator` zero-leak reuse, and 64 KiB `WorkerSlab` spill stress) in `m2b_parallel_map_test.zig`. Kept `MVS-6`, `BT-21`, `BT-24`, `BT-25` unchecked until `brc_10m` (`Plan 643`) also passes.

- **Metrics (3-Stage Fixed Point, Binary & Codegen Delta, Smoke, Subsystem Benchmarks, & Tests)**:
    - Bootstrap: `w642-stage1 == w642-stage2 == w642-stage3` bit-exact (`14,818,944 B` / `14.13 MiB`, SHA-256 `5c0ee149af0755fd9332fed969621585bdc040b615d404fe9434fce71f9b2f44`).
    - Monolithic `functions.zig` (`-Dgenerated-partitions=0`): `main/functions.zig` `20,211,199 B`, `execution/functions.zig` `19,360,538 B`; root `./zig-out/bin/zxc` `32,479,280 B`.
    - 3x idle `smoke_stage1.py`: `10.14s / 255MB`, `10.15s / 253MB`, `10.22s / 253MB` (`ast_check=PASS`).
    - Isolated `run_subsystems.py --only tasks_par,brc_10m`: `tasks_par_packed` flipped `1.739ms / 15.75 MiB` -> **`0.483ms` (`0.81x` Blood `0.598ms`) / `9.38 MiB` (`0.62x` Blood `15.17 MiB`)** (`safe=0.520ms`); `tasks_par_nested` dropped **96x** `50.015ms` -> **`0.523ms / 9.64 MiB`** (`safe=0.504ms`); `brc_10m` all 4 variants `ok=True sha_match=True` (`57.5ms / 141.41 MiB` par, `301.5ms / 139.84 MiB` 1t).
    - Tests: `w642-stage1` & `w642-stage3` all 12 suites + `SCRUB+GUARD` `test-bt17` + `SCRUB+GUARD` `test-m2b` passed cleanly.
- **Verification**: `test_repo_rules.py`, `check_repo_rules.py`, and `audit_wave.py --base HEAD --wave-gate --check-serve --unreferenced-bin` (`AUDIT=PASS`, `unref == 0`, `PROD_ZIG: +0 -0`) passed; promoted `w642-stage3` and cleaned stale stage binaries.
