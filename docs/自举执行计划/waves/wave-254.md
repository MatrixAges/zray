# Wave 254: P0 Strict Annotation-Free Lifecycle Model — Step B Pilot 3s (1-Arg Tagged-Union Extractors + `buffers` / `traversal` / `step_block_resume` Decoupling)

- **Date**: 2026-12-10
- **Promoted Stage0 Generator (Retained, Tier 1)**: `.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` (`w235-stage2`, `11.03 MB`, SHA-256 `cc9c6a819d3c3a795b0794832e1f320546a7ce6c21d980cff6a966f5cafc4351`)
- **Stage1 Built & Verified**: `.zig-cache/verification-tmp/w254-stage1/bin/zxc-bootstrap` (`10.89 MB`)
- **Wave Type**: Tier 1 fast-iteration P0 ownership cleanup wave (`PROD_ZIG NET = 0`, 4 effective groups, 15 new 1-arg extractor `.zx` files + 23 modified `.zx`/`.rx` files, no `stage0` promotion)

## 1. Scope & Changes (4 Effective Groups; Zero-Effect Attempts Cleanly Reverted)

1. **1-Arg Tagged-Union Extractors (`value_run.zx 1->0`, `guard_finish.rx 1->0`, `iteration/workflow/execute/advance.rx 3->0`, `parallel/execute/run.rx 3->0` — `-8` conflicts)**:
    - Because `Kind.TaggedUnion` carries 0 slots and `UnionMatch` payload bindings resolve as `Definition.Unknown`, inline `match` on tagged unions inside multi-argument adapters triggers `every: true` in `uniqueness/flow/body/reference.zx`, falsely poisoning all sibling input slots (`BaseInput` / `expressions` / `Parallel.Evaluation`).
    - Added 1-arg extractor `packages/genz/src/analysis/tasks/parallel/execute/pending/unwrap_value.zx` and called it from `value_run.zx`.
    - Added 3 1-arg extractors under `packages/genz/src/analysis/iteration/workflow/execute/destination/extract/{finish,skipped,guard}.zx` and called them from `destination/unwrap_{finish,skipped,guard}.zx`.
    - Added 11 1-arg extractors under `packages/genz/src/analysis/iteration/workflow/execute/continuation/extract/{init,guard_start,guard_finish,body_parameters,body_run,step,emit_finish,emit_result,emit_drain,exit_skipped,exit_outer}.zx` and called them from the 11 corresponding `continuation/unwrap_*.zx` modules.
2. **`packages/genz/src/analysis/iteration/buffers/graph.zx` & `deferred/eligible.zx` (`buffers/analyze.rx` `1 -> 0`)**:
    - Replaced `pending: in.source.roots` with `pending: copy(in.source.roots)` in `graph.zx` and `pending: in.roots` with `pending: copy(in.roots)` in `eligible.zx` before in-place DFS stack mutations.
3. **`packages/compiler/src/rx/analysis/program/statements/traversal/` (`advance.zx` `2 -> 0`)**:
    - Narrowed `LoopState.outcome` to `Outcome.Omit("scan")` in `workflow.zx`, dropped the duplicate `scan` field from `outcome` in `start_scan.zx`, `enter_loop.rx`, and `advance.zx` (also simplifying early returns in `advance.zx`), and reattached `scan: $ctx.enter_loop.scan` at the final return in `run.rx`.
4. **`packages/compiler/src/verification/execution/engine/vm/step_block_resume.zx` (`step_block.zx:36` `1 -> 0`)**:
    - Switched `f.returns.push(...)` to `copy(f.returns).push(...)` and `env: f.env` to `env: copy(f.env)` so `step_block_resume` does not mutate borrowed fields of `in.frame`.

