# Wave 255: P0 Strict Annotation-Free Lifecycle Model — Step B Pilot 3t (Fix `copy(u8[][])` Dangling Scratch Pointers & Clear `arena/parameters.zx` + `alias_borrowed.zx`)

- **Date**: 2026-12-10
- **Promoted Stage0 Generator (Retained, Tier 1)**: `.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` (`w235-stage2`, `11.03 MB`, SHA-256 `cc9c6a819d3c3a795b0794832e1f320546a7ce6c21d980cff6a966f5cafc4351`)
- **Stage1 Built & Verified**: `.zig-cache/verification-tmp/w255-stage1/bin/zxc-bootstrap` (`10.89 MB`)
- **Wave Type**: Tier 1 fast-iteration P0 bugfix & ownership cleanup wave (`PROD_ZIG NET = 0`, 4 modified `.zx`/`.rx` files, no `stage0` promotion)

## 1. Root Causes Fixed & Scope (4 Modified Files; Zero-Effect Attempts Cleanly Reverted)

1. **`arena/execute.rx` + `arena/parameters.zx` (`4 -> 0`, fixed Wave 240 `format_test` OOM SEGV `0x1034c76f9`)**:
    - `packages/genz/src/zx/module/execution/frame.zig` executes `arena/execute.rx` using a 512-byte stack buffer + temporary `scratch` arena (`defer scratch.deinit()`). Because `packages/genz/src/analysis/entry/public/arena/execute.rx` passed `borrow_text: true` to `publishFields`, strings freshly allocated by `copy(parameters.name)` stored dangling pointers into `frame.zig`'s temporary scratch allocator and crashed `style.format_test`'s `checkAllAllocationFailures` with `SIGSEGV`.
    - Switched `borrow_text: false` in `packages/genz/src/analysis/entry/public/arena/execute.rx` so `publishFields` copies entrypoint parameter names into durable `builder.nodes` (`self.allocator`), and wrapped all 4 `.with(0, ...)` targets (`name`, `value`, `default_value`, `comptime_parameter`) in `packages/genz/src/analysis/entry/public/arena/parameters.zx` with explicit `copy(...)`.
2. **`scope/bindings/alias_candidate.zx` + `scope/bindings/alias_borrowed.zx` (`1 -> 0`, cleared final `loop_capture`)**:
    - `packages/genz/src/zx/expressions/evaluate.zig` runs `scope/bindings/run.rx` on `self.expr_scratch` while `ScopeGuard.enter` stores `u.name` into `l.names` for downstream `BorrowingText` emission, so `alias_borrowed.zx` must keep its outer-slice `copied_names` loop rather than deep-copying `source.names`.
    - Replaced `target_name: u8[]` and `prev_name: u8[]` on `alias_candidate.zx`'s `Candidate` struct with pure scalar `src_idx: u64` (`0` slots) and looked up `prev_name` / `target_name` directly from `state.names` inside `alias_borrowed.zx`, eliminating the `iteration_value` alias without touching inner `u8[]` lifetimes.

- **Reverted Zero-Effect Experiments (Cleanly Restored Before Final Build & Verification)**:
    - Initial RX `<Else>` wrapping across `linking/run.rx`, `fulfill_{call,call_body,call_tail,call_stores,value}.rx`, `store/initializer/link_step.rx`, and `fixpoint_step.rx` + `fixpoint_detach.zx`, as well as `resolving/{intersect,select,finish,tagged_union}.zx`, had 0 impact on the remaining conflict count (`25 -> 25`) and were cleanly restored via `git checkout --` prior to final rebuild, smoke, census, and test verification.

## 2. 4-Manifest `ZXC_CHECK_OWNERSHIP=1` Census (`30 -> 25`, `-5`, `-96.9%` vs `807` Baseline)

| Manifest    | Wave 254 | Wave 255 |  Delta |
| ----------- | -------: | -------: | -----: |
| `main`      |        9 |        9 |      0 |
| `execution` |       21 |       16 |     -5 |
| `io`        |        0 |        0 |      0 |
| `host`      |        0 |        0 |      0 |
| **Total**   |   **30** |   **25** | **-5** |

- **By File Extension**: `.zx` **`7`**, `.rx` **`18`**.
- **By Operation**: `mutating call` `22`, `list.push` `2`, `list update` **`1`** (`6 -> 1`), `list.pop` `0`.
- **By Reason**: `subsequent_ref` `15` (`main 5`, `execution 10`), `borrowed_input` **`6`** (`10 -> 6`: `main 4`, `execution 2`), `shared_storage` `4` (`main 0`, `execution 4`), **`loop_capture` `0`** (`1 -> 0`), `alias_binding` `0`.
- **Remaining 25 Conflicts Summary**:
    - **`main` (`9`)**: `resolving/{tagged_union,intersect,object,select}.zx` (`4`), `signature_next.rx` (`2`), `pipeline/resume.zx` (`1`), `transforms/complete.rx` (`1`), `contracts/advance.rx` (`1`).
    - **`execution` (`16`)**: `fulfill_call_body.rx` (`4`) + `fulfill_value.rx` (`1`) + `fulfill_call_tail.rx` (`1`) + `store/initializer/link_step.rx` (`1`); `validation/loop_step.rx` (`1`), `signatures/loop_step.rx` (`1`), `prepare/flow/apply.rx` (`1`), `constraints/infer/mod_step.rx` (`1`), `resolve/apply_index.zx` (`1`), `graph/define.zx` (`1`), `result/apply/finish_transfer.rx` (`1`), `scope/bindings/prepare_scope.rx` (`1`), `uniqueness/flow/solve/fixpoint_step.rx` (`1`).

## 3. Verification Gates (`w255-stage1`)

- `scripts/smoke_stage1.py` (`main.json`, `-Dgenerated-partitions=4`, final Track A binary):
    - Run 1: `wall=8.18s`, `max_rss=247MB`, `bin=10.89MB` (`infer 1871ms, emit 3821ms, write 265ms`), `STAGE1_SMOKE=PASS`
    - Run 2: `wall=6.45s`, `max_rss=248MB`, `bin=10.89MB` (`infer 1835ms, emit 3766ms, write 271ms`), `STAGE1_SMOKE=PASS`
- `packages/compiler`: `zig build test-rx test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w235-stage2` -> exited `0` (including `style.format_test` `compilation frees all allocations at every failure point`).
- `packages/test`: `zig build test-ownership-contracts test-stores -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w235-stage2` -> exited `0`.
- `packages/cli`: `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=w235-stage2` -> exited `0`.
- `scripts/check_repo_rules.py --files --base HEAD --check-serve`: **`REPO_RULES=PASS`**.
- `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: **`AUDIT=PASS`** (`PROD_ZIG NET=+0`, `unref=0`).
