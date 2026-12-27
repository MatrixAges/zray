# Plan 661: `[x] MP-6` Full Documentation, Skill, Rules, 4-Locale Website & Drift-Test Sync

> **Mode**: Manual `/goal`, `CODEX_DELEGATION=off` (built-in `invoke_subagent` with `Model="Gemini Hydrogen (High)"`, `Workspace="inherit"`, strictly disjoint `--owns`, NO `zig build` in subagents), `ZXC_RESIDENT_GENERATOR=0`, ZERO edits under `skills/blood-as-teacher/`.
> **Note**: `packages/skills/rx/` was previously consolidated into `rules/RX开发约定.md` and `rules/代码规范.md` (per `rules/文档分工.md`) and does not exist.

## Phase 1: Parallel Documentation & Drift-Test Sync (3 Disjoint Tracks)

- [x] **Track 1 (`Core Rules & Skill Doc Updater`, `--owns`: `SKILL.md`, `rules/代码规范.md`, `rules/RX开发约定.md`)**: sync `SKILL.md`, `rules/代码规范.md`, and `rules/RX开发约定.md` with `~scope/pkg`, `pkg.yaml` `prefixes`, `..N/`, `^<dir>/`, ZX `import prefix` / RX `<Prefix>`, 5-group import ordering, `barrel-local-exports-only` alignment, and blocking lint rules (`error[deep-relative-import]`, `prefix-shadow-conflict`, `unused-prefix`, `ambiguous-ancestor-prefix`).
- [x] **Track 2 (`Design Docs & Drift Test Updater`, `--owns`: `docs/zx_design_doc.md`, `docs/rx_design_doc.md`, `packages/test/tests/ergonomics/doc_examples_drift_test.ts`)**: update `docs/zx_design_doc.md` §5 and `docs/rx_design_doc.md` (`<Prefix>`, module paths, nesting/core tag tables), expand `FICTITIOUS_IMPORT_PATTERN` in `doc_examples_drift_test.ts`, and add multi-file `test('module path prefixes and ~scope/pkg examples validate against zxc', ...)` covering positive + negative fixtures (`deep-relative-import`, `unused-prefix`, `prefix-shadow-conflict`, `ambiguous-ancestor-prefix`).
- [x] **Track 3 (`Website 4-Locale Docs Updater`, `--owns`: `packages/website/content/docs/`)**: update `paths.md`, `cli.md`, `reference.md`, and `troubleshooting.md` across all 4 locales (`en`, `zh`, `ja`, `ko`) with `~scope/pkg` and the 4 path syntaxes, keeping user-facing doc boundary clean.

## Phase 2: Verification & Closeout

- [x] Kill all 3 subagents cleanly; verify `doc_examples_drift_test.ts` (direct node run + `zig build test-doc-examples -Doptimize=ReleaseSmall`) and `pnpm --filter @zxc/website typecheck` pass with 0 failures.
- [x] Check `docs/behavior_health_diagnosis.md`, check off `plan-661.md`, `[x] MP-6` + parent `[x] MP-1..6` in `docs/todos_self_hosted.md`, `[x] MP-6` in `docs/zx_module_path_prefixes_plan.md`, write `wave-661.md`, update `HANDOFF.md` (`Next Queue -> MVS-6`), pass `audit_wave.py --diagnosis-gate`, `check_repo_rules.py`, `test_repo_rules.py`, and `git diff --check`, commit & push.
