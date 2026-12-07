# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（`Stage 1`、`Stage 2`、`Stage 3`、`Stage 4C` 全部 `[x]`；余 `100x 冷态架构升级 (Phase A2 / B2 / C1+C2)` 及 `Stage 4` 剩余项 `S4-A2b` / `S4-B1` / `S4-D4`；`docs/todos_diagnosis.md` 尚未全部 `[x]`，严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **固定 `stage0` 引导器**：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（`11.47 MB`，SHA-256 `9427e23ce8009d69f54d175f1d101308ff4a2afafd5bd36db42f80eececd5df4`）。
- **最新实测（`S4-A2a` Tier 1 增量 `stage1` · `main.json` · `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `smoke_stage1.py --bin packages/compiler/zig-out/bin/zxc-bootstrap`：**`wall = 7.45s`、`max_rss = 561 MB`、`bin = 12.50 MB`** — **`STAGE1_SMOKE=PASS`**。

## 2. 本波已完结项（`Stage 4A` `S4-A2a` 零拷贝 `slice` + `100x` 清单补齐）

1. **零拷贝 `array.slice(start, end)` 与 UTF-8 校验 `string.slice(startByte, endByte)`**：
    - `core/error_effects` 落地 `InvalidUtf8Boundary` 与 2 参 `Slice` 零 `OutOfMemory` 掩码；前端分析、正则 IR 与所有权/唯一性分析全面放行并维护 `view borrows arr` 别名边与安全 COW；`genz/src/analysis/collections/slice/*` 与 `workflow/slice_view.rx` 通过结构化 AST 产出无分配切片、`cap == 0` 状态封装及 UTF-8 续字节边界校验。
    - `test-slice-views`（`failing_allocator` 零分配/UTF-8 边界/COW）、`s4a2_slice_test.zig`、`test-midend-opt`、`packages/compiler` `zig build test`、`audit_wave.py`（`AUDIT=PASS`）与 `check_repo_rules.py`（`REPO_RULES=PASS`）全部通过。
2. **清单对齐（响应 `docs/behavior_health_diagnosis.md` `2026-12-07 14:22` 纠偏）**：
    - 已在 `docs/todos_diagnosis.md` 显式补齐 `Phase A2` / `Phase B2` / `Phase C1+C2` `100x` 冷态架构升级 `[ ]` 前置门禁项；确认所有历史 Swarm worker 均为 `killed`。

## 3. 下一步聚焦路线（立即切回 `100x` 冷态主线 · 当前手动 `/goal` 会话直推）

1. **优先启动 `Phase A2`：`execution_model.zx`（`execution_genz_facade`）4 个巨型按值变体拆离（严禁与功能波混做）**：
    - 参照 [perf_rss_100x_diagnosis.md](../../perf_rss_100x_diagnosis.md) 与 [behavior_health_diagnosis.md](../../behavior_health_diagnosis.md)，先对 `execution_model.zx`（`LowerLoop` / `LowerParallel` / `ExecuteTransform` / `ExecuteStatementTraversal`）做 1–2 个代表性操作切片试点拆离，验证消除 `zcu.o` `819 KB` 全零 `__const` 模板与 `236 KB` 栈帧后的冷态 `smoke_stage1.py` / `ZXC_PROFILE=1` / `__const` 净收益后再全仓收口，随后推进 `Phase B2`（释放一次性前端 Arena + `03_infer` 并发 + 流式 `O(1)` 模块工作集 + `469` 共享模块/类型命名空间去重压缩）与 `Phase C1+C2`（内容寻址模块级二进制缓存 + 冷/热 Honest Floor）。
    - 在达成 `Phase A2 / B2 / C1+C2` 阶段性冷态跃迁后，再独立分波完成 `S4-A2b`、`S4-B1`、`S4-D4`；当前手动 `/goal` 会话连续推进，**严禁调用 `relay_goal_session.py`**。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dgenerated-partitions=4` 与 `scripts/run_bounded.py`（多目标 `packages/test` 带 `-j2` 防并发步超 12 GB 看门狗）。
- 已知基线无关红灯：`packages/test/tests/standard/resources/child_process/allocation.zig` 与 `fs/metadata_test.zig` 在完整 `test-standard-resources` 中预存编译失败（留待 `S4-D4` 清零）。
