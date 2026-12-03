# DeepThink 与 Carbon 整改及自举接力交接文档（HANDOFF）

## 1. 当前基线与执行模式

- **基线状态**：
    - `docs/deepthink_optimization.md` 已完成，[docs/carbon_diagnosis.md](../carbon_diagnosis.md) **Stage 0 `S0-D` 全部完结**（全阶段仅余 `S0-B` 的 2 个 JSON 宿主项随 `W3b` 落地）；**Stage 1 `S1-B2`、`S1-B3` 全部完结**，**`S1-B1` 全部历史测试债务清零**（`test-type-validation` 105/105、`test-type-merge` 123/123、`test-module-artifacts`、`test-nominal-origins` 全绿），`S1-A2`/`S1-A3` 除延后的跨门面/跨包项外全部落地。
    - 多级执行清单：**Carbon 整改期间严格对照 [docs/todos_diagnosis.md](../todos_diagnosis.md)**（待 Stage 1–4 全部完结后再切至 [docs/todos_self_hosted.md](../todos_self_hosted.md)）。
- **总目标链路（按 [docs/user_request.jsonl](../user_request.jsonl) 严格顺序推进）**：
    1. **Carbon 诊断整改（[docs/todos_diagnosis.md](../todos_diagnosis.md)）**：严格按前置依赖与并行组，每批次选取 **2–4 条正交、可独立归因的目录轨道**并行推进；遇清单条目与实况不符、过时或边界有误时，**必须先修订清单并在文末 Change Log 登记理由再实施，完成后即时勾选 `[x]`**。
    2. **终局全仓自举迁移（[docs/todos_self_hosted.md](../todos_self_hosted.md)）**：待 `docs/carbon_diagnosis.md` 全部整改通过 Tier-2 三阶段对照刷新引导器后，恢复大波次 Zig → RX/ZX 自举迁移并重新开启 `--wave-gate`。
- **调度模式**：`CODEX_DELEGATION=off`（已按用户要求关闭 Codex 执行者，启用 Antigravity 原生 **Swarm 编排：3 个子执行者，使用 `neon medium` / `gemini-4-neon-medium`**，详见 [skills/swarm-orchestrator/SKILL.md](../../skills/swarm-orchestrator/SKILL.md)；禁止读取或调用 `skills/codex-executor/` 调度脚本，仅独立复用 `audit_wave.py` 与 `relay_goal_session.py`）。最终集成、构建测试、门禁审计、`HANDOFF.md`、提交推送与会话接力由 Orchestrator 亲自收口。
- **接力节律与硬时间盒**：每会话固定负责 **1 个批次**（单批次硬上限 **90 分钟** 或 **2 次上下文压缩**）。全量提交推送前必须清理所有 `--serve` 与临时缓存目录，通过 `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --check-serve`，再运行 `python3 skills/codex-executor/scripts/relay_goal_session.py` 核验 `RELAY_STATUS=ok` 后立即停止。
- **固定引导器（Stage 0 / DeepThink）**：`.zig-cache/verification-tmp/deepthink-final-stage2/bin/zxc-bootstrap`
    - SHA-256：`d75f59a40eff08cdbe465b07c36f0b2e63bf76b244087f2fbc77c7464278a94f`
    - 已在 `.zig-cache/.cleanup-keep` 登记保留；所有 `zig` / `zxc` / `zxc-bootstrap` 命令前必须显式设置 `export ZXC_RESIDENT_GENERATOR=0`。

---

## 2. 本批次已落地内容与实测验收

### 2.1 本批次实际代码改动（对照 `docs/todos_diagnosis.md`）

1. **`S0-D` 全面收口**：
    - [x] `packages/compiler/build/resident/{lru.zig,modules.zig}`：单槽 `current` 升级为 8 槽 LRU 多根缓存，保留 `pending`/`publish`/`discard`/`restore`/`deinit` 引用计数不变量。
    - [x] `packages/compiler/src/backends/zig/{cache.zig,library.zig}` + `resident/state.zig`：按 `manifestDigest(library)` 隔离 `<manifest_hash>.uniqueness.memo`，保留 `Cache.initPersistent` 签名兼容。
