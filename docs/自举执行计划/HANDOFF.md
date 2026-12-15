# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w418-stage3/bin/zxc-bootstrap` (`12.21 MB`, `12,799,600 B`, `Segment __TEXT=12,590,704 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `6946b74295e253b38da1ba648491523eb8a41237210bb5bb2fd84f7f8f8b6e59`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-420.md](waves/wave-420.md)：完成 `H-lint-ssot-1`——抽离 `cli/lint/barrel.zig` 并新增 `policy.zig` 统一覆盖单文件、`--semantic`、`--workspace` 全模式，补齐 `.d.zx` `ref` 顺序与 `.state.zx` 支持、清理 2 处核心微包装并新增 `policy_test.ts`，9 核心目录 `zxc lint --no-comments` 16s 零报错、`test-semantic-lint`+`test-shortcut-lint` 109/109、`TIER1_VERIFY=PASS (12/12, 624.6s)`、`AUDIT=PASS`。

## Next Queue

1. **`H-lint-ssot-2`（紧接 `H-lint-ssot-1`，[方案](../zx_lint_single_source_of_truth_plan.md) §3.2）**：放开 `zxc lint --workspace --report-unreferenced` 并在 `zxc`/`zxc-bootstrap` 提供原生多清单并集未引用报告；物理 `git rm scripts/report_unreferenced.py` 并删除 `audit_wave.py` `check_unreferenced_new_rxzx` 与 `check_micro_wrappers`。
2. **`H-lint-ssot-3` → `H-lint-ssot-4`**：统一更名为 `zxc format`（移除 `zxc fmt`、清理 `format.mjs` `.zx`/`.rx` 分支与全仓文档/测试）→ 清空 `check_repo_rules.py` 与 `audit_wave.py` 平行 Python zray 规则并收敛为 `zxc` 薄委托。
3. **`S4b` → `S5` → `S6`**：位置局部状态 `useState(initial)`/`useReducer`/`useMemo`（`{ key, capacity }` LRU）；`Parallel` effect 冲突判定、`createListener`/`useEffect`/`Emit`、`useRequest`/`useSignal`/`useDeadline`；`S6` 一次性迁移存量 `.store.rx`/`$store`/`setter`。
4. **后续全仓自举（`SH-0` → `SH-6` → `FS-1`..`FS-5`）**：按 [todos_self_hosted.md](../todos_self_hosted.md) 分阶段消除手写 Zig。