- **Reverted Zero-Effect Experiments (Cleanly Restored Before Final Build & Verification)**:
    - `uniqueness/flow/body/writes.zx` + `memo/disk/const.zx` + `fingerprint/const.zx` + `returns_test.zig`: restricting `TransformKind.Map` writes had 0 impact on the 42-conflict census (`42 -> 42`) and failed the same-type `.map(...)[0]` contract test because `Transform` IR node types did not match the wrapped result.
    - 7 zero-effect local experiments (`graph/define.zx`, `apply/{advance_transfer.zx,finish_transfer.rx}`, `uniqueness/flow/solve/fixpoint_step.rx`, `{validation,signatures}/loop_step.rx`, `transforms/{complete.rx,prepare.zx,publish.zx}`, `pipeline/resume.zx`, and `resolving/tagged_union.zx`): reverted before final rebuild/census after confirming each left its target conflict count unchanged.

## 2. 4-Manifest `ZXC_CHECK_OWNERSHIP=1` Census (`42 -> 30`, `-12`, `-96.3%` vs `807` Baseline)

| Manifest    | Wave 253 | Wave 254 |   Delta |
| ----------- | -------: | -------: | ------: |
| `main`      |        9 |        9 |       0 |
| `execution` |       33 |       21 |     -12 |
| `io`        |        0 |        0 |       0 |
| `host`      |        0 |        0 |       0 |
| **Total**   |   **42** |   **30** | **-12** |

- **By File Extension**: `.zx` **`13`** (`16 -> 13`, `-3`), `.rx` **`17`** (`26 -> 17`, `-9`).
- **By Operation**: `mutating call` `22` (`34 -> 22`), `list update` `6`, `list.push` `2`, `list.pop` `0`.
- **By Reason**: `subsequent_ref` `15` (`24 -> 15`: `main 5`, `execution 10`), `borrowed_input` `10` (`11 -> 10`: `main 4`, `execution 6`), `shared_storage` `4` (`6 -> 4`: **`main 0`**, `execution 4`), `loop_capture` `1` (`main 0`, `execution 1`), `alias_binding` `0`.
- **Remaining 30 Conflicts Summary**:
    - **`main` (`9`)**: `resolving/{tagged_union,intersect,object,select}.zx` (`4`), `signature_next.rx` (`2`), `pipeline/resume.zx` (`1`), `transforms/complete.rx` (`1`), `contracts/advance.rx` (`1`).
    - **`execution` (`21`)**: `fulfill_call_body.rx` (`4`) + `fulfill_value.rx` (`1`) + `fulfill_call_tail.rx` (`1`) + `store/initializer/link_step.rx` (`1`); `arena/parameters.zx` (`4`) + `alias_borrowed.zx` (`1`) [blocked on `copy(u8[][])` SEGV]; `validation/loop_step.rx` (`1`), `signatures/loop_step.rx` (`1`), `prepare/flow/apply.rx` (`1`), `constraints/infer/mod_step.rx` (`1`), `resolve/apply_index.zx` (`1`), `graph/define.zx` (`1`), `result/apply/finish_transfer.rx` (`1`), `scope/bindings/prepare_scope.rx` (`1`), `uniqueness/flow/solve/fixpoint_step.rx` (`1`).

## 3. Verification Gates (`w254-stage1`)

- `scripts/smoke_stage1.py` (`main.json`, `-Dgenerated-partitions=4`, post-revert):
    - Run 1: `wall=8.12s`, `max_rss=248MB`, `bin=10.89MB` (`infer 1880ms, emit 3803ms, write 282ms`), `STAGE1_SMOKE=PASS`
    - Run 2: `wall=6.62s`, `max_rss=248MB`, `bin=10.89MB` (`infer 1890ms, emit 3811ms, write 280ms`), `STAGE1_SMOKE=PASS`
- `packages/test`: `zig build test-ownership-contracts test-stores -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w235-stage2` -> exited `0`.
- `packages/compiler`: `zig build test-rx test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w235-stage2` -> exited `0`.
- `packages/cli`: `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w235-stage2` -> exited `0`.
- `scripts/check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS`** (`PROD_ZIG NET=0`, `unref=0`).
