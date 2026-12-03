# DeepThink 与 Carbon 整改及自举接力交接文档（HANDOFF）

## 1. 当前基线与执行模式

- **基线状态**：
    - `docs/deepthink_optimization.md` 已完成，[docs/carbon_diagnosis.md](../carbon_diagnosis.md) **Stage 0 核心已完成**（余 2 个可并行小项见 [docs/todos_diagnosis.md](../todos_diagnosis.md)）；**Stage 1（`W1a`/`W1b` 首轮并行批次）已完成核心落地并收口**。
    - 新的多级执行清单已就位：**Carbon 整改期间严格对照 [docs/todos_diagnosis.md](../todos_diagnosis.md)**（待 Stage 1–4 全部完结后再切至 [docs/todos_self_hosted.md](../todos_self_hosted.md)）。
- **总目标链路（按 [docs/user_request.jsonl](../user_request.jsonl) 严格顺序推进）**：
    1. **Carbon 诊断整改（[docs/todos_diagnosis.md](../todos_diagnosis.md)）**：严格按前置依赖与并行组，每批次选取 **2–4 条正交、可独立归因的 `--owns` 轨道**并行推进；遇清单条目与实况不符、过时或边界有误时，**必须先修订清单并在文末 Change Log 登记理由再实施，完成后即时勾选 `[x]`**。严格遵循“先实现并提交，再单开性能调优批次”（不在实现批次无上限追逐微基准）。
    2. **终局全仓自举迁移（[docs/todos_self_hosted.md](../todos_self_hosted.md)）**：待 `docs/carbon_diagnosis.md` 全部整改通过 Tier-2 三阶段对照刷新引导器后，恢复大波次 Zig → RX/ZX 自举迁移并重新开启 `--wave-gate`。
- **调度模式**：`CODEX_DELEGATION=on`、`CODEX_SPEED_TIER=ultrafast`、`CODEX_CONCURRENT=6`（按 [ORCHESTRATOR.md](../../skills/codex-executor/ORCHESTRATOR.md) / [SKILL.md](../../skills/codex-executor/SKILL.md) / [RULES.md](../../skills/codex-executor/RULES.md) 全权委托本机 Codex 执行；禁止调用 `swarm`）。主控源码直接改动累计 `≤ 8` 次、增量 `bootstrap-stage` 重试 `≤ 3` 次，根因复杂时直接拆单回派 `gpt-6.2-sol`（必要时先派 1 个 `gpt-6.2-astra --research`）。
- **接力节律与硬时间盒**：每会话固定负责 **1 个批次**（单批次硬上限 **90 分钟** 或 **2 次上下文压缩**，触及且核心正确性通过即清理探针、提交推送并交棒）。全量提交推送前必须清理所有 `--serve` 与临时缓存目录，通过 `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --check-serve`，再运行 `python3 skills/codex-executor/scripts/relay_goal_session.py` 核验 `RELAY_STATUS=ok` 后立即停止。
- **固定引导器（Stage 0 / DeepThink）**：`.zig-cache/verification-tmp/deepthink-final-stage2/bin/zxc-bootstrap`
    - SHA-256：`d75f59a40eff08cdbe465b07c36f0b2e63bf76b244087f2fbc77c7464278a94f`
    - 已在 `.zig-cache/.cleanup-keep` 登记保留；所有 `zig` / `zxc` / `zxc-bootstrap` 命令前必须显式设置 `export ZXC_RESIDENT_GENERATOR=0`。

---

## 2. 本批次 Stage 1 已落地内容与实测验收

### 2.1 本批次实际代码改动（对照 `docs/todos_diagnosis.md`）

