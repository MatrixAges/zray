# Plan 678 (`DX-90`): Multi-Issue Style/Naming Lint, Actionable `null` Diagnostic & `cli/profile/json_escape.zx` Removal

## Phase A: Three Parallel Strictly Disjoint Implementation Tracks

- [x] Track A (`--owns`: `packages/lint/src/syntax/style/{model,header,children,statement,expression,walk}.zx`, `packages/lint/src/source/{model.zx,style_report.zx,entry.rx}`, `packages/compiler/src/zx/frontend/syntax/program/order/{document_model.zx,document_finding.zx,document.rx}`, `packages/compiler/src/zx/frontend/module_result.zig`, `packages/compiler/src/root.zig`, `packages/cli/src/cli/{lint/{model.zx,source.zig,source/run.rx,source/issue_text.zx},rx/preparation/project.zig,library/analyze.zig}`): Collect and stably sort/dedup ALL style & naming `Issue[]` across header and body without short-circuiting, expose multi-issue `checkAll`/`lintAndFormatAll` alongside backward-compatible single-diagnostic helpers, and render all issues in both single-file `zxc lint` and `--semantic` mode.
- [x] Track B (`--owns`: `packages/compiler/src/zx/analysis/analyzer/expressions/none.zx`, `packages/test/tests/language/expressions/tasks/analysis/rejection_test.zig`, `packages/test/tests/semantic_lint/options_test.ts`): Improve `none.zx:27` diagnostic with actionable `: T?` / guard guidance, update `rejection_test.zig:35`, and add multi-issue single-file, nested branch/lambda/bullet-list, and `--semantic` lint tests in `options_test.ts`.
- [x] Track C (`--owns`: `packages/cli/src/cli/compilation/cache/test_verdict/codec.zx`, `packages/cli/src/cli/test_runner/render.zx`, `packages/cli/src/cli/profile/{index.zx,json_escape.zx}`): Upgrade `test_verdict/codec.zx` and `test_runner/render.zx` to `std:json` (`json.encode` / `json.tryDecode`), remove `quote` re-export from `profile/index.zx`, and physically delete `packages/cli/src/cli/profile/json_escape.zx`.

## Phase B: Pilot Build, Targeted Verification & Three-Stage Fixed Point

- [x] Format, lint, and verify `<= 360` lines / zero comments on all touched `.zx`/`.rx` files.
- [x] Build `w678-stage1` (`ReleaseSmall -Dgenerated-partitions=0`) from pinned `w677r-stage3`, build `./zig-out/bin/zxc` (`ReleaseFast`), and run `options_test.ts` (`8/8`), `pitfalls_test.ts` (`47/47`), `inspect_profile_test.ts` (`6/6`), `policy_test.ts` (`4/4`), `bt9_test_tier_test.ts` (`4/4`), `packages/compiler` tests, `test-shortcut-lint`, and `test-zx-tasks-analysis`.
- [x] Build `w678b-stage2` === `w678b-stage3` (`ReleaseSmall -Dgenerated-partitions=0`, `16,017,376 B` / `15.28 MiB`, SHA-256 `a929e54853894e4e06b114127ef3b009fdfa0e2ccbe33df86dc28f964d00fe25`), pass 3x idle `smoke_stage1.py --bin` (`10.92s/264MB`, `10.90s/262MB`, `10.86s/262MB`), resolve pre-existing `source/entry.rx` barrel imports via `packages/lint/src/{spacing,syntax}/index.zx`, promote `w678b-stage3` in `.zig-cache/.cleanup-keep`, rebuild final `./zig-out/bin/zxc`, and re-verify `options_test.ts` (`8/8`), `barrel_test.ts` (`8/8`), & `bt9_test_tier_test.ts` (`4/4`).

## Phase C: Audits & Final Closeout

- [x] Check `AGENTS.md` line 10 patrol timestamp, update `todos_self_hosted.md` (`[x] DX-90`, zero `Wave` refs), write `wave-678.md`, update `HANDOFF.md`, and run `AUDIT=PASS` / `REPO_RULES=PASS` (`unref == 0`) before committing & pushing cleanly to `origin/master`.
