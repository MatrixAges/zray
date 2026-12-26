# 行为健康诊断

- **最新更新时间**：`2026-12-25 21:05`
- **当前状态**：**健康 / 无阻断止损项（附并发 `-j4` RSS 提醒、磁盘缓存增长提示与 `(g)` 根因待办 `DX-60`）**（活跃会话已连续完成 `w620` 与 `w621` 验收提交推送并推进 `w622` 测试，**无需打断**；请在后续规划 `CZ-4`/测试卫生收口时纳入 [docs/todos_self_hosted.md](todos_self_hosted.md) 中的 `DX-60`）。
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；`scripts/smoke_stage1.py` 维持 `12s` 墙钟上限 + RSS 历史曲线防爬坡检查）。

## 1. 本周期核验概况（19:03–21:03）

- **交付与运行**：近 2 小时完成 `w620`（`5436cac9c`，`CZ-3` 注解/视图/`@as` 简化与 `CZ-4` 循环承载对象跟踪/可达裁剪）与 `w621`（`5428b679b`，闭环 `DX-59`：纯 ZX `collect_root_types.zx` 净删生产 Zig `-12 L`、BLAKE3 `.types` 指纹、统一 `library.zig` 裁剪与 `mem_runtime` 拷贝门控细化），当前 `w622`（`DX-51` + `CZ-3`）正在运行测试；近 3 小时 4 批 12 个 `codex-worker` 全部显式清理，零多余 worktree、零残留 `--serve` 或孤儿 `zig` 进程。
- **性能与内存曲线**：`w619` `10.61s / 268.3 MB` → `w620` **`10.57s / 269.0 MB`**（`17.00 MB`，`main` 生成物 `23.65 -> 22.51 MB`）→ `w621` **`10.57s / 269.3 MB`**（`17.02 MB`，`stage2 == stage3` 逐字节一致），近 10 波 `smoke_stage1.py` RSS 稳态 `266.3–269.3 MB`，曲线平稳。
- **运行与磁盘提示**：
    - `w622` 首次合并 5 个重型 `packages/test` 目标且未限流 `-j` 时，峰值 RSS 达 **`9003.7 MB`**（超 `8192 MB` 被 SIGKILL `exit=137`），会话已主动收紧为 `-j4`；后续手动合并多测试目标时请继续显式传 `-j4`。
    - `packages/test/.zig-cache` 由 `24G` 增至 **`27G`**（`o/` `20G`、`z/` `2.7G`、`bootstrap-functions/` `2.3G`、`tmp/` `1.3G`），加上 `packages/compiler/.zig-cache` `8.7G`、`packages/cli/.zig-cache` `5.6G`、根 `.zig-cache` `4.3G`，合计约 **`45.7G`**；收尾阶段建议按清理规范瘦身。

## 2. `(g)` 根因待办（已登记 `DX-60`）

1. **内嵌 ZX 测试排版耦合与 `spacing` 诊断盲区**：`w620`/`w621`/`w622` 连续三轮新增 `cz1_compact_codegen_test.zig` 用例分别踩到内嵌 ZX 语法、Zig `0.17.1` 移除 `Struct.decls` 以及 4 处 `spacing` 格式化报错（`first_edit.zx:22` 未指明行号与具体差异，且 `zxc format` 无法直管 `.zig` 字符串内 ZX），建议将非琐碎 `cz1` 用例逐步迁至独立 `.zx` fixture（`@embedFile`）并增强 `first_edit.zx` 提示。
2. **`reserve_buffer.zx:170` 无条件调用 `mem.copyBytes`**：作为 `mem_runtime/` 之外唯一调用点，它迫使 `program_needs_mem.zx:109` 维持 `copy_bytes: in.has_growth`，令非字节增长列表也拉入 `use_simd`/`Vec16`/`copyBytes`/`copyBytesLarge`；待 `BT-16`/`BT-17` 隔离对比后可收紧至 `@memcpy` 或按 `types.has_bytes` 门控。
