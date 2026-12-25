# 行为健康诊断

- **最新更新时间**：`2026-12-25 15:03`
- **当前状态**：**健康 / 无阻断止损项（附 1 项非阻塞 `(g)` 根因待办 `DX-57`）**（活跃会话正在正常执行 `w616` 第 6 批串行测试，**勿打断当前验证**；在后续清理轮顺手按 `docs/todos_self_hosted.md` 中的 `DX-57` 收口即可）。
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；`scripts/smoke_stage1.py` 维持 `12s` 墙钟上限 + RSS 历史曲线防爬坡检查）。

## 1. 本周期核验亮点（13:06–15:03）

- **运行与资源健康**：近 2 小时完成 `w614`（`81667e85e`）与 `w615`（`776a2b12b`），仅 1 次压缩、每波仅 1 轮 `stage2 -> stage3`、**0 次 `OOM_GUARD`、0 次超时**；两批共 6 个 `codex-worker` 子会话均已显式清理；`.zig-cache/verification-tmp/` 已清理干净（仅留 `w615-stage3`、`w616-stage1` 与 Zig 归档）；零多余 worktree、零残留 `--serve` 或孤儿进程。
- **性能与体积曲线**：3× 空载 `smoke_stage1.py` 墙钟 **`10.39s -> 10.43s -> 10.43s`**（距 `12s` 红线余 `1.57s`），峰值 RSS **`266.3 -> 268.7 -> 267.0 MB`**（`w615` 低点 `264 MB` 破 15 波最低）；`w616` 缓存隔离（`modules.zig:373,382` `key[0] ^= 0x52`）、`library.zig` `compact` 透传、测试断言（均等强或增强）与 `.zx` 越界红线均正常。

## 2. 非阻塞 `(g)` 根因提示（已登记 `DX-57`，不打断在途 `w616`）

1. **`DX-46` 名称前缀猜测回潮**：`packages/genz/src/printer/model/constant_origin.zx:9` 对未传 `in.synthetic` 的 `S.Constant` 调用 `numberedName(in, "value_")`（经 `analysis/binding/emit.zx:37`、`mutation.zx:66`、`projection.zx:50`），会把用户手写的 `const value_0` 误标为 `constant_local` 并重命名为 `v0`；`printer/simplify/candidate_kind.zx:13-34` 硬编码 11 组名称前缀，`scan_function.zx:142` 硬编码 `"state_"`，`expand_chunks.zx:284` 硬编码 `"ovslzitrd"` 首字节过滤。后续应在发射站点直接写入结构化来源标记，删除前缀字符串判定。
2. **`Compact`/`Readable` 打印 AST 分叉与贴顶文件**：`packages/genz/src/printer/chunks/unwrap_from_slice_view.zx:18-72`（由 `push_expr.zx:34-44` 仅在 `in.compact` 下调用并重跑 `elideAs`）与 `block_plan.zx:240-249` 仅凭方法名字符串 `"fromSlice"`/`"view"`/`"len"`/`"empty"` 改写表达式，未证明接收者为 `genz` 生成列表运行时，且导致 `Compact` 与 `Readable` 打印不同 AST；同时 `block_plan.zx` 已达 `354 L`、`children.zx` `346 L`、`scan_function.zx` `335 L`。后续请前移至降级期/结构化标记并移除 `in.compact` 语义分叉，顺手拆分贴顶文件。
