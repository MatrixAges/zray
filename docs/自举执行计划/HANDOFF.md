# Hand-off Pointer (`HEAD` + Latest Wave)

> 轻量接力指针（仅指向基线工具与下一步队列，**正文严禁超过 35 行**；完整任务清单一律见 [todos_self_hosted.md](../../todos_self_hosted.md)）。

- **Pinned `stage0`**: `/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w682-stage3/bin/zxc-bootstrap`（`15,968,128 B` / `15.23 MiB`, `-Dgenerated-partitions=0`, `SHA-256 906044d92a32344fddc16cb86192247587b9ccc77ee09a3cd1cdfd7ea7afe5c1`）
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=off`（内置 `invoke_subagent` 并发编排：2–3 路上限 3 路、显式 `Model="Gemini Helium (High)"`、`Workspace="inherit"` 严格互斥 `--owns`，主控亲自完成设计并拆步指导执行、适当复用子会话，禁 `worktree` 与 worker 内 `zig build`）；不管官网 `packages/website/`；先做计划再执行、`AR-31` 编译器与基准分提交、跑基准用 `--zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc`。

## Latest Completed Wave

- [wave-682.md](waves/wave-682.md)：完成 `DX-86(1)` 与 `[x] DX-68`（同步 `loop` 外层 `mut` 形参与局部投影原地读写/尺度 A 透传、`std:compress` 21 文件 `inflate`/`deflate` 原地 `mut` 改造使 `zxc` 缩减 `48.3 KiB`，并写入新编排与边界规则；`w682-stage2==w682-stage3` 与全套测试全过）。

## Next Queue

1. **已解封编译器前端/循环小项合并里程碑**：`DX-63`（`T? ?? T? -> T?`）、`DX-91(3b)`（`if`/`else if`/`while` 条件列表省略内层双括号）、`DX-92`（`.rx` 属性词法 token 替代粗糙字节扫）及 `DX-86(2)`（内层 `loop` 直写外层 `loop` 状态字段）。
2. **`CM-1..4`（同步收口 `BT-30`） → `DX-84` 余项 → `BT-13, BT-15..20, BT-25..29` → `SH-*` → `FS-*`**。
