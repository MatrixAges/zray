# Plan 659: `MP-4` Eliminate All 366 Raw `>=3`-Level `../../../` Imports + RX `<Call fn="pkg/..." />` Fix + Live `..N/` Folding & Blocking `deep-relative-import` Error

> **Mode**: Manual `/goal`, `CODEX_DELEGATION=off` (built-in `invoke_subagent` with `Model="Gemini Hydrogen (High)"`, `Workspace="inherit"`, strictly disjoint `--owns`, NO `zig build` in subagents), `ZXC_RESIDENT_GENERATOR=0`, ZERO edits under `skills/blood-as-teacher/`.
> **Initial Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w658-stage3/bin/zxc-bootstrap` (`14,983,136 B` / `14.29 MiB`, `SHA-256 4b3e152a18ac6692ef5c2cfde623ba094e61e5e839e33f84fca3171732c9802e`)

## Baseline Snapshot & Two-Stage Byte-Identical Verification

- [x] Snapshot pre-migration generated `.zig` into `.zig-cache/verification-tmp/mp4-before/out` via `w658-stage3`.
- [x] Re-run `w658-stage3` on the 334+ non-`<Call fn="pkg/...">` migrated paths (`mp4-after/out`) and verify all 6,542 generated `mod_*` structs + header + 30 structural/facade `.zig` files are 100% byte-identical (`BODY DIFF COUNT: 0`).
- [x] Apply RX `<Call fn="pkg/..." />` fix (`select.zx:70`, `tree/select.zx:68` -> `package_allowed: rule.package_allowed`), build `w659-boot`, snapshot `mp4-rx-before/out`, re-apply the 15 `.rx` paths, confirm 0 remaining raw `>=3`-level relative imports across all packages, snapshot `mp4-rx-after/out`, and verify `diff -ru` (excluding `.zxc-inputs`/stamps) is 100% empty.

## Phase 1: Pure Path Migration (3 Parallel Tracks)

- [x] **Track 1 (`Compiler & Genz Path Migrator`, `--owns`: `packages/compiler/src/`, `packages/genz/src/`)**: rewrote all 130 (`compiler`) + 12 (`genz`) raw `>=3`-level `../../../` imports/RX attrs, formatted & linted.
- [x] **Track 2 (`CLI Path Migrator`, `--owns`: `packages/cli/src/`)**: rewrote all 102 raw `>=3`-level `../../../` cross-package imports/RX attrs, formatted & linted.
- [x] **Track 3 (`Lint Path Migrator`, `--owns`: `packages/lint/src/`)**: added parser model enum/type re-exports to `packages/lint/src/syntax/model.zx`, rewrote all 122 raw `>=3`-level `zx/frontend/parser/...` imports across 51 files to merged `"@/syntax/model"` imports, formatted & linted.

## Phase 2: RX `<Call fn>` Fix, Live Folding, Blocking Lint Error & Tests

- [x] **RX `<Call fn="pkg/..." />` fix**: updated `packages/compiler/src/rx/dependency_graph/reference/select.zx:70` and `packages/compiler/src/rx/dependency_graph/reference/tree/select.zx:68` from `package_allowed: primary && rule.package_allowed` to `package_allowed: rule.package_allowed`, and built `w659-boot`.
- [x] **Track 4 (`Live Folding & Lint Error Enabler`, `--owns`: `packages/lint/src/imports/plan/normalize_path.zx`, `packages/compiler/src/zx/frontend/syntax/xml/rewrite_paths.zx`, `packages/cli/src/cli/lint/policy/evaluate.zx`) + `packages/cli/src/cli/lint/source.zig`**: activated live ZX + RX `../../../` -> `..N/` folding (guarding empty tail), promoted `deep-relative-import` from warning to blocking error (`exit 1`, `error[deep-relative-import]`), and surfaced `reportPolicyChecks` on formatting-only mismatches in `source.zig`.
- [x] **Track 5 (`MP-4 Format, Lint & RX Call Test Updater`, `--owns`: `packages/test/`)**: updated `shortcut_lint_test.zig`, `barrel_lint_test.zig`, and `mp2_prefixes_lint_test.ts` for blocking `error[deep-relative-import]`, added ZX + RX `../../../` -> `..3/`/`..4/` folding & idempotency tests, and added RX `<Call fn="pkg/..." />` tests in `mp1_module_paths_test.zig`.

## Clean-Cache 3-Stage Promotion & Serial Closeout Verification

- [x] Cleared `bootstrap-functions` between stages and ran clean-cache 3-stage monolithic `ReleaseSmall` (`w659-boot -> w659-stage1 -> w659-stage2 == w659-stage3`), confirming bit-exact `SHA-256` (`ece25a8c3a29086e4bf11527d91b583bf195be10473562ae86a5c26c70cf8a8f`, `14,983,136 B`) & 3x idle `smoke_stage1.py` (`10.10s / 253MB`, `10.06s / 253MB`, `10.17s / 253MB`, `ast_check=PASS`).
- [x] Pinned `w659-stage3` in `.zig-cache/.cleanup-keep` and passed `packages/pkgs`, `packages/compiler` tests, `packages/cli` tests, root `ReleaseFast` `./zig-out/bin/zxc` (`30,973,072 B`), `packages/test` (`test-shortcut-lint`, `test-zx-import-order` `121/121`, `test-rx-formatting`, `test-mp1-paths`, `test-mp2-prefixes`), and 12/12 `semantic_lint` node test files (`mp2_prefixes_lint_test.ts` `4/4`, `barrel_test.ts` `7/7`, `rx_test.ts` `15/15`, etc.).
- [x] Checked `docs/behavior_health_diagnosis.md`, checked off `plan-659.md` and `[x] MP-4`, wrote `wave-659.md`, updated `HANDOFF.md` (pinned `stage0` = `w659-stage3`, `Next Queue -> MP-5`), passed `audit_wave.py --wave-gate` (`unref == 0`), `check_repo_rules.py`, `test_repo_rules.py`, `git diff --check`, cleaned old `w658-stage3`/`w659-boot`/`w659-stage{1,2}`, committed & pushed.
