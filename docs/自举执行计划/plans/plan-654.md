# Plan 654: `[x] DX-79` Bounds Stepping Core Unification & Readonly `Alias[]` `MutWrite` Fix + `[x] DX-80` `mut` Docs & `ReleaseFast` Alignment

> **Mode**: Manual `/goal`, `CODEX_DELEGATION=off` (built-in `invoke_subagent` with `Model="Gemini Hydrogen (High)"`, `Workspace="inherit"`, 3 strictly disjoint tracks), `AR-31` strict separation (ZERO edits under `skills/blood-as-teacher/`).
> **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w653-stage3/bin/zxc-bootstrap` (`14,950,224 B` / `14.26 MiB`, `SHA-256 26e29add7143027b5e95b02e9ff568382501d7de219cdf842b4a03ad75c690fd`)

## Parallel Tracks (Strictly Disjoint `--owns`)

### Track 1 (`Bounds Stepping Unifier` — `DX-79(1),(3)`)

**`--owns`**: `packages/genz/src/analysis/bounds/`

- [x] Add pure-type `bound_step_types.zx` (`KnownBound`, `PreparedTarget`, `StepAction`, `StepDecision`, `StepCoreInput`) with zero functions and zero reverse imports.
- [x] Add pure `bound_step_core.zx` (`354L <= 360L`, zero `witness -> solver` cycles) unifying scalar + projected stepping (`Prepare`/`Finish`, `stepUnary`, `projectKey`, `condKey`/`condAssume(Match)`, `binaryBound`, `FollowLessVar`).
- [x] Refactor `upper_step.zx` (`319L`) and `witness_step.zx` (`326L`) as thin adapters over `bound_step_core.zx` (folding `lookupFactUpper`/`directFactUpper`/`checkDirectFact`, removing `pushOp` fake `loop`).
- [x] Remove single-iteration fake `loop` in `cond_assume.zx` (`pushSlot`) via a native `mut` helper `writeSlot` (without touching real loop in `invariant_preserves.zx:54`).
- [x] Delete absorbed files (`upper_step_projected.zx`, `witness_step_projected.zx`, `try_follow_less_var.zx`, `lookup_fact_upper.zx`, `witness_direct_upper.zx`) and confirm `./zig-out/bin/zxc format --write` + `lint` clean (`<= 360L`, zero comments).

### Track 2 (`Uniqueness MutWrite Fixer` — `DX-79(2)`)

**`--owns`**: `packages/genz/src/analysis/uniqueness/flow/body/writes.zx`, `packages/test/tests/ownership/mut_lowering_test.zig`

- [x] Fix `ExpressionKind.MutWrite` in `packages/genz/src/analysis/uniqueness/flow/body/writes.zx` via private `mutWriteRoots` (reusing `../../order/place_step`, unwrapping `layout.unwrapped[base_type]`) so backing-buffer write roots are emitted only through `Index` (`Kind.List`/`Kind.AlignedSlice`) or Map `MutProject`, while plain field/variable rebinding emits zero write roots.
- [x] Add positive and negative `ownership-conflict` / `ownership` tests in `packages/test/tests/ownership/mut_lowering_test.zig` covering outer-loop-captured readonly slice forwarding in `mut` helpers (`Alias[]`, `Alias[]?`, `step_ctx`, disjoint struct fields) vs genuine `.push`/`s.xs[i] = v`/`MutProject`/overlapping borrows.
- [x] Verify `./zig-out/bin/zxc format --write` + `lint` on `writes.zx`, `zig ast-check` on `mut_lowering_test.zig`, and `git diff --check`.

### Track 3 (`Docs & Test Build Aligner` — `DX-80`)

**`--owns`**: `SKILL.md`, `rules/代码规范.md`, `packages/test/build.zig`, `packages/test/build/`

- [x] Update `SKILL.md` (`### 2.5` & `### 2.9`) with accurate `mut` binding/parameter/projection guidance (`List`/`FixedArray`/`AlignedSlice`/`Map ?? default`), `E1..E5` boundaries, and explicit ban on single-iteration fake `loop({ ..., done: false })` workarounds.
- [x] Update `rules/代码规范.md` with concise `mut` semantics, minimal `FixedArray`/`List` examples, `E1..E5` boundaries, and fake-`loop` prohibition.
- [x] Align `.strip = if (optimize == .safe or optimize == .fast) true else null` across `packages/test/build.zig` (32 occurrences), `packages/test/build/consolidate.zig:14`, and 45 `packages/test/build/*.zig` files (`+0` net lines) and verify `zig ast-check` + `zig build test-bounds-proof -Doptimize=ReleaseFast` (`PASS`, zero SEGV).

## Orchestrator Serial Verification & Closeout Checklist

- [x] Kill all 3 subagents immediately on completion; check `zxc lint`/`format --check`, `zig ast-check`, `git diff --check`, ZERO edits under `skills/blood-as-teacher/`
- [x] Pre-bootstrap tests with `w653-stage3`: `test-bounds-proof`, `test-ownership-contracts`, `test-standard-compress` (`-j1`) plus `zig build test-bounds-proof -Doptimize=ReleaseFast` (`1m35s`, zero SEGV)
- [x] Monolithic ReleaseSmall 3-stage `w654-stage1..3` (`-Dgenerated-partitions=0`, `--max-rss-mb 12288`, `stage2 == stage3` = `14,950,224 B`, `SHA-256 e1c2baf2bc8a0f62a63109763ac4f6891264ac3ec0dfab285cdf91b14d57918a`)
- [x] Empirical `ReleaseFast` `-Dgenerated-partitions=4` evaluation (`136.83s`, `2.16 GiB` zig RSS < `8192 MB`), aligned `defaultGeneratedPartitions` for `.fast` across 5 `build.zig` files, and rebuilt default root `./zig-out/bin/zxc` (`30,807,968 B`, `80.29s`, `2.15 GiB` zig RSS)
- [x] Full serial verification matrix (`packages/{compiler,pkgs,cli}`, all 14 `packages/test` steps including `test-doc-examples`) + 3x idle `smoke_stage1.py` (`10.00s/252MB`, `10.05s/252MB`, `10.08s/252MB`)
- [x] Health check date (`2026-12-27 11:03`), `audit_wave.py`, `check_repo_rules.py`, `test_repo_rules.py` BEFORE cache pruning; finalize docs (`[x] DX-79`, `[x] DX-80`, `wave-654.md`, `HANDOFF.md`), clean old stages/caches, commit (`feat(genz,compiler,build): ...`) & push
