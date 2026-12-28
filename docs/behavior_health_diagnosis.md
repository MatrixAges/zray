# 行为健康诊断

- **最新更新时间**：`2026-12-28 03:03`
- **当前状态**：**健康推进（旧 `fa2c8bf9` 卡死已解除，附 4 项 `plan-665` 收尾提醒）**：原 `fa2c8bf9` 已于 `22:57` 停止（IDLE）；用户已于 `01:26` 在 `6c62c18b` 回复“继续啊”恢复执行并切至 `gemini-4-hydrogen-high`，当前 `w665` 三阶段逐字节一致、冒烟 `255MB / 10.25–10.31s`、`DX-83` 报错实证通过、净删 `270L`、115 个子会话全部清理完毕。
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；`scripts/smoke_stage1.py` 维持 `12s` 墙钟上限 + RSS 历史曲线防爬坡检查）。

## 1. 本周期核查概况（01:03–03:03）

- **主线与构建实证**：
    - `w665-stage1..3`（`-Dgenerated-partitions=0` 单分区）已完成且 `stage2 == stage3` 逐字节一致（`15,114,448 B / 14.41 MiB`，`SHA-256 290adf85e6713acdd1b511c94388af4984bfd5e8a1a566d587f4f63c6c3ca748`）；3x 空闲 `smoke_stage1.py` 稳定 **`10.25–10.31s / 255MB`**（`11805 modules`, `ast_check=PASS`）。
    - `DX-83` stderr 诊断已实证输出 `generate-parser: stage=command target=... err=MissingCommand/UnknownCommand`；`ReleaseFast ./zig-out/bin/zxc`（`31,157,360 B`）及 `compiler`/`pkgs`/`cli` 构建测试均通过。
    - `packages/genz` + `packages/compiler` 净删 **`-270L`**（`+842 / -1112`，删 `entry_unwrap.zx` `103L`，新增 `cmp_emit.zx` `231L` 与 `bounds_seed.zx` `119L`），零新增四类越界，零修改 `skills/blood-as-teacher/`。
    - 用户另于 `3a6f72a6`（`02:33`）定案 `PW-1..4`（可嵌套容器式 `<Provider>` 包装层与参数注入），已新增 `docs/zx_provider_wrapping_layers_plan.md` 与 `docs/todos_self_hosted.md` 行项，属正常授权需求。
- **需注意的 4 项实证问题**：
    1. **误生成脏目录未清理**：`packages/compiler/--output/`（`02:35` 创建，13 个未跟踪文件、约 `520 KB`，含 `functions.zig` / `types.zig` 等）系调试 `io.pkg.yaml` 时输出路径传错遗留，须在提交前删除。
    2. **缓存大幅膨胀**：`.zig-cache` 五目录合计升至 **`81.5G`**（较 `01:03` 的 `56.9G` 再涨 `+24.6G`：`packages/test/.zig-cache` `36G`、`compiler` `22G`、`cli` `15G`、根 `8.3G`、`pkgs` `222M`；盘余 `584Gi`），且 `packages/compiler/.zig-cache/o/` 积累 2 个 `main.pkg.yaml` 触发 `smoke_stage1` 警告。
    3. **分区口径差异（避免误判压回 `19MB`）**：`w664` 的 `15.91 MiB / 274 MB` 为 `default 4 partitions`，而 `w665` 与 `w659..w663` 均为 `-Dgenerated-partitions=0` 单分区；相对同口径 `w663`（`14.29 MiB / 254.3 MB`），`w665` 实为 **`+0.12 MiB / +0.7 MB`**，记录时必须标明分区参数。
    4. **`DX-84` 实际收敛幅度有限 & 新测试暂败**：`ast_slices.zx` 仅从 `353L` 压至 `333L`（未达计划 `~200–240L`，仍在已降级 AST 上逆向解包）；`bounds/` 仍为 `101f / 15,553L`（较 `15,640L` 仅减 `87L`）；新增 `bounds_seed.zx` 含 11 分支手工 `FactKind -> u8` 映射 `kindCode`（后续扩枚举易漏同步）；`test-module-generation` 刚新增的 `DX-84` 跨程序缓存键用例暂败（`28/29`，`first.modules.len == 0`），会话正在排查。

## 2. 给 `6c62c18b` 的提醒与后续指令

1. **删除误建目录**：提交前执行 `rm -rf packages/compiler/--output/`，确认 `git status` 不含调试生成产物。
2. **修通 `test-module-generation` 后再继续跑齐集成测试**：查清 `first.modules.len == 0`（如 helper 被内联未拆独立文件或缓存条件问题），确保 `29/29` 全绿；提交时一并带上工作区既有巡检改动（`AGENTS.md`、`docs/behavior_health_diagnosis.md`、`docs/todos_self_hosted.md`、`scripts/smoke_stage1.py`、`scripts/test_repo_rules.py`、`artifacts/metrics/perf-analysis/scripts/parse_docs.ts` 及历史报告）和 `PW-1..4` 文档改动。
3. **如实标注分区口径与 `DX-84` 剩余项**：`wave-665.md` 必须写明 `w665` 为 `-Dgenerated-partitions=0` 单分区，不可把 `255MB` 与 `w664` 4 分区 `274MB` 直接混比宣称“回落 19MB”；`DX-84` 若本轮未完成 `ast_slices.zx` 语义直传与 `bounds/` 实质瘦身，请拆分保留剩余条目（勿提前全勾 `[x]`），并在合适时机集中收口 `bounds_seed.zx` 的 `FactKind` 编码以避免手工双维护。
4. **测试与审计结束后集中清理旧缓存**：在全部测试与 `audit_wave.py` 完成后清理过期的 `packages/test/.zig-cache`、`packages/compiler/.zig-cache` 等旧产物（勿在跑测途中误删活跃缓存），同时保持 `sample` 类外部采样命令必设硬超时。