1. **`S1-A1` 类型分片与可达图（部分完结）**：
    - [x] `compiler/src/backends/zig/output/type_shards/`（`buckets.zx` 等）按 `layout_hash` 高 6 位收缩为 64 个固定桶 `abi_00..3f`，并由 `output.zig` 以 16 shard 分批构建与释放 `batch_arena` / `finish` arena。
    - [x] `compiler/src/backends/zig/regular_calls/`（`index.rx`、`build.zx`、`select.zx`）切换至基于 `genz/src/analysis/types/reachability/` IR `references.Graph` 的静态可达图，物理删除 9 个 `"zxc_module_"` 文本扫描模块（`scan_sources.rx`、`scan.zx`、`open.zx`、`probe.zx`、`ranges.zx`、`scan_work.zx`、`source.zx`、`zero_buckets.zx`、`const.zx`）。
    - [ ] 待续：`genz/src/zx/types.zig` Canonical 64-bit 去重、AST 直出分片并删除顶层 `types.zig` 与 `type_shards/source/parse.zx`、以及 `partition/scanning/` 余留清理。
2. **`S1-A2` / `S1-A3` 生成器存储、流式指纹、冷热分表与 XML（部分完结）**：
    - `genz/src/node/{storage,columns}.zig` 改为 `Storage.append` + `appendDirect`（`reserveHeaders` + `appendAssumeHeaderCapacity`）；`genz/src/zx/{expression_map,iteration_value/read_counter,state_value/root}.zig` 增加 `DenseReadCounter`、去掉 `expression_map.zig` 中的 `generated_cache_facade` 与重复同值写哈希、`state_value/root.zig` 直写转换结果；`genz/src/{render.zig,printer/chunks.zx,printer/text/quoted.zx}` 统一单 `u8[]` 输出并以 256 声明分批刷新 + 首批容量预留（余留 `expression_spans` 池、`Table` 回退清理、SIMD ASCII 与 24B 栈整数待续）。
    - `core/src/memory/rows.zig` 改为 `@mulWithOverflow`/`@addWithOverflow` + 冷路径 `boundsError()`；`core/src/ir/fingerprint/block.zx` 改为显式迭代栈 + 单一 `.exclusive` `u8[]` 线性拼接消除 `bytes.join`；`core/src/function_table/storage.zig` 静态复用 4 个空描述符常量（余留 4 KiB 栈流式、`control_table`、`ExternalFunctionTable` 与 `assume.zx` 待续）。
    - [x] `dsl/src/xml/parser.zig` 无转义属性/文本段直接零拷贝借用原源码子切片（`value`、`normalizeText`）。
3. **`S1-B1` 对象校验、零拷贝 `.splice` 与增量类型索引（部分完结）**：
    - [x] `genz/src/analysis/expressions/read/splice_removed.zx` 与 `collections/splice/build.rx` 在只读 `[1]` 路径跳过 `prepare` 直接走 `slice` 零拷贝视图。
    - [x] `compiler/src/zx/analysis/analyzer/expressions/objects/{conform,finish}.zx` 改为排序索引 + 双指针/二分查找（`>= indexed_field_minimum`）。
    - 已落地 `compiler/src/zx/analysis/{types.zig,types/hash_index.zig,types/index_refresh.zig,semantic/types/index/*,semantic/merging/*,modules/link/types.zig}` `TypeHashIndex` 及相关调用方优化；因既有 `test-type-merge` preflight 测试尚存历史失败，清单项暂维持 `[ ]` 待与基线债务一并收口全绿。
4. **`S1-B2` RX 合一与调度优化（部分完结）**：
    - `rx/analysis/inference/types.zig` `root()` 升级为 Tarjan 路径折半（Path Halving），新增 `watchObject` 就绪追踪、`expectFields` 批注册与 `Step` `64 KiB` arena `reset`；`rx/analysis/project/constraints.zig` 将 4 类 `.Objects` 读取迁入 RX 循环，显著减少 `main.json` 求解迭代数；`rx/analysis/inference/unification/occurs/contains.zx` 增加单次遍历 `Memo`；`rx/analysis/project/{mixed/ahead.zig,source_graph/*}` 增加单模块快路径、惰性 worker arena 与规范路径复用（按秩合并、`seen_epoch` 跨调用轮次戳与 Watchlist 待续）。
