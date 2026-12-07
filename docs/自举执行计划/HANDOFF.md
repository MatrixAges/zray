# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（**`Stage 1`、`Stage 2`、`Stage 3`、`Stage 4C` 全部 `[x]`**，余 **`Stage 4`** 的 `S4-A2`、`S4-B1`、`S4-D4` 及 100x 冷态 `max_rss` / 墙钟架构升级 `Phase A2/B2`；`docs/todos_diagnosis.md` 尚未全部 `[x]`，严禁提前启动 `docs/todos_self_hosted.md` 删 Zig 自举任务）。
- **固定 `stage0` 引导器**：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（`11.47 MB`，SHA-256 `9427e23ce8009d69f54d175f1d101308ff4a2afafd5bd36db42f80eececd5df4`）。
- **最新实测（`S4-C3 std:json` Tier 1 增量 `stage1` · `main.json` · `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `smoke_stage1.py --bin packages/compiler/zig-out/bin/zxc-bootstrap`：**`wall = 7.52s`、`max_rss = 535 MB`、`bin = 12.50 MB`** — **`STAGE1_SMOKE=PASS`**。

## 2. 本波已完结项（`Stage 4C` `S4-C3 std:json` & `Stage 4C` `[x]`）

1. **`std:json` 接口与 RFC 8259 零拷贝实现（`packages/std/{modules.json,interfaces/json.d.zx,src/json/*}`）**：
    - 新增 `std:json` 导出递归 `JsonValue` / `JsonMember` 与纯值并发 `parse` / `tryParse` / `stringify` / `stringifyPretty`；无转义字符串零拷贝共享输入切片，所有 `ArrayList` 解析块内严格界定 `errdefer` 作用域至 `append` 前，杜绝分配失败二次释放。
2. **`genz` 递归 `TaggedUnion` 环路守护（`packages/genz/src/analysis/state/duplicates.zx`）**：
    - 为 `Optional(JsonValue)` 等入口进入的 `Kind.TaggedUnion` 补全 `state.seen` 同代重访断路，阻止 `JsonValue <-> JsonValue[]` 在 `FunctionFacts` 无限压栈。
3. **测试与门禁**：
    - 新增 `packages/test/tests/standard/resources/json_test.zig` 与 `packages/test/build/standard_json.zig` + `tests/standard/json/*`，`test-standard-json`、`test-recursive-types`、`test-tagged-union`、`test-type-validation`、`packages/compiler` `zig build test` 及 `audit_wave.py`（`AUDIT=PASS`）、`check_repo_rules.py`（`REPO_RULES=PASS`）全绿。

## 3. 下一步聚焦路线（在当前手动 `/goal` 会话直接续跑）

1. **推进 `Stage 4A` `S4-A2`（零拷贝 `slice`、循环字符串拼接融合与 `--warn-loop-copy`）或 `Stage 4B` `S4-B1`（`Map<K,V>`/`Set<K>`）及 100x 冷态架构优化（`Phase A2/B2`）**：
    - 按 `docs/todos_diagnosis.md` 依赖与正交性选取下一步重点聚焦轨道，结合 `docs/perf_rss_100x_diagnosis.md` 持续推进冷态 `max_rss` 与墙钟提速，直到 `docs/todos_diagnosis.md` 100% `[x]`（含 `S4-D4`）后转入 `docs/todos_self_hosted.md`。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dgenerated-partitions=4` 与 `scripts/run_bounded.py`（`test-rx-runtime` 等多步目标可带 `-j2` 防并行步超 12 GB 看门狗）。
- 已知基线无关红灯：`packages/test/tests/standard/resources/child_process/allocation.zig` 与 `fs/metadata_test.zig` 在完整 `test-standard-resources` 中预存编译失败（留待 `S4-D4` 矩阵清零波专项修复）。