2. **`S1-B1` 历史测试债务清零 + `TypeHashIndex` 收口 + `StringInterner` 底座**：
    - [x] `packages/core/src/facade.zig` 增设 `value_out` 与 `executeDirect` 零分配值返回路径；`zx/ir/validate.zig` 改走 `executeDirect`，`zx/analysis/semantic/merging/commit.zig` 入口增设零分配 `hasValidShape()` 预拒。
    - [x] 更新过时测试断言：`shape_test.zig`（`native_reference first <= 1`）、`preflight/prefix_test.zig` + `fixture.zig`（10 标签含 `.tagged_union`）、`preflight/resources_test.zig:84`（对齐 `merge.rx` 前缀优先不变量）、`artifact/frontier/oracle.zig`（补 `.tagged_union`）、`nominal/suffix/*`（迁至 `copyValidated`/`borrow`）。
    - [x] `packages/core/src/bytes/{intern.zig,intern/table.zig}` + `core/src/root.zig` 落地 `StringInterner`（`StringId: u32`）及 `packages/test/tests/core/string_interner_test.zig`（待接入词法与 `TypeTable` 字段名列）。
3. **`S1-B2` 全面完结（RX 合一与约束求解器）**：
    - [x] `rx/analysis/inference/{nodes.zig,types.zig}`：补齐按秩合并（`rank: u8`）+ Tarjan 路径折半。
    - [x] `rx/analysis/inference/{occurs_state.zig,unification/occurs/*}`：跨调用 `seen_epoch` 轮次戳替代单次 `memo_slot.zx` 哈希分配（物理删除 `memo_slot.zx`）。
    - [x] `rx/analysis/inference/{watchlist.zig,watchlist/wake.zig,solve/step_watchlist.rx}` + `rx/analysis/project/constraints*`：落地 Per-Variable Watchlist 延迟约束唤醒队列与 `step_scratch` 复用。
4. **`S1-B3` 全面完结（隔离 `ModuleTypeBuilder` 与红绿早期截断）**：
    - [x] `zx/modules/{artifact/type_builder*,project/execution/entry.zig}`：落地隔离 `ModuleTypeBuilder` 消除全局 `project.types` 反向扫描。
    - [x] `rx/analysis/project/{history.zig,mixed/{cutoff*,relocate*,reuse}.zig}`：基于 `interface_digest` 落地红绿早期截断（Early Cutoff）与线性 `local_to_global_type` 重定位。
5. **`S1-A2` / `S1-A3` 余项收口**：
    - [x] `core/src/ir/fingerprint/`：落地 `write/*.zx` 单缓冲直写 + `block.zx` 4 KiB 缓冲 `sha256Parts` 流式哈希，删除 `optional_word.zx`/`sentinel_words.zx`。
    - [x] `core/src/{control_table,function_table}/storage.zig` 跳过零增量预留；`zx/ir/canonical/refinement/assume.zx` 改为批量零填充。
    - [x] `genz/src/node/{span_pool.zig,storage.zig}` + `builder.zig` 落地 1024-entry `SpanPool`；`genz/src/printer/text/{integer,quoted}.zx` + `render.zig` 单趟整数提取、分块 ASCII 拷贝与多批容量预估（`expression_map.zig` `Table` 彻底删除与 `ExternalFunctionTable` 跨包拆分均已登记延后）。

### 2.2 本批次实测验收（`export ZXC_RESIDENT_GENERATOR=0`）

- **静态与门禁审计**：
    - `zig ast-check`（全部变更/新增 `.zig`）：PASS（`AST_FAIL=0`）
    - `zxc fmt --check` & `zxc lint`（全部变更/新增 `.rx`/`.zx`）：PASS（`FMT_LINT_FAIL=0`）
    - `audit_wave.py --base HEAD --check-serve`：`AUDIT=PASS`（`MAX_SINGLE=+49 <= 50`、`SEED_NET=+0`、`unref=0`、全部 4 条架构防退化硬门禁 `= 0`、`prot_empty=True`、`diff_check=ok`、`serve_procs=0`）
