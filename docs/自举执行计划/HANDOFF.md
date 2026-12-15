# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w418-stage3/bin/zxc-bootstrap` (`12.21 MB`, `12,799,600 B`, `Segment __TEXT=12,590,704 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `6946b74295e253b38da1ba648491523eb8a41237210bb5bb2fd84f7f8f8b6e59`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-422.md](waves/wave-422.md)：完成 `H-lint-ssot-3`——CLI/诊断/全仓文档与测试统一更名为 `zxc format`（移除 `zxc fmt` 并补拒绝断言），瘦身 `scripts/format.mjs` 仅留 `.zig`/`.zon`、`package.json` 与 `lint-staged` 直调 `zxc format`，同步修复导入排序 `spacing` 诊断及配置诊断换行；`pnpm run format:check`、`test_repo_rules`（`32/32`）、5 套 lint/formatting 套件、`TIER1_VERIFY=PASS (12/12, 629.0s)`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **`H-lint-ssot-4`（紧接 `H-lint-ssot-3`，[方案](../zx_lint_single_source_of_truth_plan.md) §3.4）**：清空 `check_repo_rules.py` 与 `audit_wave.py` 全部平行 Python zray 规则（~530L）及重复越界正则，收敛为 `check_zxc_lint` 薄委托并更新单元测试与规范文档。
2. **`S4b` → `S5` → `S6`**：位置局部状态 `useState(initial)`/`useReducer`/`useMemo`（`{ key, capacity }` LRU）；`Parallel` effect 冲突判定、`createListener`/`useEffect`/`Emit`、`useRequest`/`useSignal`/`useDeadline`；`S6` 一次性迁移存量 `.store.rx`/`$store`/`setter`。
3. **后续全仓自举（`SH-0` → `SH-6` → `FS-1`..`FS-5`）**：按 [todos_self_hosted.md](../todos_self_hosted.md) 分阶段消除手写 Zig。
