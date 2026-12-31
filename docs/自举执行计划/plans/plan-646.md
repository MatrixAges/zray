# Plan 646: `brc_10m` Benchmark-Only Commit (`BT-21` & `BT-24` — `AR-31`)

> Prerequisite baseline: `w645-stage3` (`0d67e0ea2`, `14,884,608 B` / `14.20 MiB`, SHA-256 `622f0f998d7311c5e928d20351292e104f6910c1b5434d35bf9dbb3074371cc2`), zero compiler/runtime edits (`AR-31` clean separation).

## Tasks

- [x] **Restore & Format `brc_10m` Benchmark Files (`skills/blood-as-teacher/subsystems/zray_sub/`)**:
    - Copy `dispatch.zx`, `dispatch_more.zx`, `rows/index.zx`, `rows/brc_model.zx`, `rows/brc_table.zx`, `rows/brc_scan.zx`, and `rows/brc_10m.zx` from session scratch; format & lint with `./zig-out/bin/zxc`.
- [x] **Isolated Idle Benchmark & Target Assertions**:
    - Run `python3 skills/blood-as-teacher/scripts/run_subsystems.py --zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc --only tasks_par,brc_10m` under completely idle host conditions (`brc_10m_1t` `41.0ms / 136.77MiB`, `brc_10m_par` `11.3ms / 171.67MiB`, `tasks_par_packed` `0.491ms / 9.33MiB`, 100% SHA-256 parity).
    - Run `--skip-build --group BT-21 --assert-target` (PASS), `--skip-build --group BT-24 --assert-target` (PASS), and `run_bench.py --group BT-21 --assert-target` (PASS).
- [x] **Closeout (`AR-31` Benchmark-Only Commit)**:
    - Mark verified `[x] BT-21` & `[x] BT-24` in `docs/todos_self_hosted.md`, check off `plan-646.md`, write `wave-646.md`, update `HANDOFF.md`, verify `audit_wave.py` + `check_repo_rules.py` + `test_repo_rules.py`, confirm zero edits outside `skills/blood-as-teacher/` & `docs/`, commit `feat(bench): ...`, and push to `origin/master`.
