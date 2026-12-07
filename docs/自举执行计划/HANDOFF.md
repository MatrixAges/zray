# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（**`Stage 1`、`Stage 2`、`Stage 3` 全部 `[x]`**，仅余 **`Stage 4`**（`S4-A1/A2/B1/C3 std:json/D4`）及 100x 冷态 `max_rss` / 墙钟架构升级 `Phase A2/B2`；`docs/todos_diagnosis.md` 尚未全部 `[x]`，严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **固定 `stage0` 引导器**：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（`11.47 MB`，SHA-256 `9427e23ce8009d69f54d175f1d101308ff4a2afafd5bd36db42f80eececd5df4`，较 `stage2b-clean-stage2` `12.39 MB` 缩小 `-0.92 MB / -7.4%`）。
- **最新实测（`Stage 2` Tier 2 封关 · `stage2c-clean-stage2` · `main.json` · `-Doptimize=ReleaseSmall -Dgenerated-partitions=4` · 零 Zig 旁路）**：
    - 三阶段自编译不动点：`stage2 == stage3` 逐比特一致（SHA-256 `9427e23ce8009d69f54d175f1d101308ff4a2afafd5bd36db42f80eececd5df4`）；5 清单 `8,330` 个生成 `.zig` 文件零差异（`main` 3,907、`execution` 3,992、`growth` 132、`collections` 77、`host` 222）。
    - 三轮冷 `smoke_stage1.py --timeout 30`：**`wall = 7.50s–7.60s`**（Run 1 `7.56s / 533 MB`、Run 2 `7.60s / 547 MB`、Run 3 `7.50s / 530 MB`）、**`bin = 11.47 MB`**。
    - `stage2c-clean-stage2` 冷 `ZXC_PROFILE=1`：总耗时 **`7,232 ms`**（`7.23s`）、`max_rss = 534 MB`（`03_infer = 2,979 ms`，`05a_facts = 359 ms / +0 MB`，`05c_uniqueness = 2,143 ms`，`06b_funcs = 751 ms`，`emit = 3,418 ms`，`write = 319 ms`，`09_after_persist = 0 ms`）。

## 2. 本波已完结项（`Stage 2C` `S2-C2b` & `Stage 2` `[x]`）

1. **唯一性扩展与独占 `.splice` 原地平移（`uniqueness/*`、`collections/{workflow,splice}/*`）**：
    - `operations.zx`/`control.zx`/`update_flags.zx` 将 `Filter`、同类型 `Map` 与 `Splice` 纳入独占原地轨道；`splice/in_place.zx` 在 `cap >= total && cap != 0`（或 unselected `total <= len`）时先用 `allocator.dupe` 备份被删段再执行 `copyForwards`/`copyBackwards` + `@memcpy`，保留 `cap` 并在容量不足时自动回退分配分支。
2. **独占 `.filter` 原地双指针紧缩与同尺寸 `.map`（标量 + SIMD）原地覆写**：
    - `zx/transform/execution.zig` -> `transform/{execute,collect}` 落地零额外分配的 `.map` 原地覆写与 `.filter` 2 指针紧缩（`!selected` 路径彻底跳过 `allocator`）；`simd/{execute,emit}` 落地非归约 SIMD `.map` 原地覆写及 `cap == 0` 借用回退。
3. **Tier 2 全量验证与固定引导器刷新**：
    - 新增 `packages/test/tests/ir/s2c2b_inplace_test.zig` 接入 `test-midend-opt`；`packages/compiler` `zig build test`、`packages/test` Batch 1–3（含 `test-simd-semantics`）、三阶段自编译不动点、5 清单 `8,330` 文件对照、`.zig-cache/.cleanup-keep` 刷新、`audit_wave.py`（`AUDIT=PASS`）与 `check_repo_rules.py`（`REPO_RULES=PASS`）全绿。

## 3. 下一步 10x–100x 核心架构聚焦（在当前手动 `/goal` 会话直接续跑）

1. **`Stage 4` 剩余项与 100x 冷态 RSS/墙钟突破（`Phase A2/B2`）**：
    - 读取 `docs/todos_diagnosis.md` `Stage 4` 未勾选条目的前置与现状（`S4-A1/A2/B1/C3 std:json/D4`），结合 `docs/perf_rss_100x_diagnosis.md` 的冷态峰值剖析（`03_infer +2.98s / 289->534 MB` 与 `05c_uniqueness +2.14s`）及 `Phase A2`（`execution_genz_facade` 按值大变体拆分）、`Phase B2`（流式模块释放/去重与 `source_graph` 单次构图），按正交轨道逐波攻克至 `docs/todos_diagnosis.md` 100% `[x]` 后转入 `docs/todos_self_hosted.md`。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dgenerated-partitions=4` 与 `scripts/run_bounded.py`。
