# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w418-stage3/bin/zxc-bootstrap` (`12.21 MB`, `12,799,600 B`, `Segment __TEXT=12,590,704 B`, `-Dgenerated-partitions=4`)
- **SHA-256**: `6946b74295e253b38da1ba648491523eb8a41237210bb5bb2fd84f7f8f8b6e59`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-419.md](waves/wave-419.md)：完成单根与多根 `S4a` per-slice 独立三纪元记账与按切片疏散，补充 `slice_reclamation_test.zig`（含 5000 次跨切片借用与 `-OReleaseFast` 10⁶ 更新零漂移基准 `live=164,920 B / rss=2,801,664 B / hot_evac=5,347 / cold_evac=0`）及 2 项 Node E2E（10⁶ 更新 RSS 波动仅 ~64 KB），全量通过 `TIER1_VERIFY=PASS (12/12)`、`test-state` 94/94、`test-state-runtime` 24/24、`test-rx-state-app` 8/8、4 清单零违例、7 包 `zxc lint` 与 `AUDIT=PASS`。

## Next Queue

1. **`H-lint-ssot`（独立收敛波，紧接 `S4a` 之后、`S4b` 之前，[方案](../zx_lint_single_source_of_truth_plan.md)）**：`zxc` 全面承接全模式 barrel / `.d.zx` / 文件名 / `micro-wrapper` / 越界边界、多清单与工作区未引用检测，并将格式化命令正式统一更名为 `zxc format`（移除 `zxc fmt`，直接格式化 `.zx`/`.rx`）；物理删除 `report_unreferenced.py`、`format.mjs` 的 `.zx`/`.rx` 分支及 `check_repo_rules.py` / `audit_wave.py` 全部平行 Python zray 规则并收敛为 `zxc` 薄委托（合理外部脚本与离线生成脚本不纳入）。
2. **`S4b` → `S5` → `S6`**：位置局部状态 `useState(initial)`/`useReducer`/`useMemo`（`{ key, capacity }` LRU）；`Parallel` effect 冲突判定、`createListener`/`useEffect`/`Emit`、`useRequest`/`useSignal`/`useDeadline`；`S6` 一次性迁移存量 `.store.rx`/`$store`/`setter`。
3. **后续全仓自举（`SH-0` → `SH-6` → `FS-1`..`FS-5`）**：按 [todos_self_hosted.md](../todos_self_hosted.md) 分阶段消除手写 Zig。
