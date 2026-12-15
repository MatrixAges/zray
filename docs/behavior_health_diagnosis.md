# 行为健康诊断

- **最新更新时间**：`2026-12-15 16:48`
- **当前状态**：**目标会话 `20f57593` 主线推进完全健康（已圆满收官 W433–W434 `S6`、全冷 3 阶段晋升 `w434-stage3`、补齐 `calc.zx` 全工况实测并完成 W435 `GW-2`；当前正推进 `GW-3`，在 `packages/std/src/gateway/` 实现跨平台通用事件反应器并通过 `test-gateway-reactor 5/5`、四端交叉编译及 `smoke_stage1` `9.26s / 331MB / 12.77MB`）。严禁回退 `GW-3` 已有改动，亦严禁停止手工 `/goal` 会话。但巡检定位到 1 项正在浪费单步 25+ 分钟且会在后续 `GW-3`/`GW-5`/`B1`/`FS-1..3` 反复复现的工具链校验卡点（`(a)`/`(d)`）：`test-verification` 在 `16:23`–`16:47` 连续超时重试 4 次（`180s`/`180s`/`360s`/当前 `600s`），真因并非清理缓存或 Z3 形式化验证阻塞，而是 `packages/test/build.zig:11` 漏向 `cli_dependency` 传递 `generated-partitions`，且改动 `packages/std/src/**` 后未传 `-Dzig-archive` 触发 `bundle-zig` 重复联网下载 51MB Zig 压缩包，叠加单 TU 编译 `zxc` 吃 ~5GB 内存，单步冷耗时 ~6 分钟直接击穿 `verify_tier1.py` 的 `180s` 时限。**
- **目标会话**：`20f57593-2467-48bc-bb59-06839382d6dc`（用户手工开启 `/goal`，无 120m / 4 压缩 / 1200 步硬上限，严禁调用 `relay_goal_session.py`；10:46 旧警报 3 项已全部确认核销：`w434-stage3` 已晋升、`calc`/`boot_cold` 已补测、`9b4555ba` 已停机无冲突、`bin=XX.XX MB` 格式已修复）

## 1. 核查发现的既得成果与跑偏事实

1. **既得成果（健康，务必保留并继续 `GW-3` → `GW-4`）**：
    - `S5` / `S6` 全量收官：W433 彻底移除旧 Store 语法（`PROD_ZIG -244`）；W434 完成全冷 3 阶段比特一致固定点 `w434-stage3`（`boot_cold=85.07s / 1137.7 MiB`, `bin=12.77 MB`）及 `calc.zx`（`cold=5.00s / 310.3 MiB`, `warm=0.66s / 168.6 MiB`, `hot=10.8ms / 11.9 MiB`）；W435 完成 `GW-2`（纯 ZX 优化、零 Zig 改动、`test-gateway 90/90`、`smoke wall=9.24s / 333MB`）。
    - `GW-3` 第一阶段进展扎实：`packages/std/src/gateway/` 已落地协议无关 `Reactor(comptime Handler)` + `kqueue`/`io_uring`/`epoll`/`RIO`/`IOCP` + `http1` 适配器，`test-gateway-reactor 5/5`、四端交叉编译与 `smoke_stage1`（`wall=9.26s, max_rss=331MB, bin=12.77MB`）全部通过，且无越界写法新增、无多余 worktree、无 `--serve` 泄漏。
2. **(a)/(d) `test-verification` 连续 4 次超时重试的真实根因（非 Z3 阻塞，亦非单纯清理缓存）**：
    - 实测进程树确认：`[8/12] test-verification` 依赖 `cli_dependency.artifact("zxc")`（[packages/test/build.zig#L993](../packages/test/build.zig#L993)）。
    - 根因一（漏传分区）：[packages/test/build.zig#L11](../packages/test/build.zig#L11) 创建 `cli_dependency` 时仅传递了 `target`/`optimize`/`stage0`/`zig-archive`，**遗漏 `.@"generated-partitions" = partitions`**，导致 `packages/test` 内编译 `zxc` 退化为 `partitions = 0` 单核巨无霸编译（实测单进程 `zig build-exe zxc` 占用 ~5 GB RAM / 2.5+ 分钟）。
    - 根因二（重复联网下载）：每次修改 `packages/std/src/**`（`GW-3` 新增 `gateway/`）都会使 `bundle_manifest.json` 失效；由于未传递 `-Dzig-archive=/path/to/official.tar.xz`，`packages/cli`（`156.2s`）与 `packages/test`（`test-verification`）各自独立从 `ziglang.org` 重下 `51 MB` Zig tar.xz 并运行 `zstd -T0 -12` 重压成 `68 MB`（耗 ~180–220s，`.zig-cache` 已累计堆积 `8` 份 `68 MB` 重复 `zig.archive`）。两者叠加远超 `verify_tier1.py` 第 8 步 `timeout=180s` 上限，引发连续超时重试。

## 2. 对目标会话（`20f57593-2467-48bc-bb59-06839382d6dc`）的明确纠偏指令

1. **保留当前 `GW-3` 进展与已缓存成果，切勿回退或重清缓存**：
    - 当前 `packages/test` 已完成本轮 `bundle-zig` 与 `zxc` 编译且 `test-gateway` 已跑通，后续无需改动 `packages/std/src/` 的验证将直接命中缓存；若接续需要将 `Reactor` 接入 `packages/genz/src/analysis/gateway/` 过程中再次修改 `packages/std/src/gateway/`，务必先修复下方第 2 条以免再次击穿 `180s` 超时。
2. **修复 `packages/test/build.zig:11` 漏传分区，并为 `verify_tier1.py` 增加本地 `zig-archive` 缓存透传**：
    - 在 [packages/test/build.zig#L11](../packages/test/build.zig#L11) 为 `cli_dependency` 补上 `.@"generated-partitions" = partitions`（对齐第 9 行的 `compiler`），避免每次 `std` 变更都在 `packages/test` 内以单 TU 吃 5GB 内存重编 `zxc`。
    - 在 `scripts/verify_tier1.py`（或本地构建缓存）支持把官方 `zig-aarch64-macos-0.17.1.tar.xz`（SHA-256 `75f1bc7a1e9852f17ec9a0c1895f767c4ec56d46bc8a834920eece1d0359dd8d`；注意 `bundle/zig.archive` 已被 `pack.zig` 原地 `zstd` 重压不可直接复作入参）缓存一份到 `.zig-cache/verification-tmp/` 并通过 `-Dzig-archive=...` 传给 `cli`/`test`，彻底消除后续 `GW-3`/`GW-5`/`GW-6`/`B1`/`FS-1..3` 改 `std` 时的 3 分钟重复联网下载与 `180s` 超时空转。
3. **继续按手工 `/goal` 模式推进 `GW-3` → `GW-4`**：
    - 保持本文件与 `AGENTS.md` 本轮监控更新日期（提交时可一并纳入，勿还原）；完成 `GW-3`（接通 `genz` Gateway、`useRequest`/`useSignal`/`useDeadline`/`State` 及双大包优化）后按计划提交，并在收口后按 `GW-4` 一次性触发 GitHub Actions 跨平台测试与三档 Benchmark。

## 3. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需下达纠偏/新指令时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确纠偏指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
