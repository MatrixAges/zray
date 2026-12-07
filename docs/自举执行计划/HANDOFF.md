# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（**`Stage 1`、`Stage 2`、`Stage 3` 全部 `[x]`**，余 **`Stage 4`** 的 `S4-C3 std:json`、`S4-A2`、`S4-B1`、`S4-D4` 及 100x 冷态 `max_rss` / 墙钟架构升级 `Phase A2/B2`；`docs/todos_diagnosis.md` 尚未全部 `[x]`，严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **固定 `stage0` 引导器**：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（`11.47 MB`，SHA-256 `9427e23ce8009d69f54d175f1d101308ff4a2afafd5bd36db42f80eececd5df4`）。
- **最新实测（`S4-A1` Tier 1 增量 `stage1` · `main.json` · `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `smoke_stage1.py --bin packages/compiler/zig-out/bin/zxc-bootstrap`：**`wall = 7.52s`、`max_rss = 546 MB`、`bin = 12.50 MB`** — **`STAGE1_SMOKE=PASS`**。

## 2. 本波已完结项（`Stage 4A` `S4-A1` `[x]`）

1. **受切片保护的名义递归数据类型（语义前端、IR 验证、提取/合并/规范化、`genz` 全分析闭环）**：
    - `semantic/resolving/` 落地两阶段名义壳预注册（`open_declaration.zx`、`shell_reserve.zx`、`shell_commit.zx`、`recursive_decl.zx`、`has_value_cycle.zx`）；`semantic/types/validation/` 放宽 `Object`/`TaggedUnion` 前向引用并新增迭代三色 `value_cycles.zx` 拦截无限大小直环（放行 `List(T)` 截断的自指/互递归类型，保留名义无关别名自环报错）。
    - `extracting/planning/visit.zx`、`types/nominal/find_identity.zx`、`merging/`、`normalizing/`、`querying/contains.zx`、`roots/closure.zx` 与 `genz/src/analysis/` 全 14 个类型/状态/布局/借用/所有权/名称模块均配无环 `has_forward` 快路径及有限轮次不动点/两趟处理。
    - 新增 `packages/test/tests/ir/s4a1_recursive_types_test.zig` 与 `packages/test/tests/language/types/recursive/`（`test-recursive-types`），连同 `test-tagged-union`、`test-type-validation`、`test-type-merge`、`test-rx-runtime` 等全套 Tier 1 矩阵与 `audit_wave.py`（`AUDIT=PASS`）、`check_repo_rules.py`（`REPO_RULES=PASS`）全绿。

## 3. 下一步聚焦路线（在当前手动 `/goal` 会话直接续跑）

1. **立即解锁 `S4-C3 std:json`（`packages/std` 递归 `JsonValue` + 零拷贝 `parse`/`stringify`）**：
    - 已满足 `S4-A1` 前置，可独立在 `packages/std` 推进 `std:json`（零编译器自编译风险）并完成 `Stage 4C` 收口。
2. **随后推进 `S4-A2`、`S4-B1` 与 100x 冷态架构突破（`Phase A2/B2`）**：
    - 参考 `docs/perf_rss_100x_diagnosis.md` 逐波攻克冷态 `max_rss`（`03_infer` / `05c_uniqueness` / `emit`）与墙钟 10x–100x 优化，最后走 `S4-D4` 封关 `docs/todos_diagnosis.md` 后转入 `docs/todos_self_hosted.md`。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dgenerated-partitions=4` 与 `scripts/run_bounded.py`（`test-rx-runtime` 带 `-j2` 防并行步超 12 GB 看门狗）。
