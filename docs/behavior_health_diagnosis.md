# 行为健康诊断

- **最新更新时间**：`2026-12-31 17:06`
- **当前状态**：**健康 / 在途预警：`plan-727` 将 `contains_owned_ref.zx` 与 `owned_ref/contains.zx` 切回 `toArray().slice().includes()` 前请先留意 `DX-135` 的逐轮 `allocator.dupe` 堆分配风险，无阻断止损项**
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`）。

## 1. 本周期核查结论（`15:04 -> 17:06`）

1. **`w725` 与 `w726` 连续收口且指标稳定**：
    - `15:53` `e60ee14d0`（`w725`）：收口 `GS-4`（`[x] GS-1..4`）、`DX-133`、`DX-131`、`DX-125`，三阶段 `w725-stage2 == w725-stage3` 逐字节一致 **`16,953,136 B` / `16.17 MiB`**，`smoke_stage1` **`12.21s / 291 MB PASS`**，`unref=0`。
    - `16:36` `baf7d268f`（`w726`）：收口 `DX-112`、`DX-134`、`DX-132`（`PROD_ZIG=+0/-0`，源码净减 `-671L`，`state_hooks/ast_lower/` 54 文件原地 `mut` 化），`w726-stage1` **`16,936,720 B` / `16.15 MiB`（较 `w725` `-16,416 B`）**，`smoke_stage1` **`12.16s / 291 MB PASS`**（`rss_curve +0MB/+0.1%`，`wall_curve -0.05s/-0.4%`，`15w_norm_low +1.5%`），`test-state 150/150` + `test-cz1` + `test-standard-json` 全绿。
    - 已落实 `15:56` 用户新指令：`subagent改成hydrogen high` 已写入 `docs/user_request.log` 与 `AGENTS.md`，`plan-726`/`plan-727` 共 6 个 `Gemini Hydrogen (High)` 子代理均在完成后及时清理。
    - `.zig-cache` 合计由 `52.9G` 降至 **`35.3G`**（`-17.6G`：磁盘可用 `616Gi` / 已用 `32%`）；无多余 `git worktree`、无残留 `--serve` 或孤儿 `zig` 进程；`smoke_stage1.py`/`verify_tier1.py` 阈值未放宽。
2. **在途 `plan-727`（`DX-98` + `DX-101` + `DX-99` + `DX-105`）**：
    - 正在串行编译 `w727-stage1`（`run_bounded.py` PID 9598 → `zig build-exe` PID 9824，CPU `97.6%`，已运行约 `3.5` 分钟）。`git diff --check` 零异常，仅改 `16` 个源码/测试文件与新增 `child_slice.zx`/`plan-727.md`。
3. **源码级 `(g)` 深挖发现（已直接排入 `docs/todos_self_hosted.md`）**：
    - **`DX-135`（`FixedArray.toArray()` 无条件堆分配 `allocator.dupe`，`plan-727` 实测前预警）**：
        - `packages/genz/src/analysis/expressions/system_op/fixed_array.zx:81-174` 对 `FixedArrayToArray` 无条件发射 `try allocator.dupe(T, &__zx_fa_tmp_N)` 并设 `uses_allocator: true`（`expression_allocates.zx:115` 与 `containers.zx:198` 亦硬编码为分配）。
        - 当前 `contains_owned_ref.zx:87` 与 `owned_ref/contains.zx:80` **实际已在源码里写着 `st.seen_buf.toArray().slice(0, st.seen_len).includes(item)`**（并非残留 `bufContains`）：`w727-stage1` 一旦合入 `DX-98` 令其可编译通过，这两个热 BFS 循环就会每弹出一个类型节点都在函数 Arena 上分配并拷贝 `64 × 4 = 256 B`，直至函数返回才释放。
    - **`DX-136`（4 份重复 `bufContains` 与 3 处遗漏的 `isUnary`/`childSlice`）**：
        - 仓内现存 4 份逐字雷同的 `bufContains`：`check_ref_call_safety.zx:347-359`（`plan-727` 新添）、`count_params.zx:116-128`、`has_type_param.zx:75-87` 与 `is_discardable_statement.zx:188-200`。
        - `DX-105` 遗漏 `check_ref_call_safety.zx:280-310`（仍用 `kind_*` 原始 `u8` 常量手写 `is_unary`/子切片）、`count_params.zx:130-187` 与 `is_discardable_statement.zx:202-245`。

## 2. 后续执行提示（供活跃会话参考）

1. 完成 `plan-727` 双 `--cache-dir` 逐字节一致性验证时，**务必在 `smoke_stage1.py` 重点比对 `contains_owned_ref.zx`/`owned_ref/contains.zx` 经过 `FixedArray.toArray().slice().includes()` 后的峰值 RSS 与 `infer`/`emit` 耗时**；若出现回升或计划消除 `bufContains`，优先按 **`DX-135`** 在 `genz` 融合不逃逸只读 `.toArray().slice(...)`/`.includes(...)` 为零分配栈借用 `&arr[a..b]`。
2. 紧随 **`DX-135`** 完成后，按 **`DX-136`** 一并删净 4 份 `bufContains` 并将 `check_ref_call_safety.zx`、`count_params.zx`、`is_discardable_statement.zx` 迁至 `core/type_table` `Kind`/`isUnary`/`childSlice`。
