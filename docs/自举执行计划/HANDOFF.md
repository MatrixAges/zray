# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（`Stage 1`、`Stage 2`、`Stage 3`、`Stage 4C` 与 `100x Phase A2` `[x]`；当前主攻 **`100x Phase B2`** 达标收口，余 `Phase B2`、`Phase C1+C2` 与 `Stage 4` 剩余项 `S4-A2b` / `S4-B1` / `S4-D4`；`docs/todos_diagnosis.md` 尚未全部 `[x]`，严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **固定 `stage0` 引导器**：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（`11.47 MB`，SHA-256 `9427e23ce8009d69f54d175f1d101308ff4a2afafd5bd36db42f80eececd5df4`）。
- **最新实测（`Phase B2` Part 6 · 干净 `stage2` · 冷 `main.json` · `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `smoke_stage1.py`（`stage2`）：**`wall = 7.84s`（较 `7.94s` -0.10s）/ `max_rss = 291 MB` / `bin = 11.35 MB`** — **`STAGE1_SMOKE=PASS`**。
    - `ZXC_PROFILE=1 /usr/bin/time -l`（空 `out+cache`）：**`6.58s real`（`-0.34s`）、`28.35s user`（`-0.76s`）、`2.74s sys`、`416.84B` 退休指令（`-15.05B / -3.5%`）、`max_rss = 289.14 MB`（`303,185,920 B`，较 `298.75 MB` -9.61 MB）、`peak memory footprint = 284.59 MB`（`298,419,448 B`，较 `290.80 MB` -6.21 MB）**；`03e_compile_done` `1508ms`、`05c1_settle_done` 首轮 `1142ms`、`06b_funcs_done` `657ms`、`07_write_done` `311ms`（峰值 `+289 MB`，不再抬升全局峰值）。
    - 全 5 清单（`collections`、`growth`、`host`、`execution`、`main`）、`packages/compiler` 与 `packages/cli` 单测、`packages/test` 9 套定向套全绿。

## 2. 本波已完结项（`100x Phase B2` Part 6）

1. **消除 `zx/ownership` 全类型表 `references` 扫描与全链路传递**：
    - 将全目录 14 处按 `type_id` 下标查询 `references[...]` 替换为按需 `referenceType({ types, id })`（保留 4 处 `layout.references` / `tree.references` 局部位置判定），更新 `semantic.zx` 从 `ownership/ir/input_model` 导入 `NativeInput`/`OwnershipInput`，清理 47 个文件死参数/字段并物理删除 `packages/compiler/src/zx/ownership/ir/references.zx`。

## 3. 下一步聚焦路线（继续 `100x` 冷态主线 · `Phase B2` Part 7 -> `Phase C1+C2`）

1. **冷墙钟突破（当前 `6.58s` 压向 `<= 3–4s`）与亚 200 MB RSS 攻关**：
    - **构图去重与前缀/语法块内存（`02a_prefetch_done` `note=97MB`、`+110 MB` 增量）**：核查 `shared_generation.zig` 与 `project.zig` 连续两次 `source_graph.build` 及 `SyntaxChunk` 结构体积/留存期。
    - **后端唯一性/生成耗时**：剖析 `05c1_settle_done`（首轮 `1,142 ms` / `05c` 合计 `~1.85s`）与 `06b_funcs_done`（`657 ms`）、`05a_facts_done`（`341 ms`），及无拷贝 `07_write_done`（`cur +161 MB -> max +289 MB`）减峰路径。
    - **前端分析耗时**：剖析 `03e_compile_done`（`1,508 ms` / `+289 MB`）、`03d_solver_done`（`737 ms`）、`03b_sigs_done`（`465 ms`）。
2. **后续主线（按前置顺序推进）**：`Phase B2` 达标收口 -> `Phase C1+C2`（内容寻址模块级二进制缓存 + 冷/热 Honest Floor 证明）-> `S4-A2b` -> `S4-B1` -> `S4-D4`；当前手动 `/goal` 会话连续推进，**严禁调用 `relay_goal_session.py`**。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dgenerated-partitions=4`、`-Dstage0=...` 与 `scripts/run_bounded.py`。
- 已知基线无关红灯：`packages/test/tests/standard/resources/fs/metadata_test.zig`、`child_process/allocation.zig` 与 `tests/collections/predicate_order`（`Stage 2B-3` 指针契约遗留，留待 `S4-D4` / 专项清零）。
