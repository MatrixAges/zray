# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-08 (after Wave 198 = `Stage 4D` / `S4-D4` Final Tier 2 Closing Milestone)
> **Baseline Commit**: pending Wave 198 push on `master` (parent: `39445eda8`, Wave 197)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w198-stage2/bin/zxc-bootstrap` (`w198-stage2`, `12.00 MB`, SHA-256 `7817b7e152f9826c0ecd31e4c27bd99cb5ea0585fccad6dc86363b406247aa70`, Tier 2 clean-cache bitwise fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md` progress:
    - **ALL STAGES COMPLETE (`100% [x]`)**: Stage 0, 1A, 1B, 1C, 2A, 2B, 2C, `100x` Cold/Warm Compile Architecture (`Phase A1/A2/B1/B2/C1/C2`), Stage 3A, 3B, 3C, Stage 4A, Stage 4B, Stage 4C, and Stage 4D (`S4-D1`/`D2`/`D3`/`D4`) are all **`[x]`**.
- **Active Mainline**: Transition cleanly to **`docs/todos_self_hosted.md`** (final Zig -> RX/ZX self-hosting migration, enforced by `--wave-gate` going forward once `SH-*` starts).

## 2. Wave 198 Summary (`Stage 4D` / `S4-D4` Tier 2 Closing Milestone)

- **Generic `<...>` Layout & Formatting Fix (`packages/lint`, `packages/test`)**:
    - Added `packages/lint/src/layout/generic_angle.zx` and updated `packages/lint/src/layout/scan.zx` and `packages/lint/src/layout/breaks.zx` so paired generic `<...>` brackets track nesting on `stack` without breaking commas inside `Map<string, u64>` / `Map<string, u64?>` / `Map<string, Set<u64>>` when inside wrapped object braces `{ ... }`, while leaving comparison expressions (`a < b && c > d`) unaffected.
    - Restored single-line `Map<string, u64>` in `packages/test/tests/collections/s4b1_map_set_test.zig` (`helper_zx`).
- **Compiler `Set<string>` & `Map<string, u64>` Dogfooding (`packages/compiler`)**:
    - 1-file pilot: rewrote `packages/compiler/src/backends/zig/regular_calls/select.zx` to use `Set<string>` instead of `bytes`/`pathIndex`/`probe`/`flags` (`w198-pilot-stage1`: `wall=6.05s max_rss=240MB bin=12.00MB STAGE1_SMOKE=PASS`).
    - Expanded `Map<string, u64>` to `packages/compiler/src/backends/zig/function_files/collect.zx`, `packages/compiler/src/backends/facade/unit_meta/prepare.zx`, and `packages/compiler/src/backends/zig/function_sources/updates/commit.zx`, eliminating manual `capacityFor` + `buckets` open-addressing probe loops.
- **Tier 2 Clean-Cache 3-Stage Fixpoint & Matrix Verification**:
    - `w198-stage1`: `wall=6.74s max_rss=243MB bin=12.00MB` (`STAGE1_SMOKE=PASS`).
    - `w198-stage2` (clean cache): `72.21s real` (`202.35s user`, `max_rss=1047740416` bytes / ~999.2 MB), `smoke_stage1.py` `wall=5.93s max_rss=242MB bin=12.00MB`.
    - `w198-stage3` (clean cache): `72.26s real` (`202.99s user`, `max_rss=1052360704` bytes / ~1003.6 MB).
    - Bitwise fixpoint (`shasum -a 256`): `w198-stage2 == w198-stage3` (`7817b7e152f9826c0ecd31e4c27bd99cb5ea0585fccad6dc86363b406247aa70`, `SHA_MATCH=PASS`).
    - 4-manifest 0-diff (`main.json`, `execution.json`, `io.json`, `host.json` -> `0_DIFF`) and 3 cold `smoke_stage1.py` rounds on `w198-stage2`: `5.57s / 240MB`, `5.57s / 242MB`, `5.59s / 236MB` (`12.00MB`, `STAGE1_SMOKE=PASS`).
    - Tier 2 regression matrix (`w198-stage2`): `packages/compiler` (`test`: `28/28 steps; 380/380`, `test-rx`: `21/21 steps; 39/39`), `packages/cli` (`build`: `69/69`, `test`: `99/99 steps; 35/35`, plus `fmt`/`lint`/`lint --warn-loop-copy` and `FMT_ROUNDTRIP=PASS`), and `packages/test` 7 suites (`69/69 steps; 53/53 tests`).

## 3. Next Wave Target (`docs/todos_self_hosted.md` — `SH-0` / `SH-1`)

- Use `-Dstage0="$PWD/.zig-cache/verification-tmp/w198-stage2/bin/zxc-bootstrap"`.
- Check `docs/todos_self_hosted.md` starting from **`SH-0` (`packages/genz` remaining boundary violation clearance: `mutable_opaque` + 4 `.d.zx` items)** and **`SH-1` (`pkgs` + `lint` + `dsl` small-package self-hosting closure)**, applying `audit_wave.py --base HEAD --wave-gate --check-serve` once `todos_self_hosted.md` begins.
