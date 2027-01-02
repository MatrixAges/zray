# Wave 737 Plan — Close `DX-146`, `DX-147`, `DX-142` (fold + docs), and `DX-143` (`std/bitset` + `kit` narrowing cleanup)

## Preconditions

- Pinned `stage0`: `.zig-cache/verification-tmp/w736-stage3/bin/zxc-bootstrap` (`17,051,648 B`, SHA-256 `130fd2aed6dc52bd58ba396b58347aeeaecb04f189bb1ce102a462d7c67d21c8`).
- Clean worktree on `master`; 0 worktrees; strictly `Workspace="inherit"`, `Model="Gemini Hydrogen (High)"`.
- Subagents are forbidden from running `zig build`, `zxc build`, `zxc-bootstrap`, or global `zxc format --write`. Never touch `packages/website/`.

## Concurrent Implementation Tracks (Disjoint `--owns`)

### Track A — `DX-146` + `DX-142` fold + internal docs

- `--owns`: `scripts/smoke_stage1.py`, `scripts/test_repo_rules.py`, `packages/compiler/src/zx/analysis/analyzer/expressions/unsigned_narrow_{lookup,bound,peel,push,field,scalar,upper_bound}.zx`, `SKILL.md`, `rules/代码规范.md`
- [x] `DX-146`: Prioritize explicit `smoke_stage1[<profile>]` tags and primary clauses in `scripts/smoke_stage1.py` (`classify_wave_profile`), add mixed mono/part regression tests in `scripts/test_repo_rules.py`.
- [x] `DX-142` fold: Move `lookupLoopBound`, `peelCapture`, `pushChild` into `unsigned_narrow_lookup.zx` as named `export function`s, update callers in `unsigned_narrow_{field,scalar,upper_bound}.zx`, and delete `unsigned_narrow_{bound,peel,push}.zx`.
- [x] `DX-142` internal docs: Update `SKILL.md` and `rules/代码规范.md` to document multiple named `export function`s alongside optional `export default function`.

### Track B — `DX-147` (`source_signature` deduplication & diagnostics)

- `--owns`: `packages/compiler/src/zx/analysis/analyzer/module/privates/{check_name,resolve,resolve_one,check_signature,index}.zx`, `packages/compiler/src/zx/modules/source_signature/{declarations.rx,default_signature.rx,cursor_step.rx,exported_functions.zx,model.zx}`, `packages/compiler/tests/modules/negative_test.zig`
- [x] Unify `privates/check_name.zx` with `exported: bool` (`"exported function"` vs `"private function"` wording), update `privates/resolve.zx`, export `checkName` and `resolveOne` in `privates/index.zx`.
- [x] Update `privates/{resolve_one,check_signature}.zx` for exported named function rules and rewrite `source_signature/exported_functions.zx` to reuse `checkName` + `resolveOne`.
- [x] Converge `source_signature/declarations.rx` via `default_signature.rx` and `cursor_step.rx` into one downstream pipeline; add negative tests in `packages/compiler/tests/modules/negative_test.zig`.

### Track C — `DX-143` (`std/bitset` + `kit` narrowing cleanup)

- `--owns`: `packages/std/src/bitset/`, `packages/kit/src/`
- [x] Audit all `integers.narrow*` and provable `.try_u*.or_zero` sites across `packages/std/src/bitset/` and `packages/kit/src/`, removing provable narrowing calls while keeping unprovable paths fail-closed.
- [x] Remove unused `import integers from "std:integer"` imports and format/lint owned files.

## Serial Verification & Closure (Main Agent Only)

- [x] Kill all subagents, run `python3 scripts/test_repo_rules.py`, and confirm `wave-735.md` classifies as `release-small-mono`.
- [x] Run `packages/compiler` tests, root `zig build`, `packages/cli` tests, `packages/test` suites (`test-standard-bitset`, `test-kit-persistent`, `test-kit-pilot`, `test-kit-text`, `test-ergonomics`, `test-semantic-lint`, `test-ownership-contracts`), and `doc_examples_drift_test.ts`.
- [x] Rebuild monolithic `stage1` (`ReleaseSmall -Dgenerated-partitions=0 -Dstage0=.../w736-stage3/bin/zxc-bootstrap`), run 3× idle `smoke_stage1.py --profile release-small-mono` (record median wall/emit/RSS), and run `--report-unreferenced --workspace --fail-on-findings`.
- [x] Update `docs/todos_self_hosted.md` (`[x] DX-142`, `[x] DX-143`, `[x] DX-146`, `[x] DX-147`), write `wave-737.md`, update `HANDOFF.md`, pass `check_repo_rules.py` & `audit_wave.py --wave-gate`, commit (`feat(...)`), and push `origin/master`.
