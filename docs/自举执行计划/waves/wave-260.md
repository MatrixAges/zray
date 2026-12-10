# Wave 260: P0 Strict Annotation-Free Lifecycle Model — Mechanism 2 Closure (`qualify.zx` `out_held` + `loop_copy` Multi-Slot Alias Return Tightening)

- **Date**: 2026-12-10
- **Stage0 Used**: `w259-stage3` (`10.75 MB`, SHA-256 `e134f1d6...`) -> validated with rebuilt `w260-stage1` (`10.80 MB`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)
- **Result**: Closed **P0 Mechanism 2** (`[x]` in `docs/todos_self_hosted.md`), clearing both cross-call borrowed-return aliasing and cross-call/literal internally-aliased multi-slot return aliasing across all 6 workspace manifests (`[ownership-audit] total=0`).

## 1. Key Changes

1. **Piece 1 — Cross-Call Borrowed Return Soundness (`qualify.zx` + `Body.out_held`)**:
    - `packages/genz/src/analysis/uniqueness/function/levels/model.zx`, `packages/genz/src/zx/uniqueness/program/visits.zig`: added `out_held: u32[][]` to `Body` (`+1` production Zig line, `0` seed Zig change).
    - `packages/genz/src/analysis/uniqueness/function/transfer/{call_held_slots,cached_transfer,reference_step}.zx` (new), `qualify.zx`, `build.zx`: propagated callee `out_held` CSR bits (filtered by `>= shallow_edge_bit`) and fallback `held` into `ExpressionKind.Call` transfer qualification with `O(1)` bitset memoization so returning a borrowed argument/field prevents exclusive transfer when the source root remains live or shared.
2. **Piece 2 — Multi-Slot Return Alias Audit (`loop_copy` + `slot_origin.zx`)**:
    - `packages/genz/src/analysis/loop_copy/{control_bindings,local_bindings,step_slot,slot_origin,return_candidates,function_return_aliases,return_aliases,call_return_aliased,append_warnings,analyze,collect_body,inspect_expr,inspect_call}.zx`: audited callee return sites to detect internally aliased multi-slot aggregates (e.g., `return { a: x, b: x }` or chained bindings) and reject exclusive mutations on aliased fields/bindings unless copied via `copy(...)`, with lazy fast paths keeping pre-inline analysis overhead negligible; `slot_origin.zx` skips empty `List`/`Map` literals (`expressions.rhs[rhs_i] == 0`).
3. **Workspace Conflict Cleanup (`207 -> 0` `main.json`, `26 -> 0` `execution.json`)**:
    - Resolved newly exposed cross-call borrowed-return and multi-slot aliasing sites across `packages/genz/src/analysis/{host,iteration}/**` (including `result_input.zx` `history: copy(history)` and `skipped_result.rx` branch ordering) and `packages/compiler/src/{zx,library/admission,rx/analysis/project/constraints/infer}/**`.
4. **Tests**:
    - `packages/test/tests/ownership/returns_test.zig`: added 2 end-to-end tests (`cross-call borrowed return conflict is rejected while last-use move, read-before-call, and disjoint field succeed` and `internally aliased multi-slot return conflicts are rejected with zero false positives`).

## 2. Verified Metrics, Regressions & Line Audit

- **`smoke_stage1.py` (`w260-stage1`)**: `wall=9.59s, max_rss=236MB, bin=10.80MB` (`infer 4573ms, emit 3735ms, write 275ms`), `STAGE1_SMOKE=PASS`.
- **Full Targeted Regression Matrix (`-Dstage0=w260-stage1`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - `packages/compiler`: `zig build test-rx test` -> `exit 0` (`main.json` & `execution.json` `[ownership-audit] total=0`).
    - `packages/test`: `zig build test-ownership-contracts test-loop-string-copy test-map-set test-rx-state-app` -> `exit 0` (`ownership-contracts` `134/134`, `rx-state-app` `8/8`).
    - `packages/cli`: `zig build` & `zig build test test-stores` -> `exit 0`.
    - `packages/pkgs`: `zig build` -> `exit 0`.
    - `zxc check` CLI probes (`borrowed_ret.zx`, `alias_ret.zx`): both exited `1` with `error[ownership-conflict]` (`CLI_PROBES=PASS`).
- **Line & Rule Audits**:
    - `总非测试 Zig 净增行数` (`visits.zig`): `+1` line (`单文件最大 Zig 净增 = +1 <= 50`); `seed Zig 净变 = 0`.
    - `scripts/check_repo_rules.py --files --base HEAD --check-serve`: `REPO_RULES=PASS`.
    - `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`: `AUDIT=PASS` (`MAX_SINGLE=+1 <= 50`, `SEED_NET=+0`, `unref=0`, `extra_wt=0`, `serve_procs=0`, `zig_procs=0`).