- **自编译与回归套件（`stage0 = deepthink-final-stage2 -> stage1`）**：
    - `stage1` 构建（`ReleaseSmall -Dgenerated-partitions=4`）：PASS
    - `stage1` 30s 限时 `main.json` 冒烟探活：PASS（`12 entries, 4757 modules analyzed, 3492 function files, 3505 generated; infer 2220ms, emit 3828ms, write 216ms`）
    - **4 项历史测试债务全绿（`ReleaseSmall -Dgenerated-partitions=4`）**：`test-type-validation`（105/105 PASS）、`test-type-merge`（123/123 PASS）、`test-module-artifacts`（PASS）、`test-nominal-origins`（PASS）
    - **核心包与定向矩阵全绿**：`packages/compiler test`（`ReleaseSafe`）、`packages/cli test`（`ReleaseSafe`）、`packages/pkgs build`（`ReleaseSafe`）、`test-types-sharding`、`test-cache-codec`、`test-semantic-cache`（0 泄漏）、`test-library-codec`、`test-module-generation`、`test-function-analysis`、`test-link-boundaries`、`test-parse-cache`（以上 `ReleaseSmall`）、`test-persistent-cache`（5/5 `ReleaseSafe`）、`test-rx-state-app`（8/8 `ReleaseSafe`）、`string_interner_test.zig`（2/2）。

---

## 3. 下一会话执行指令（严格对照 `docs/todos_diagnosis.md`）

1. **Swarm 编排模式**：`CODEX_DELEGATION=off`，先读 `skills/swarm-orchestrator/SKILL.md`，用 `swarm(action="models", all=true)` 确认 `gemini-4-neon-medium`，拉起 **3 个 `neon medium` 子执行者**按互不重叠目录并行推进。
2. **建议下一批次选轨（控制在 3 条正交轨道，闭合 `W1a` + 推进 `W1c` / `W3c`）**：
    - **轨道 1（闭合 `S1-A1`：`Canonical Layout` + AST 直出 64 桶分片 + 删除 `types.zig` / `parse.zx` & `partition/scanning/` 余留）**：覆盖 `packages/genz/src/{zx/types.zig,analysis/names,analysis/types}`、`packages/compiler/src/backends/zig/{output*,modules.zig,partition/scanning}`（注意：涉及生成分片与导入拓扑变更，收口按 Tier 2 跑 `stage1 -> stage2 == stage3` 核验并刷新固定引导器）。
    - **轨道 2（`S1-C2` 底座哈希表统一与 Jump Consistent Hash 分区）**：`packages/core/src/{integer/map,u64_map,bytes/index}`（1B H2 + `mix64` + 位掩码 + 批量零初始化 + 单次探测 `findOrPrepareSlot`）与 `packages/compiler/build/partition/plan.zig`（二级目录 Jump Consistent Hash；核验 `build/parser.zig` `-fno-llvm` 现状）。
    - **轨道 3（独立正交推进 `W3c`：`S3-C1` 增量管道 `z3 -in` 或 `S3-C2` HardwareGraphBuilder + Verilog RTL，或 `S1-B1` `StringInterner` 接入词法/字段名）**：与轨道 1/2 零文件重叠，可同步推进。
3. **验证与交棒**：
    - 所有 `zig`/`zxc`/`zxc-bootstrap` 命令强制 `export ZXC_RESIDENT_GENERATOR=0`；提交前必过 `audit_wave.py --base HEAD --check-serve`（`AUDIT=PASS`，`MAX_SINGLE <= +50`，`SEED_NET <= 0`，`serve_procs=0`）与 `git diff --check`。
    - 全量提交推送（英文 conventional `feat(...)` commit，严禁含 `Wave`/`wave`），确认工作区干净且无未推送提交后，运行 `python3 skills/codex-executor/scripts/relay_goal_session.py`，核验 `RELAY_STATUS=ok` 与 `NEW_CONVERSATION_ID` 后立即停止。