5. **`S1-B3` `ZXCM` 8B 对齐二进制缓存与带库语义缓存（核心完结）**：
    - [x] `zx/modules/semantic_cache/{codec.zig,binary/*}` 重写为 8B 对齐二进制 `ZXCM` 格式（`96B Header` 含双 SHA-256 摘要与 `Wyhash` + `16B SectionEntry`）。
    - [x] `zx/modules/project.zig` 借助 `CompiledContext.digest` 将 `compiled_libraries` 公开签名摘要混入 `context_digest` 并放开带库工程语义缓存复用（`ModuleTypeBuilder` 与 Red-Green Early Cutoff 待续）。
6. **`genz` 唯一性分析热路径优化（辅助提速）**：
    - `genz/src/zx/uniqueness/`（`summaries.zig`、`program/{driver,visits,cold,bodies}.zig`、`work.zig`）与 `analysis/uniqueness/memo/encoding/cold/*` 合并单次 callee 哈希、轮间复用 `Revisions`/`cold.memo`、同字节跳过更新以降低 `FA.uniq` 与并发 RSS。

### 2.2 本批次最终代码状态下的实测数据（`export ZXC_RESIDENT_GENERATOR=0`）

- **静态与门禁审计**：
    - `zig ast-check`：全部变更与新增 `.zig` 文件通过（`AST_CHECK_FAILED=0`）
    - `zxc fmt --check` & `zxc lint`：全部变更与新增 `.rx`/`.zx` 文件通过（`ZXC_FMT_LINT_FAILED=0`）
    - `git diff --check`：零格式异常
    - Debug 探针清理：源码中已清除所有临时 `TIME` / `PROBE` / `dbg_` 调试输出；`run_codex.sh --list-active` 为空
- **自编译与冷 `main.json` 内存/性能**：
    - `stage0 (deepthink-final-stage2) -> stage1`（`ReleaseSmall -Dgenerated-partitions=4`）：构建通过 + `--standard-abi` 冒烟通过
    - `stage1 -> stage2`（`ReleaseSmall -Dgenerated-partitions=4`）：构建通过；`stage1` 输出：`12 entries, 4754 modules analyzed, 0 reused, 3488 function files, 3429 generated, 72 reused; infer 2644ms, emit 4281ms, write 756ms`
    - `stage2` 直接运行冷 `main.json`（`/usr/bin/time -l`，4 分区）：
      `12 entries, 4754 modules analyzed, 0 reused, 3488 function files, 3501 generated, 0 reused; infer 2041ms, emit 3767ms, write 697ms`
      `7.04 real, 15.80 user, 2.50 sys | maxrss = 560,922,624 B (534.94 MiB <= 550 MiB) | footprint = 555,896,888 B (530.14 MiB) | 302.96B insns | 64 type shards`
- **核心包测试结果（以 `stage2` 作为 `-Dstage0`）**：
    - **通过**：`packages/dsl example`、`packages/pkgs`（`ReleaseSafe -Dgenerated-partitions=4`）、`packages/compiler test`（`ReleaseSafe -Dgenerated-partitions=4`）、`packages/cli test`（`ReleaseSafe -Dgenerated-partitions=4`）、`packages/test`（`ReleaseSmall`: `test-types-sharding`, `test-cache-codec`, `test-semantic-cache`, `test-library-codec`, `test-module-generation`, `test-function-analysis`, `test-link-boundaries`, `test-parse-cache`；`ReleaseSafe`: `test-persistent-cache` 5/5, `test-rx-state-app` 8/8）。
    - **实测暴露的既有历史测试基线问题（均早于本批次改动引入，已在 [docs/todos_diagnosis.md](../todos_diagnosis.md) 单列修复项）**：
        1. `test-type-validation`（4 组二进制 104 例 `OutOfMemory`）与 `test-type-merge` `preflight/resources_test.zig:60`（`expected error.InvalidModule, found error.OutOfMemory`）：源于 `5c98d1196` 将 `validate.zig` / `commit.zig` 改为 `zx.facade.Operation`，而 `packages/core/src/facade.zig:43` `boxed` 分支会先调用 `allocator.create(VOut)`，击穿 `FailingAllocator(fail_index = 0)`。
        2. `test-type-merge` `preflight/resources_test.zig:84`（`expected error.OutOfMemory, found error.InvalidModule`）：`merge.rx`（`74052ddc3`/`5c98d1196`）先检查 `preflight/prefix` 后在 `commit.zig` 分配 `mapping`。
        3. `2ec43816ed`（`native_reference first <= 1`）与 `1fd58b851`（`tagged_union = 9`）与 `nominal_origins` 重构遗留过时测试：`shape_test.zig:257`（`expected false, found true`）、`preflight/prefix_test.zig:26`、`test-module-artifacts` 编译错（`artifact/frontier/oracle.zig:37` 缺少 `.tagged_union` 分支）、`test-nominal-origins` 编译错（`suffix*` 仍调用已移除 `items.append`）。

