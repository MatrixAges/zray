# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w418-stage3/bin/zxc-bootstrap` (`12.21 MB`, `12,799,600 B`, `Segment __TEXT=12,590,704 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `6946b74295e253b38da1ba648491523eb8a41237210bb5bb2fd84f7f8f8b6e59`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-421.md](waves/wave-421.md)：完成 `H-lint-ssot-2`——实现 `unreferenced.zig` 共享并集归一、原生 `zxc-bootstrap --report-unreferenced`（7 清单全仓 `files=0 exports=0`）与 `zxc lint --workspace/--semantic --report-unreferenced` + `zxc report-unreferenced`，物理删除 `scripts/report_unreferenced.py` 与 `audit_wave.py` 文本猜测，新增 `unreferenced_test.ts`（`115/115` lint、`32/32` repo rules、`TIER1_VERIFY=PASS (12/12, 620.1s)`、`AUDIT=PASS`）。

## Next Queue

1. **`H-lint-ssot-3`（紧接 `H-lint-ssot-2`，[方案](../zx_lint_single_source_of_truth_plan.md) §3.3）**：格式化统一更名为 `zxc format`（移除 `zxc fmt`），从 `scripts/format.mjs` 移除 `.zx`/`.rx` 分支仅留 `.zig`/`.zon`，更新 `package.json` `lint-staged`/`format*`、全仓测试与全部用户/内部文档。
2. **`H-lint-ssot-4`**：清空 `check_repo_rules.py` 与 `audit_wave.py` 全部平行 Python zray 规则与重复越界正则，收敛为 `check_zxc_lint` 薄委托。
3. **`S4b` → `S5` → `S6`**：位置局部状态 `useState(initial)`/`useReducer`/`useMemo`（`{ key, capacity }` LRU）；`Parallel` effect 冲突判定、`createListener`/`useEffect`/`Emit`、`useRequest`/`useSignal`/`useDeadline`；`S6` 一次性迁移存量 `.store.rx`/`$store`/`setter`。
4. **后续全仓自举（`SH-0` → `SH-6` → `FS-1`..`FS-5`）**：按 [todos_self_hosted.md](../todos_self_hosted.md) 分阶段消除手写 Zig。
