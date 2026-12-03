# 自举接力交接文档（HANDOFF）

> 本文件遵循“单文件覆写不堆叠”原则，仅记录当前最新基线、刚完成波次交付与下一波可执行计划。开始新波前请先阅读 `AGENTS.md` 与 `docs/todos_diagnosis.md`。

## 1. 当前基线与环境状态

- **起跑基线**：`master@44059f4d5`（本波收口完成后以当前 `master` 最新提交为下波起点）。
- **固定引导器（`stage0`）**：`.zig-cache/verification-tmp/wave-stage2/bin/zxc-bootstrap`（SHA-256: `ea4a6db81a21f16993a0ee1fd386eb108afafb65ddaf79db341c0f87cc536e6e`，登记于 `.zig-cache/.cleanup-keep`，连同 `deepthink-final-stage2`、`wave142` 一并保留）。
- **任务清单总体进度（`docs/todos_diagnosis.md`）**：
    - **已完成**：Stage 0 全项；Stage 1 `S1-A1`、`S1-B2`、`S1-B3`、`S1-C2`、`S1-C3a`、`S1-C3c`；Stage 3 `S3-B1`、`S3-B2`、`S3-C1`、`S3-C2`。
    - **进行中 / 未完成**：
        - Stage 1 余项：`S1-C1`（原生/宿主层导出全量切换为单产物多符号 `library.zig`）、`S1-C3b`（`CompactNode` + `extra_data` 与 `SyntaxOrder` 反转遍消除），以及后续 `S1-B1` / `S1-C4` / `S1-A2` / `S1-D*`、`Stage 2`、`Stage 4`。
        - 后续总终局自举阶段：`docs/todos_self_hosted.md`（待 Carbon Stage 1–4 收口后进入）。

## 2. 本波已完成交付

本波按 **3 轨并行（Swarm `neon medium`）** 落地并附加修复验收暴露的 3 处 `master` 原有回归：

1. **轨道 `S1-C3a`：双轨解析器收口与逆序 `Hint[]` 遍消除**
    - 物理删除旧手写前端 `packages/compiler/src/zx/frontend/parser.zig`（`-1,426` 行）与无引用死代码 `packages/compiler/src/zx/modules/declarations.zig`（`-116` 行）。
    - 抽离 `Template.interpolationEnd`（`packages/compiler/src/zx/frontend/format_xml.zig`）与 `StringLiteral.decode`（`object_selection.zig`），并更新 `combinators_test.zig` 与 `packages/test/{build/type_parser.zig,tests/bootstrap/type_parser}`。
    - 在 `packages/compiler/src/zx/frontend/parser/expressions/**` 与 `prepare.rx` 消除反向 `Hint[]` 扫描与 `.reverse()`。
2. **轨道 `S1-C3c`：RX 属性 `ParsedRxAttrs` 单次解析与 `rx/schema` 整树单次批量校验**
    - `packages/compiler/src/rx/analysis/project/{prepare.zig,constraints.zig}` 与 `flow_compile.zig`、`rx/analysis/expression/fast_path/**` 落地 `ParsedRxAttrs` 单次解析复用与纯路径快速识别。
    - 新增 ZX 整树校验实现 `packages/compiler/src/rx/schema/tree/{validate,node_attributes,child_count,child_at}.zx`，接入 `RxValidateTree` 与 `packages/compiler/src/rx/checks.zig`。
3. **轨道 `S3-B2`（异步余项收口）：Node N-API 零拷贝异步闭环**
    - 在 `packages/genz/src/analysis/host/node/**`、`packages/napi/src/api.zig`（`+43` 行）及 `packages/test/tests/targets/napi/async/{ownership,protocol}.ts` 补齐属性/标签 `napi_ref` 预缓存、预创建 `async_resource_name`、单块嵌入 `AsyncJob`、异步 `ArrayBuffer` pin、原生 `napi_deferred` Promise 及静态特化编解码接线。
4. **轨道 `S3-C1`（余项收口）：Z3 增量求解器超时与按需取值**
    - `packages/compiler/src/verification/solver/session.zig`（`+46` 行）补齐单次查询 `(set-option :timeout 10000)` 与 `(get-value ...)` 按需提取（保留 `(get-model)` 回退）。
