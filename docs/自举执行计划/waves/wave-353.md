# Wave 353: `docs/zx_generators_plan.md` §4 — G2 Evaluation Closeout (Deferred)

- **Date**: 2026-12-12
- **Reused Stage0 Generator**: `.zig-cache/verification-tmp/w350-stage3/bin/zxc-bootstrap` (`12.19 MB` / `12,783,312 B`, SHA-256 `211d96431134c93c756f2081641f969f127c62b102ae0a8c17d0d656a4982e57`)
- **Wave Type**: Documentation & empirical census evaluation closeout (`PROD_ZIG +0/-0 NET=0`, `MAX_SINGLE=+0`, `SEED_NET=+0`).

## 1. Post-G1 Generator Candidate Census & Manual Triage

- **4 Core Compiler Manifests Re-Measured (`main`, `execution`, `io`, `host`, using current `zxc-bootstrap`)**:
    - `G1 single-pass-list`: **`1`** (down `6 -> 1`; remaining entry `zx/modules/semantic_cache/fingerprint/compiled_context.zx:740` is an intentional insertion sort).
    - `G2 cursor-step`: **`163`** (`zx: 87`, `rx: 43`, `genz: 31`, `core: 2`), plus unchanged G0 baseline in `cli` (`14`) and `pkgs` (`0`).
    - `G2 incremental-machine`: **`24`** (`zx: 15`, `rx: 5`, `genz: 4`), plus unchanged G0 baseline in `cli` (`5`) and `pkgs` (`4`).
- **9-File Cross-Package Manual Classification**:
    1. `cli/compilation/cache/write_entries.zx`, `genz/analysis/consumer/read/step.zx`, `genz/analysis/iteration/result/apply/advance_read.zx`, `rx/dependency_graph/reference/tree/next.zx`: RX `<Loop>` step handlers returning optional step outputs so RX `<Call>` / `<If>` / I/O retains control. Not pure ZX `Cursor<T>` streams.
    2. `core/bytes/index/claim.zx`, `zx/ownership/layout/project/ensure.zx`: hash-index insertion / growth phase transitions, not sequential iterators.
    3. `zx/ownership/runtime/execute/branches/binary.zx`, `rx/analysis/gateway/routes/conflicts.zx`, `genz/analysis/uniqueness/sites/classify/push_repeated.zx`: explicit abstract-interpretation work stacks, early-exit overlap scans, and fixed-count slice padding.

## 2. Decision & Next Stage

- Recorded formal **暂缓实施（Defer）** decision in [docs/zx_generators_plan.md](file:///Users/xwd/Documents/MatrixAges/zxc/docs/zx_generators_plan.md) §4.1, ticked `G2 评估 [x]` and closed the active generator track in [docs/todos_self_hosted.md](file:///Users/xwd/Documents/MatrixAges/zxc/docs/todos_self_hosted.md), reserving remaining `13.00 MB` binary headroom (`12.22 MB`, `0.78 MB` margin) for higher-value architecture work: **[docs/zx_state_hooks_plan.md](file:///Users/xwd/Documents/MatrixAges/zxc/docs/zx_state_hooks_plan.md) S0 -> S6** followed by **`SH-Phase 0..5.2`**.
- **Verification**: `test_repo_rules.py` (`26/26 OK`), `REPO_RULES=PASS`, `AUDIT=PASS` (`PROD_ZIG +0/-0 NET=0`). (Per `AGENTS.md`, doc-only evaluation waves omit redundant compiler rebuilds and benchmarks.)
