# Plan 557: 收口 `DX-16`（`parallelMap` 并发写安全与去重、`listener_plan`、`run_bounded.py` 防孤儿）与 `CB-cold-copy` 阶段剖析

> 对应任务：[docs/todos_self_hosted.md](../../todos_self_hosted.md) `DX-16(3)(4)(5)`、`CB-cold-copy`
> 前置：`BP-1..5` `[x]`（当前固定 `stage0`：`.zig-cache/verification-tmp/w556-stage3/bin/zxc-bootstrap`，严格 `snake_case` 内建属性）
> 门禁：`--diagnosis-gate`（纯诊断修复、并发安全收紧、工具护栏与性能剖析，不迁业务 Zig，`PROD_ZIG +0/-0`、`op_switch <= 0`、`ptrCast <= 0`、`entries <= 0`、`unref_repo == 0f/0e`）。

## 一、并行实施轨道（2 轨严格互斥 `--owns`，`Model="Gemini Helium (High)"`，`Workspace="inherit"`）

- [x] **Track A（`DX-16(3)` + `DX-16(4)`；OWNS: `packages/compiler/src/zx/analysis/analyzer/collections/parallel_map/**`, `packages/compiler/src/zx/analysis/analyzer/capability/has_effect.zx`, `packages/compiler/src/rx/analysis/state_hooks/listener_plan/{plan_listener_imports,build_store_bindings}.zx`, `packages/test/tests/ergonomics/m2b_parallel_map_test.zig`）**
    - 将 `parallel_map/shareable.zx`（`empty_seen` + `.includes`）与 `capability/has_effect.zx`（`p.seen.includes`）改为线性位图（`Array.filled(..., false)`）去重，消除 `O(n²)`；
    - 在 `parallel_map/purity.zx` 及 `capability/has_effect.zx`（增加可选 `forbid_aligned_write?: bool`）中，对 `parallelMap` 回调内直接或经辅助函数间接调用 `isAlignedSliceMutation`（`AlignedSliceWrite` / `AlignedSliceCopyFrom` / `AlignedSliceFill`）实施保守拦截，阻断跨线程共享写入数据竞争，同时保持只读捕获 `AlignedSlice` 与非 `parallelMap` 场景本地写入合法；
    - 在 `packages/test/tests/ergonomics/m2b_parallel_map_test.zig` 补齐直接写入、间接辅助写入负向测试与只读捕获正向测试；
    - 评估并优化 `listener_plan/{plan_listener_imports,build_store_bindings}.zx` 中线性查重为 `Set`/`Map`（保持输出确定顺序、使用 `snake_case` 内建属性、`zxc format --write` 与 `zxc lint` 零告警）。
- [x] **Track B（`DX-16(5)`；OWNS: `scripts/run_bounded.py`, `scripts/test_run_bounded.py`）**
    - 在 `scripts/run_bounded.py` 的 `validate_command` 中拦截 PTY 包装器 `script`（覆盖直接调用与 shell `-c` 脚本命令位，避免误拦 `scripts/...`、`typescript` 等路径与普通词）；
    - 强化 `_kill_process_group` 结合进程父子关系快照递归清理逃逸出进程组（如 `setsid`）的后代进程，杜绝超时/OOM 后残留孤儿进程；
    - 在 `scripts/test_run_bounded.py` 补齐 `script` 拦截正反例与 `setsid` 跨会话孙进程超时零孤儿单测并跑通。
- [x] **实测暴露附带缺陷修复（`packages/genz/src/zx/render.zig:57`）**：修复 `const worker_count = @min(zx.parallel.width(), 12)` 在 Zig 0.17.1 被范围窄化为 `u4`（上限 15）导致 `worker_count * 4` 在 `functions.roots.len > 16` 且核数 `>= 4` 时触发 `ReleaseSafe`/`Debug` 整数溢出崩溃（显式标 `: usize`，对齐同文件第 171 行），并已跑通 `read_bytes.zx`、`copy_bytes.rx` 与 `stdio run_test.ts` 50/50。

## 二、主控串行构建、测试与 `CB-cold-copy` 根因修复与空闲隔离验证

- [x] 清理全部子代理后，主控串行验证 `python3 -m unittest scripts/test_run_bounded.py`（15/15）、编译新 `w557-stage1`、跑通 `test-m2b`、`test-m2a`、`test-ergonomics`、`test-state`、`test-rx-text`、`packages/compiler zig build test -j2 -Dgenerated-partitions=0` 与 `format.mjs --check`
- [x] **`CB-cold-copy` 根因修复与空闲隔离 3 轮验证**：实证确认仓外 `copy_bytes.rx --no-cache` 仅需 `3.69s`（空 `ZIG_GLOBAL_CACHE_DIR` `4.75s`），仓内飙升至 `28.66s`（仅 `zxc check` 就占 `26.92s` / `sys 7.85s`）的唯一根因是 `packages/cli/src/cli/rx/collection.zig:261-289` `collectListenerPaths` 使用 `std.Io.Dir.walk` 无剪枝遍历整棵 `.zig-cache/` / `.git/` / `zig-out/` / `node_modules/` / `zig-pkg/` 目录树；改为按栈逐层剪枝跳过忽略目录（同步在 `cli/loop_copy/{const,ignored_subpath}.zx` 补齐 `zig-pkg`），重建验证后空闲隔离仓内 `zxc check` 降至 `0.22s`、连续 3 轮 `copy_bytes.rx --no-cache` 实测 `4.04s / 3.98s / 3.99s`（空 `ZIG_GLOBAL_CACHE_DIR` `5.02s`，`530,432 B`），远优于 `<= 14.5s` 目标
- [x] 完成三阶段不动点（`w557-stage1 == w557-stage2 == w557-stage3 = 4ff72382...`，`14,266,576 B` / `-32 B`）并晋升 `w557-stage3`，空闲隔离连续 3 次运行 `smoke_stage1.py --max-wall-s 12.0 --max-rss-mb 1200.0 --max-bin-mb 0.0` 验证稳态 `11.10s / 11.16s / 11.26s`（均值 `11.17s`，峰值 RSS `428 MB`），通过 `check_repo_rules.py` 与 `audit_wave.py --base HEAD --diagnosis-gate --check-serve`，勾选 `todos_self_hosted.md` `DX-16`、`CB-cold-copy` 与 `CB-1/2` `[x]`，记录 `wave-557.md`、更新 `HANDOFF.md` 并全量提交推送
