# Plan 634 (`AR-31`) — 收窄 `state/element_storage.zx` `mut` 索引作用域并晋升 `w634-stage3`

> 严格遵守 `AR-31`（编译器修复与试点/业务迁移分提交）与零生产 `.zig` 修改（`PROD_ZIG: +0 -0`）；已保留 `scratch/` 中通过前置检查的 3 子系统试点包（`plan634_pilot.{patch,tar.gz}`），待本轮修复并晋升 `w634-stage3` 后于 Plan 635 恢复落地。全部子代理均 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"`、`--owns` 严格互斥、严禁跑 `zig build`、完成即清理。

## 阶段 0：复位试点并更新计划

- [x] 将工作区复位至干净 `HEAD`（`4f692b5d9`），保留 `scratch/plan634_pilot.{patch,tar.gz}` 完好。

## 阶段 1：2 路并发修复与回归测试（严格互斥 `--owns`）

- [x] **轨道 A (`--owns packages/genz/src/analysis/state/element_storage.zx`)**：
    - [x] 以 `markIndexedMut`（沿 `MutRef` / `MutWrite` / `MutProject` 与 `exclusivePlace` 链路仅标记实际经 `ExpressionKind.Index` 索引的可变列表）替代过宽的 `closure(placeRoot(place))`。
    - [x] 移除 `use_storage` 对标量子元素列表（如 `u8[]`/`u32[]`）的误标（仅 `state_elem || inline_rows` 进入 `state.values`），避免外部/只读 `u8[][]`/`u32[][]` 被误升格 `state_elements` 并向无 `OutOfMemory` 的只读函数注入 `allocator.alloc`。
    - [x] 通过 `./zig-out/bin/zxc format --write`、`./zig-out/bin/zxc lint` 与 `git diff --check`。
- [x] **轨道 B (`--owns packages/test/tests/ownership/mut_lowering_test.zig`)**：
    - [x] 新增 `MVS-6` 回归测试 1：纯内部隐藏 `u8[][]`、`u32[][]` 与 `u8[][]?[]` 在 `mut` builder 中被追加而不经 `mut` 索引时，冻结只读读者函数不注入 `OutOfMemory` 并保持越界异常传递。
    - [x] 新增 `MVS-6` 回归测试 2：真正对 `u8[][]` 做 `mut row = s.grid[idx]` 原地追加元素时正确原地扩容、有限分配且结果精确。
    - [x] 通过 `zig fmt`、`zig ast-check` 与 `git diff --check`。
- [x] **阶段 1 串行清理**：`kill` 清理全部子代理（`manage_subagents(Action="list")` 归零），核对 `PROD_ZIG: +0 -0`。

## 阶段 2：三阶段自举、工作区验收与提交

- [x] 清 `bootstrap-functions` 缓存完成 `w634-stage1 -> w634-stage2 -> w634-stage3` 三阶段自举，核验 `w634-stage2 == w634-stage3` 字节/SHA-256 一致。
- [x] 清缓存重建 `packages/{compiler,pkgs,cli}` 与根 `./zig-out/bin/zxc`，跑通 10 项测试套件（含 `test-mut`、`test-bt17` 常规 + `ZXC_RT_SCRUB=1 ZXC_RT_GUARD=1`、`test-m2a`、`test-m2b`、`test-simd-semantics`、`test-map-set`、`test-ownership-contracts`、`test-zc-zero-copy`、`test-state`、`test-cz1`）与 3 次空载 `smoke_stage1.py`。
- [x] 运行 `zxc format --check`、`zxc lint`、`zig fmt --check`、`test_repo_rules.py`、`check_repo_rules.py`、`audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-bin`，检查 `AGENTS.md` 健康日期，更新 `.cleanup-keep`、`plan-634.md`、`wave-634.md`、`HANDOFF.md`，全量提交并推送。
