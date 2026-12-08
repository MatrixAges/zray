# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（`Stage 1`、`Stage 2`、`Stage 3`、`Stage 4C` 与 `100x Phase A2` `[x]`；当前主攻 **端到端 `zray -> bin` 全冷 `100x Phase B2`**（耗时 + 峰值 RSS），余 `Phase B2`、`Phase C1+C2` 与 `Stage 4` 剩余项 `S4-A2b` / `S4-B1` / `S4-D4`；`docs/todos_diagnosis.md` 尚未全部 `[x]`，严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **核心 KPI 红线（Wave 186 已持久化写入 `AGENTS.md` / `todos_diagnosis.md` / `perf_rss_100x_diagnosis.md` / `user_request.log`）**：
    - **100 倍优化目标**在**耗时**与**峰值内存（RSS）**两个维度上都必须以**端到端 `zray -> bin` 全冷总构建**为准（同时覆盖编译器自举 `bin/zxc-bootstrap` 与用户程序 `zxc build`），不仅限于 `zray -> .zig`。
- **固定 `stage0` 引导器**：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（`11.47 MB`，SHA-256 `9427e23ce8009d69f54d175f1d101308ff4a2afafd5bd36db42f80eececd5df4`）。
- **最新实测（`Phase B2` Part 13 · `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - **端到端全冷 `bin/zxc-bootstrap`**（空 `--cache-dir` + `--summary all`）：`105.93s real` / **`189.27s user`（较 `199.13s` `-9.86s`）** / `3.64 GB` max RSS / **`2,096,908` 缺页（较 `2,826,092` `-729k`）**，`execution` `11s -> 9s`、`main` `9s -> 7s`；单步 `compile exe zxc-bootstrap` 仍占 `~1m / MaxRSS: 3G`。
    - **端到端全冷 10 行用户程序 `zxc build calc.zx --no-cache --optimize small`**：**`7.71s real / 1.05 GB max RSS`**。
    - **干净 `stage2` `smoke_stage1.py`**：**`6.56s wall / 236 MB max_rss / 11.38 MB bin`** — **`STAGE1_SMOKE=PASS`**。
    - **冷 `ZXC_PROFILE=1`（空 `out+cache`）**：`main.json` **`5.18s–5.24s real / 225.6–233.9 MB max_rss`**（`DIFF_CLEAN=0`）；`execution.json` **`6.81s / 487.5 MB`**；5/5 清单与 `compiler`/`cli`/`packages/test` Batch A & B 全绿。

## 2. 本波已完结项（`Phase B2` Part 13）

1. **端到端 `zray -> bin` 100x 目标与全冷基线固化**：持久化至 [AGENTS.md](../../AGENTS.md)、[todos_diagnosis.md](../todos_diagnosis.md)、[perf_rss_100x_diagnosis.md](../perf_rss_100x_diagnosis.md) 与 [user_request.log](../user_request.log)。
2. **`03e_compile_done` 共享 `readonly_base_index`**：[host/root.zig](../../packages/compiler/src/zx/analysis/analyzer/host/root.zig)、[analyze.zig](../../packages/compiler/src/zx/analysis/analyze.zig)、[mixed/zx.zig](../../packages/compiler/src/rx/analysis/project/mixed/zx.zig) 与 [mixed/ahead.zig](../../packages/compiler/src/rx/analysis/project/mixed/ahead.zig) 共享不可变 `ConstructionIndex`，`03e` `1,372 -> 1,250–1,263 ms`、指令数 `-19.5B (-5.0%)`。
3. **`Files.extra_arenas` 池复用**：[generate_parser.zig](../../packages/compiler/build/generate_parser.zig) 复用 `<= 12` 个读取器 Arena，消除跨批内核页映射 churn。

## 3. 下一波主攻方向（`.zig -> bin` 峰值 RSS 与总耗时）

1. **拆解用户程序 `zxc build` 全冷 `7.71s / 1.05 GB`**：实测剖析生成 Zig 清单、运行库/标准库导入与下游 `zig build-exe` 开销并立项削减。
2. **拆解自举 `compile exe zxc-bootstrap` `3.0 GB / ~60s` 单体**：在 [build.zig](../../packages/compiler/build.zig) 与 [parser.zig](../../packages/compiler/build/parser.zig) 分区缓存 `execution`（`4,077` 函数）出单体、消除 `main`/`execution` 469 共享模块重复并压缩 `types.zig`/`types/`（`9.06 MB`）。
3. 随后继续收口 `05c` 第 2–5 轮增量刷新、`Phase C1+C2` 缓存及 `Stage 4` 余项（`S4-A2b` / `S4-B1` / `S4-D4`）。
4. 当前手动 `/goal` 会话连续推进，**严禁调用 `relay_goal_session.py`**。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dgenerated-partitions=4`、`-Dstage0=...` 与 `scripts/run_bounded.py`（`packages/test` Batch A/B 使用 `-j2`）。
- 已知基线无关红灯：`packages/test/tests/standard/resources/fs/metadata_test.zig`、`child_process/allocation.zig` 与 `tests/collections/predicate_order`（`Stage 2B-3` 指针契约遗留，留待 `S4-D4` / 专项清零）。
