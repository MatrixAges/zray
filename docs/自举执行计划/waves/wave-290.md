# Wave 290: Behavior Health Monitor Remediation, `.zig-cache` Cleanup & `F1` Hot-Path Table Audit Closure

- **Date**: 2026-12-11
- **Promoted Stage0 Generator Used**: `.zig-cache/verification-tmp/w280-stage3/bin/zxc-bootstrap` (`11.27 MB`, SHA-256 `6dd435e5ef7978935ad69254d3daa2562dcfae15aa357d9a90be90b363f7287a`)
- **Wave Type**: Behavior health monitor remediation ([behavior_health_diagnosis.md](../../behavior_health_diagnosis.md) `2026-12-11 08:48`) + `docs/zx_low_hanging_cleanup_plan.md` `F1` hot-path closure (`PROD_ZIG +0/-0 NET=+0`, `MAX_SINGLE=+0`, `SEED_NET=0`, `unref=0`)

## 1. Monitor Remediation Summary

1. **Section 5 Performance Telemetry Backfill ([perf_rss_100x_diagnosis.md](../../perf_rss_100x_diagnosis.md))**:
    - Backfilled **Wave 281–290** verified rows into Section 5 using strict single-parenthesis column-1 format so `insert.ts` / `parse_docs.ts` tracks every completed wave cleanly.
2. **Todo Reconciliation ([todos_self_hosted.md](../../todos_self_hosted.md))**:
    - Ticked `[x]` on the Wave 286 `F1` pilot item (`hardware/construction/dag` + `pkgs/workspace/edges`) and the `F1` completion item after evaluating the remaining hot-path probe tables.
3. **Cache Hygiene Cleanup**:
    - Ran `python3 scripts/clean_build_artifacts.py --apply` via `run_bounded.py`, scanning `35` Zig cache directories, pruning stale cache buckets (`packages/test`: `133,646` `z/` entries, `packages/cli`: `84,879` `z/` entries, `packages/compiler`: `86,416` `z/` entries, `packages/pkgs`: `1,637` `z/` entries), reclaiming **`+17.02 GiB`** (`779.49 GiB` free), and keeping `.zig-cache/verification-tmp/w280-stage3/bin/zxc-bootstrap` intact.

## 2. `F1` Hot-Path Table Evaluation & Closure (`docs/zx_low_hanging_cleanup_plan.md`)

Evaluated all `5` remaining hot-path probe sites against built-in `Map`/`Set` semantics and documented explicit preservation rationales inline and in `docs/zx_low_hanging_cleanup_plan.md` §F1 item 6:

- `packages/genz/src/analysis/uniqueness/sites/{grow_buckets,record_frame}.zx`: already deleted physically during Wave 279 topological heap reduction (`720ef5799`); nothing remains to migrate.
- [rechain.zx](../../../packages/compiler/src/zx/analysis/semantic/types/index/rechain.zx): **preserved** — intrusive multi-map hash-chain (`buckets` + `next_in_bucket` + `hashes`) storing multiple distinct type rows per `u64` hash bucket; built-in unique-key `Map` cannot represent hash-collision chains without per-bucket list allocations.
- [memo/table/position.zx](../../../packages/genz/src/analysis/uniqueness/memo/table/position.zx) (& `batch/slot.zx`): **preserved** — `32`-byte raw SHA-256 `u8[]` digest keys packed sequentially into a flat `keys: u8[]` arena and probed via zero-copy `memory.borrowU8Range` + `bytes.equals` (`Map` only supports scalar/`string` keys; converting raw digests to heap `string` slices on the memo hot path would break zero-copy and inflate RSS).
- [updates/pending/position.zx](../../../packages/genz/src/analysis/uniqueness/function/updates/pending/position.zx): **preserved** — `65+`-bit composite `(row: u64, slot: u64, output: bool)` tuple key with a zero-alloc linear scan fast path when `updates.length < index_threshold (8)` (`buckets = []`; built-in `Map` has no multi-field key support).
- Ticked `[x]` on `F1` completion in both `docs/zx_low_hanging_cleanup_plan.md` and `docs/todos_self_hosted.md`.

## 3. Verification (`w290-stage1`)

- **Build & Smoke (`-Dstage0=w280-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`, `ZXC_RESIDENT_GENERATOR=0`)**:
    - `w290-stage1`: **`wall=10.43s, max_rss=253MB, bin=11.30MB`** (`infer=4956ms, emit=4199ms, write=273ms`, **`STAGE1_SMOKE=PASS`**).
- **Formatting, Lint & Sanity Regressions**:
    - `zxc fmt --check` & `zxc lint` on all `3` updated hot-path `.zx` files: `0` errors.
    - `packages/compiler` (`test-rx`, `test`) and `packages/test` (`test-ownership-contracts`): exited `0`.
    - `scripts/check_repo_rules.py --files --base HEAD --check-serve` (`REPO_RULES=PASS`) and `audit_wave.py --base HEAD --diagnosis-gate --check-serve` (`AUDIT=PASS`).
