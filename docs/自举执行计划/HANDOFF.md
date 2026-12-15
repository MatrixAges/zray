# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w418-stage3/bin/zxc-bootstrap` (`12.21 MB`, `12,799,600 B`, `Segment __TEXT=12,590,704 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `6946b74295e253b38da1ba648491523eb8a41237210bb5bb2fd84f7f8f8b6e59`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-423.md](waves/wave-423.md)：完成 `H-lint-ssot-4`（`H-lint-ssot-1..4` 全线收官）——删除 `check_repo_rules.py` 6 组平行 Python zray 规则及两脚本重复越界正则，收敛为 `check_zxc_lint`（`--zxc-bin` / `--skip-zxc-lint`）薄委托，收窄 `check_file_naming` 至 `.zig`，迁移 `test_repo_rules.py` 并更新过时文档；`test:rules`、`format:check`、`REPO_RULES=PASS` 与 `AUDIT=PASS` 全绿。

## Next Queue

1. **`S4b`（紧接单一事实源收官，[方案](../zx_state_hooks_plan.md) §2/§3/§15）**：实现位置局部状态 `useState(initial)` / `useReducer` / `useMemo`（含 `{ key, capacity }` LRU 淘汰）。
2. **`S5` → `S6`**：`Parallel` effect 冲突判定、`createListener`/`useEffect`/`Emit`、`useRequest`/`useSignal`/`useDeadline`；`S6` 一次性迁移存量 `.store.rx`/`$store`/`setter`。
3. **后续全仓自举（`SH-0` → `SH-6` → `FS-1`..`FS-5`）**：按 [todos_self_hosted.md](../todos_self_hosted.md) 分阶段消除手写 Zig。