---

## 3. 下一会话执行指令（严格对照 `docs/todos_diagnosis.md`）

1. **严格按清单推进**：通读 [docs/todos_diagnosis.md](../todos_diagnosis.md) 的前置依赖与并行组说明（Rectification 期间不得提前跳入 [docs/todos_self_hosted.md](../todos_self_hosted.md)）。若发现某 Todo 描述与源码实况或实验结论不符，**必须先修订 [docs/todos_diagnosis.md](../todos_diagnosis.md) 并在 Change Log 登记理由再实施，验收通过后即时勾选 `[x]`**。
2. **建议下一批次选轨（控制在 2–4 条正交 `--owns` 轨道，不塞全栈）**：
    - **选项 A（优先建议：闭合 Stage 1 余项 + 清空历史测试债务）**：
        1. **轨道 1（修清既有测试债务 + 收口 `S1-B1` `TypeHashIndex` & `StringInterner`）**：修复 `facade.Operation` `boxed` / `validate.zig` / `commit.zig` 零分配拒绝路径、更新过时测试（`shape_test.zig:257`、`preflight/prefix_test.zig:26`、`artifact/frontier/oracle.zig:37`、`nominal/suffix*`），验证 `test-type-validation`、`test-type-merge`、`test-module-artifacts`、`test-nominal-origins` 全绿并勾选 `S1-B1`！
        2. **轨道 2（收口 `S1-A1` / `S1-C1` 边界：`Canonical Layout` + `types.zig` 直出替代 `parse.zx`）**：完成 `genz/src/zx/types.zig` Canonical 64-bit 去重并移除 `types.zig` 全量重导出与 `type_shards/source/parse.zx`，消除残余分片重解析（`--owns`：`compiler/src/backends/zig/{output*,modules.zig}`、`genz/src/zx/types.zig`）。
        3. **轨道 3（Stage 0 并行余项 + `S1-A3` 余项）**：`compiler/build/resident/modules.zig` 8 槽 LRU 多根缓存、`backends/zig/cache.zig` 清单隔离 `.uniqueness.memo`、`core/src/{control_table,function_table}`、`assume.zx` `bytes.zeros`（与前两轨 `--owns` 完全正交）。
    - 如某独立大项（如 `W3c` 的 `verification/` 或 `backends/{hardware,verilog}`）正交插空并行亦可，但每波严格控制 2–4 条清晰可归因轨道。
3. **验证与交棒**：
    - 若收口 `W1a`/`W1c` 涉及 `types.zig` 分片或门面协议变更，须按 Tier 2 执行 `stage0 -> stage1 -> stage2 == stage3` 逐字节校验后再刷新 `.zig-cache/.cleanup-keep`；常规局部波按 Tier 1 验证并控制时间盒 `≤ 90 分钟`。
    - 提交前必过 `audit_wave.py --base HEAD --check-serve`（`AUDIT=PASS`，`MAX_SINGLE <= +50`，`SEED_NET <= 0`，`serve_procs=0`）与 `git diff --check`，`git add -A` 全量提交推送（英文 conventional commit，**严禁含 `Wave`/`wave`**），确认干净工作区后运行 `python3 skills/codex-executor/scripts/relay_goal_session.py` 并立即停止。
