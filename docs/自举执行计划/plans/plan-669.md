# Plan 669 — `PW-4`: Documentation Sync & Drift Test Closure

> Reference: `docs/zx_provider_wrapping_layers_plan.md` (`PW-4`), `PW-1` (`d59346977`), `PW-2` (`8ec2618de`), `PW-3` (`6597e0f01`).
> Pinned `stage0`: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w668-stage3/bin/zxc-bootstrap` (`15,196,560 B` / `14.49 MiB`, `SHA-256 4e6a36a5abdb53f43a3d4b858dfee0db31d8350b82ae5943bf3d86075ff5cd9f`).

## Parallel Tracks (`--owns` Strictly Disjoint, `Model="Gemini Hydrogen (High)"`, `Workspace="inherit"`)

- [x] **Track A (`Repo Norms & Design Docs Sync`)**:
    - `--owns`: `SKILL.md`, `rules/代码规范.md`, `rules/RX开发约定.md`, `docs/zx_design_doc.md`, `docs/rx_design_doc.md`, `docs/zx_state_hooks_plan.md`, `docs/blood_as_teacher.md`.
    - Sync container `<Provider>...</Provider>`, `capability="cap.method"`, onion stacking vs truncation override, `<Provider ... args={{ ... }}>`, ZX `(in: Input, ctx: Context)` / `(in: Input, { ... }: Context)`, `useEffect` lexical inheritance, and `TestTier` order-preserving `provider_bindings_digest`.
- [x] **Track B (`Website 4-Locale Docs Sync`)**:
    - `--owns`: `packages/website/content/docs/{en,zh,ja,ko}/{state,reference,zx_reference}.md`.
    - Sync user-facing documentation across all 4 locales (`state.md`, `reference.md`, `zx_reference.md`) strictly following `rules/文档分工.md` (zero internal repo paths, Zig build commands, wave/plan IDs, or internal tests) with `zxc`-verified standalone `zx`/`rx` examples.
- [x] **Track C (`Drift Test Suite Author`)**:
    - `--owns`: `packages/test/tests/ergonomics/doc_examples_drift_test.ts`.
    - Add 4th test `container Provider wrapping layers and ZX Context examples validate against zxc` covering positive multi-file `.zx`/`.rx` validation (`format --check`, `check --project`, `lint --no-comments`) and 10 negative diagnostic cases.

## Verification & Closeout Checklist (Serial Main Agent Execution)

- [x] Kill all 3 subagents immediately upon completion.
- [x] Run `node packages/test/tests/ergonomics/doc_examples_drift_test.ts ./zig-out/bin/zxc .` (`pass 4`, `fail 0`, balanced `website: { en, zh, ja, ko }`).
- [x] Verify newly added ZX/RX fenced examples in `SKILL.md`, `docs/zx_state_hooks_plan.md`, and `docs/blood_as_teacher.md` in an ephemeral temp directory via `./zig-out/bin/zxc` (`format --check`, `lint --no-comments`, `check`), then remove temp directory.
- [x] Check off `PW-4` and `PW-1..4` in `docs/todos_self_hosted.md`, write concise `docs/自举执行计划/waves/wave-669.md` (`12–20` lines), update `docs/自举执行计划/HANDOFF.md` (`<= 35` lines, next queue #1 = `[ ] DX-85`), and mark `plan-669.md` `[x]`.
- [x] Run `audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-bin .../w668-stage3/bin/zxc-bootstrap`, `scripts/check_repo_rules.py`, and `python3 -m unittest scripts/test_repo_rules.py`.
- [x] Full workspace `git add -A`, commit (`feat(docs): ...`, zero `Wave`/`wave`), push cleanly (`UNPUSHED=0`), and hand back to Plan Mode for `Plan 670` (`[ ] DX-85`).
