# Plan 658: `MP-3` Clean-Cache 3-Stage Bit-Exact Self-Hosting Promotion

> **Mode**: Manual `/goal`, `CODEX_DELEGATION=off`, serial orchestrator execution (`ZXC_RESIDENT_GENERATOR=0`, `python3 scripts/run_bounded.py`). ZERO edits under `skills/blood-as-teacher/`.
> **Current Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w654-stage3/bin/zxc-bootstrap` (`14,950,224 B` / `14.26 MiB`, `SHA-256 e1c2baf2bc8a0f62a63109763ac4f6891264ac3ec0dfab285cdf91b14d57918a`)
> **Target Promoted `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w658-stage3/bin/zxc-bootstrap`

## Execution Checklist

- [x] **Clean-cache 3-stage monolithic `ReleaseSmall` (`-Dgenerated-partitions=0`) self-compilation**:
    - Clear `packages/compiler/.zig-cache/bootstrap-functions` before each stage and run serially with `--max-rss-mb 12288`:
    - `stage1`: `w654-stage3 -> w658-stage1`
    - `stage2`: `w658-stage1 -> w658-stage2`
    - `stage3`: `w658-stage2 -> w658-stage3`
- [x] **Bit-exact fixed-point verification**: confirm `w658-stage2` and `w658-stage3` share identical `SHA-256` (`4b3e152a18ac6692ef5c2cfde623ba094e61e5e839e33f84fca3171732c9802e`) and exact byte size (`14,983,136 bytes` / `14.29 MiB`).
- [x] **3x idle isolated `smoke_stage1.py`**: run 3 consecutive isolated runs on `w658-stage3` (`STAGE1_SMOKE=PASS`, `ast_check=PASS`, elapsed `10.08–10.14s`, flat `253 MB` max RSS).
- [x] **Promote `w658-stage3` & verify downstream builds**:
    - Update `.zig-cache/.cleanup-keep` to pin `w658-stage3` alongside `zig-aarch64-macos-0.17.1.tar.xz`.
    - Rebuild & pass `packages/pkgs` (`ReleaseSmall`), `packages/compiler` (`zig build test -Doptimize=ReleaseSmall`), `packages/cli` (`zig build test -Doptimize=ReleaseSmall`), root `./zig-out/bin/zxc` (`ReleaseFast`, `30,973,120 bytes`), and `packages/test` suites (`test-mp1-paths`, `test-mp2-prefixes`, `test-zx-import-order`, `test-rx-formatting`, `mp2_prefixes_lint_test.ts`) using `w658-stage3`.
- [x] **Closeout & handoff**:
    - Check `docs/behavior_health_diagnosis.md`, check off `plan-658.md` and `[x] MP-3` in `todos_self_hosted.md` and `zx_module_path_prefixes_plan.md`, write concise `wave-658.md`, update `HANDOFF.md` (`Next Queue -> MP-4`), clean `w654-stage3` and `w658-stage{1,2}`, pass `audit_wave.py --diagnosis-gate`, `check_repo_rules.py`, `test_repo_rules.py`, `git diff --check`, commit & push.
