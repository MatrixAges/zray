# Plan 627 — 清零 `DX-62` 与 `DX-44` 全部存量测试失败项及修复跨清单堆来源缓存键碰撞

> **前置基准**：`HEAD = bece3b2ca` · Pinned `stage0` = `w626-stage3` (`17,534,624 B`, SHA-256 `cf8e679939d45df956a5c26db102a4a9d0bc10839b1e80c133bca2d3685d66af`)
> **目标**：修复 `FixedArray` 误置局部 scratch 分配（`test-m2a(2)`）、更新原生 `.rx` 入口缓存单元计数预期（`test-native-generation`）、同步 210 条过期 `conformance-frontend` 清单，并修复单函数缓存指纹遗漏 `heap_first`/`heap_flags` 导致的跨清单并行缓存碰撞问题（`mark_ids.zx` `direct = true/false` 16B 波动），零新语法、零生产 Zig 修改（`PROD_ZIG: +0 -0`）。

## 并发轨道（严格互斥 `--owns` 内置 `Gemini Hydrogen (High)` 子代理轨道）

- [x] **轨道 1 (`--owns packages/genz/src/analysis/uniqueness/order`) — 排除 `kind_fixed_array` 的 `placement_prefilter` 与 `placement_candidate`**：
    - [x] `placement_candidate.zx`：导入 `kind_fixed_array`，在 `ExpressionKind.List` 分支前置 `types.kinds[type_id] == kind_fixed_array => false`。
    - [x] `placement_prefilter.zx`：导入 `kind_fixed_array`，两处 `ExpressionKind.List` 判定均排除 `kind_fixed_array`（保留 `ExpressionKind.Template` 语义）。
- [x] **轨道 2 (`--owns packages/test/tests/incremental/generation_runtime packages/test/tests/ergonomics`) — 同步 `native_test.ts` 与补强 `m2a` 结构断言**：
    - [x] `native_test.ts`：对齐 `.rx` 入口 4 单元生成事实，更新 `stats` 预期为 `[4, 0, 0, 4, 0, 0]` / `[0, 4, 4, 0, 0, 0]` / `[1, 3, 3, 1, 0, 0]`。
    - [x] `m2a_system_memory_test.zig`：在 `M2-a(2)` 零分配用例补加 `zx_scratch_arena` 与 `zx_scratch_allocator` 零发射结构断言。
- [x] **轨道 3 (`--owns packages/test/src packages/test/tests/language packages/test/upstream/reviews`) — 同步 4 组前端一致性目录生成器与期望结果**：
    - [x] `generate_operator_types.ts`、`generate_relational_string_order.ts`、`generate_object_computed.ts`、`generate_match_scalars.ts` 全部同步并重生成对应 `.jsonl`（210 条）与 review 文件。
- [x] **轨道 4 (`--owns packages/compiler/src/backends/zig/fingerprint`) — 将 `heap_first`/`heap_flags` 纳入单函数与被调参考缓存指纹**：
    - [x] 新增 `fingerprint/heap_flags.zx`，按区间 `[first[row], first[row + 1])` 编码布尔堆来源标志切片（越界或空时安全退回 0 长度）。
    - [x] `unit/request/model.zx`（`Effects`）、`body/model.zx`（`Calls`）与 `unit/request/context.zx` 透传 `heap_first: u32[]` 与 `heap_flags: bool[]`。
    - [x] `unit/function_key.rx` 将 `../heap_flags` 编码接入 `dual_digest` `body_parts`；`reference.zx` 对被调索引 `calls.expressions.length + index` 编码输出堆标志并拼入 `body`。

## 串行收口验收（主控执行）

- [x] 轨道 4 完成后立即 `kill_all` 清理，重编 `w627-stage1` -> `w627-stage2` -> `w627-stage3` 验证逐字节一致（`stage2 == stage3`）。
- [x] 空载 3× `smoke_stage1.py` 通过且无回退；跑通 `test-m2a`（9/9）、`test-private-functions`（13/13）、`test-module-generation`（28/28）、`test-cz1`（65/65）、`check-catalogs` 与 `test-frontend`（6,693/6,693）。
- [x] 全包测试与构建（`compiler -p4/-p0`、`pkgs`、`cli`、根 `zig build -Dstage0=...`、`native_test.ts` `1/1`、`runtime_test.ts` `3/3`）全绿。
- [x] 完成 `format:check`、`test:rules`、作用域 `zxc lint`、`check_repo_rules.py`、缓存清理与 `.cleanup-keep` 更新、勾选 `[x] DX-62` 与 `[x] DX-44`、更新 `wave-627.md` / `HANDOFF.md`、通过 `audit_wave.py --diagnosis-gate` 后提交推送。
