# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w485-stage3/bin/zxc-bootstrap` (`12.89 MB`, `13,514,368 B`, `-Dgenerated-partitions=4` 默认)
- **SHA-256**: `b0802064b3c0153758e1fc54d0224ddb93cb7322ba84547f51b922fb80a2aecb`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（worker 默认 `gpt-6.3-astra` `medium`，经轻量 `flash_lite` `codex-worker` 先写 `/tmp` 提示词单行派发、禁止轮询）；按 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md) 分级选择验证范围。

## Latest Completed Wave

- [wave-485.md](waves/wave-485.md)：`G2-4`（Tier 2 三阶段不动点晋升新 `stage0` + 全冷实测）完成——修复 `demand/group.zx` 3 处自拼接后 `stage2 == stage3` 逐字节一致晋升 `w485-stage3`（`12.89 MB` <= `13.00 MB`），`boot_cold=99.80s / 1173.5 MiB`、`cold=11.94s / 310.5 MiB`、`STAGE1_SMOKE=PASS`（`wall=10.93s`、`max_rss=333MB`）、`verify_tier1.py` `12/12`、`test-generators-cursor` `41/41`、`test-generators` `27/27`、`test:rules` `49/49`、`REPO_RULES=PASS`、`AUDIT=PASS`。

## Next Queue

1. **置顶最高优先级 — `G2` 收尾（剩余体积余量约 `114 KB`，先于剩余 `SH-1`..`SH-6`，见 [zx_generators_plan.md §4](../zx_generators_plan.md#4-part-g2拉取式与双向生成器cursory-r-n-置顶优先实施)）**：
    - 下一波立即启动 **`G2-5`（Lint 启用、试点迁移与文档同步）**：清洗 `prefer-cursor-step` 配置初始化对象误报并在 `zxc lint` 启用 G2 组规则（`prefer-cursor-step` / `prefer-cursor-machine`），完成 1 处代表性试点迁移且指标无回退，同步更新语言规范与 `packages/skills/rx/编码约定.md`。
2. **暂后置队列（待 `G2-5` 完成后恢复）**：`SH-1`..`SH-6` → `FS-1`..`FS-5` → `CB-3`（与 `GW-6` CI 复测）。
