# Plan 610 (`BS-1a` — 预编译 `libzxc_rt_base.a` / 分区纯 `extern` 薄声明头 / 消除 `addCopyDirectory`)

- **目标**：在 `HEAD = fbe65e507`（`w609-stage3`，3× 空载 `smoke_stage1.py` **`10.41s / 272.7 MB`**）基础上，完成 [构建速度架构方案](../zx_build_speed_architecture_plan.md) 的 `BS-1a`（零新语法、不涉及业务 `.zx`/`.rx` 迁移）：
    1. 将 `packages/std/src` 与 `packages/core/src/memory` 中 ABI 无关的运行时函数（BLAKE3 缓冲区核心、OS CPU 探测、`bytes_backend`、`sha256_backend`、`column_transfer` C-ABI 包装）抽离并**仅编译一次**入静态归档 `libzxc_rt_base.a`（按 `(target, optimize, strip)` 复用）；
    2. 分区 `zig build-obj` 停止直接传入 `packages/std/src/root.zig`、`sha256.zig`、`fast.zig`、`packages/core/src/memory/root.zig`（及跨目标 `standard_types`），改为仅传纯 `extern` 薄声明头 `packages/std/src/partition_standard.zig` 与 `packages/core/src/memory/partition_memory.zig`，并将 `partition-objects` 输入指纹依赖收缩为仅包含实际头文件；
    3. 彻底消除 `packages/compiler/build/parser.zig:createStandard` 中的 3 次 `addCopyDirectory(zxc_std/src, ...)`，通过 `packages/std/src/adapter.zig` + `simd_with_abi.zig` + `build/standard_set/{main,execution,io}.zig` 零拷贝复用单一 `host_standard` 编译产物。
- **硬红线**：3× 严格空闲 `smoke_stage1.py` 平均墙钟 **`<= 10.41s`**、`max_rss <= 273 MB`；`src/` 严禁内联 `test "..."`；仅使用 Zig 0.17.1 反射字段名；所有构建与测试由主控通过 `scripts/run_bounded.py` 串行执行（worker 禁跑 `zig build`）。

## Step 1：创建计划文件（Plan-First）

- [x] 创建并维护本计划文件 `docs/自举执行计划/plans/plan-610.md`

## Step 2：并发执行轨道（严格互斥 `--owns`）

- [x] **Track 610-A (`w610-A-rt-base-std`)**：拆分 `crypto_blake3_core.zig` 与 `simd_core.zig`/`simd_with_abi.zig`，新增单一静态库入口 `rt_base.zig`、分区薄头 `partition_standard.zig` 与零拷贝多 ABI 适配器 `adapter.zig`
    - `--owns`: `packages/std/src`, `packages/std/build.zig`
- [x] **Track 610-B (`w610-B-rt-base-memory`)**：新增 `column_transfer_rt.zig` C-ABI 导出与不含 `arena`/`debug_rt`/`column_transfer` 体的分区薄头 `partition_memory.zig`，保持 `root.zig` 等宿主入口零破坏
    - `--owns`: `packages/core/src/memory`
- [x] **Track 610-C (`w610-C-build-wiring`)**：新增 `packages/compiler/build/rt_base.zig` 与 `build/standard_set/{main,execution,io}.zig`，更新 `standard_types.zig`、`parser.zig`（消除 3× `addCopyDirectory` 并切分区 `build-obj` 至 `libzxc_rt_base.a` + 薄头）与 `packages/cli/build/binary.zig`
    - `--owns`: `packages/compiler/build`, `packages/cli/build`

## Step 3：主控试点编译与性能隔离验收（`w610-stage1`）

- [x] 终止全部已完成子代理并核验 `zig ast-check` 与 `parser.zig` 零 `addCopyDirectory`
- [x] 仅编 `w610-stage1`（`ReleaseSmall -Dgenerated-partitions=4`）并通过 `nm` 验证分区 `.o` 零 `Blake3`/`Sha256`/`column_transfer`/`ScratchArena`/`gateway` 符号定义且 `libzxc_rt_base.a` 定义全部 `_zxc_rt_*`
- [x] 空闲隔离实测：单分区冷 `zig build-obj` 耗时对比基线 `20.40s`（持平 `20.40s`，`2403.2 KB`）、`N=4` vs `N=16` 构建耗时与体积对比（`p4 17,515,568 B / 16.70 MB` vs `p16 19,054,208 B / 18.17 MB`，`+8.78%` / `72.32s`，记录为后续 `BS-1b`/`BS-3` 拆 `RtShard` 与 `GlueShard` 的解锁依据）、3× 空载 `smoke_stage1.py`（`10.32s/266MB, 10.36s/266MB, 10.41s/274MB`，均值 **`10.36s / 268.7 MB`** 优于 `10.41s / 272.7 MB`）
- [x] 验证 `packages/compiler` `Debug -Dgenerated-partitions=0`（`adapter.zig` 路径）与 `-Dgenerated-partitions=4`（`rt_base` + 薄头路径）全绿

## Step 4：全量三阶段与收口归档

- [x] `w610-stage1 -> w610-stage2 -> w610-stage3` 逐字节 SHA-256 一致（`17,515,568 B` / `16.70 MB`，`SHA-256 969566b33e8d9b6a1c556bff5cba8b3f943a59dbc200f68cd2b8b303400a304f`，格式统一后重编 `POST_FORMAT_PARITY=BIT_EXACT`）及 3× 空载 `smoke_stage1.py` 达标（`10.40s/270MB, 10.40s/267MB, 10.42s/271MB`，均值 **`10.41s / 269.3 MB`**）
- [x] 全量回归：根构建、`compiler Debug -p0/-p4`、`pkgs ReleaseSafe`、`cli ReleaseSafe build & test`、`packages/test` 核心 16 项 + `test-standard-resources`/`test-standard-path`（18/18）全绿
- [x] `audit_wave.py --base HEAD --wave-gate --check-serve` 返回 `AUDIT=PASS`、`unref == 0`（零新增；仅 3 项既有前置 `uniqueness` 告警）、`format:check`/`test:rules`（58/58）/`check_repo_rules.py` 全绿
- [x] 清理产物、更新 `.cleanup-keep`、同步 `wave-610.md` / `HANDOFF.md` / `todos_self_hosted.md` 并全量提交推送
