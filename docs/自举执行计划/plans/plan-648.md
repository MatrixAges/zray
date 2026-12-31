# Plan 648: Wire Streaming `std:integer`, `std:csv`, and `std:json` Into Benchmark Suites & Measure `BT-22`/`BT-23`/`BT-25`/`MVS-6` (`AR-31`)

> **Mode**: Manual `/goal`, `CODEX_DELEGATION=on`, `CODEX_SPEED_TIER=fast` (`gpt-6.3-astra` `high` + `fast`), `AR-31` pure benchmark scope (**ZERO edits under `packages/`**).
> **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w647-stage3/bin/zxc-bootstrap` (`14,835,296 B`, `SHA-256 79f1d628ad44ca73527813f6a6aa086050c464d6ca7023a41f0b4a9fbd74b79c`), `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`.

## Parallel Tracks (Strictly Disjoint `--owns`)

### Track A (`plan648-bvr-str-to-u64`)

**`--owns`**: `skills/blood-as-teacher/zray_bench/rows/str_to_u64.zx`

- [x] Replace byte-by-byte `parseDecimal` loop in `skills/blood-as-teacher/zray_bench/rows/str_to_u64.zx` with `integers.parseDecimalU64(in[s.i]).or_zero` from `"std:integer"`.

### Track B (`plan648-sub-csv-json`)

**`--owns`**: `skills/blood-as-teacher/subsystems/zray_sub/rows/csv_bench.zx`, `skills/blood-as-teacher/subsystems/zray_sub/rows/json_ndjson_bench.zx`

- [x] Update non-`count_only` path in `skills/blood-as-teacher/subsystems/zray_sub/rows/csv_bench.zx` to zero-alloc streaming `csv.initScanner` / `csv.nextField` (`Quoting`), matching Blood checksum `13248063396657084256`.
- [x] Update `skills/blood-as-teacher/subsystems/zray_sub/rows/json_ndjson_bench.zx` to `bytes.indexOfScalar` + `json.streamInit`/`streamEnterObject`/`streamNextField`/`streamReadUint64`/`streamReadString`/`streamSkipValue` (without inner-branch `s.cur` mutation before `mut s.cur`), matching Blood checksum `1914450096090144537`.

## Orchestrator Verification & Closeout Checklist

- [x] Confirm `git status --short -- packages/` is empty (`AR-31`) and static format/lint checks pass on all 3 edited `.zx` files.
- [x] Run isolated idle `run_bench.py --zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc --group BT-22` (`+ --emit-zig str_to_u64`), `run_subsystems.py --only wasm_kernels` (`+ --emit-zig json_ndjson_bench`), and `run_bench.py --skip-build --only nested_map_vec_mut,alloc_churn_mixed,map_insert_u64,str_push,forest_lru_64x64,interner_100k --assert-target`.
- [x] Record exact metrics in `docs/自举执行计划/waves/wave-648.md`, pass `audit_wave.py --diagnosis-gate --check-serve` + `check_repo_rules.py` + `test_repo_rules.py`, update `HANDOFF.md`, commit `feat(bench): ...`, and push to `origin/master`.