5. **验收暴露的 3 处 `master` 原有缺陷修复**
    - `packages/compiler/src/zx/analysis/analyzer/source/literal.zx`：`ExprKind.String` 切片改用 `node.name`（`0..in.bytes.length`）替代 `node.span`（`0..in.literal_end`），修复 `literals/empty.rx` `u64` 溢出与 `literals/unicode_entities.rx` `InvalidUtf8`。
    - `packages/compiler/src/rx/analysis/flow_compile.zig`：`ParallelTask.compile` 在 `work.publish(...)` 前更新 `work.parent.next_binding = @intCast(checked_program.result_row + 1);`，修复 `parallel_objects`、`parallel_mixed` 与 `nested_independent_return`。
    - `packages/genz/src/analysis/inline/selection/walk.zx`：`StatementKind.Parallel` 改推入 `children({ table, id: branch_id })`，避免内联器将顶层并行分支 `.Call` 替换为 `.Scope` 导致 `void_parallel_task` / `parallel_objects` 触发 `FunctionRequestsPush` 越界或 OOM。

## 3. 本波验证记录（Tier 1 快验）

- **格式 / Lint / AST**：`FMT_LINT=78 AST_CHECK=17` 全部通过（exit 0）。
- **架构门禁与工作量审计**：代码定稿后 `audit_wave.py --base HEAD --wave-gate --check-serve && git diff --check` 返回 `AUDIT=PASS POW=PASS`，`PROD_ZIG: +343 -1604 NET=-1261 RATIO=0.2138 DEL_FILES=2`，`MAX_SINGLE: +46 (packages/compiler/src/verification/solver/session.zig) CAP<=50`，`SEED_NET: +0`，`EFF_RX_ZX: +1139`，`op_switch=+0`，`entries=+0`，`serve_procs=0`。
- **增量单测与 CLI/N-API 构建**：`packages/compiler` `zig build test`、`packages/cli` `zig build install test`、`packages/napi` `zig build`（均带 `-Doptimize=ReleaseSafe -Dstage0=.zig-cache/verification-tmp/wave-stage2/bin/zxc-bootstrap -Dgenerated-partitions=4`）返回 `BATCH_A=PASS`（exit 0）。
- **定向回归套件（`packages/test` 17 项，ReleaseSmall + `-Dgenerated-partitions=4`）**：`test-type-parser`、`test-expression-preparation`、`test-rx-attributes`、`test-rx-task-output`、`test-rx-parallel-runtime`、`test-rx-parallel-inference`、`test-rx-text`、`test-rx-inference`、`test-rx-formatting`、`test-rx-runtime`、`test-verification`、`test-public-verification`、`test-enum-verification`、`test-gateway`、`test-application-json-gateway`、`test-napi-protocol`、`test-napi-bindings` 全部通过。
- **自举增量冒烟**：新编 `w1c-stage1` 驱动 `zig build bootstrap-parser -Dgenerated-partitions=4`（120s 限时）返回 `SMOKE=PASS`（`12 entries, 4830 modules analyzed, 3574 generated`），临时 `w1c-stage1` 目录已清理。
- **Tier 1 跳过项提醒**：本波为 Tier 1 常规波，跳过了 `stage2`/`stage3` 三阶段逐字节相等校验、8 清单对照、3 轮冷 `main` 基准与 `packages/test` 全量 10 项串行回归矩阵；**建议下一波执行 Tier 2 里程碑全验并刷新固定 `stage2` 引导器**。

## 4. 下一波执行计划（建议 2–3 条正交轨道 + Tier 2 里程碑验收）

按 `docs/todos_diagnosis.md` 的前置依赖与正交原则，建议下一波选取：

1. **轨道 `S1-C3b`**：`packages/compiler/src/zx/{frontend,analysis/binding_path}` 落地定长 `CompactNode` + `extra_data: u32[]`，移除 `previous` 倒序链表与 `SyntaxOrder` 反转遍（`S1-C3a`/`c` 已扫清解析器分叉，本轨可独占前端节点表收敛）。
2. **轨道 `S1-C1`**：将 `packages/compiler` / `packages/cli` / `packages/genz` 原生宿主多模块导出迁移为单产物多符号 `library.zig`，消除多余原生库/桥接入口并确保 `entries.zig` 与 Zig 行数净收敛。
3. **（可选并行，视改动规模而定）Stage 4 前置热路径**：`S4-D1`（并行代码生成与依赖拓扑调度）或 `S4-C2`（`type_registry` / 语义节点压缩，确认与 `S1-C3b` 无目录冲突后再并排）。
4. **Tier 2 里程碑验收**：完成本波交付后运行清缓存三阶段自编译（`stage1 == stage2 == stage3`）、8 清单 + `standard_abi` 逐字节对照、3 轮冷 `main` 基准及全量回归套件，刷新 `.zig-cache/verification-tmp/` 中的固定 `stage2` 引导器并更新 `.zig-cache/.cleanup-keep`。
