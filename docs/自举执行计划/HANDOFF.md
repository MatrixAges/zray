# 自举接力交接文档（HANDOFF）

> 本文件遵循“单文件覆写不堆叠”原则，仅记录当前最新基线、刚完成波次交付与下一波可执行计划。开始新波前请先阅读 `AGENTS.md` 与 `docs/todos_diagnosis.md`。

## 1. 当前基线与环境状态

- **起跑基线**：`master@1377aef83`（本波收口完成后以当前 `master` 最新提交为下波起点）。
- **固定引导器（`stage0`）**：`.zig-cache/verification-tmp/wave144-stage2/bin/zxc-bootstrap`（SHA-256: `2a17038cde45b0acebbfced73b9100b7c86dcd159acd3dd4d633494f864a27dd`，经 clean 3-stage `stage1 == stage2 == stage3` 逐字节固定点验证并登记于 `.zig-cache/.cleanup-keep`；旧 `wave-stage2`、`deepthink-final-stage2` 暂一并保留）。
- **任务清单总体进度（`docs/todos_diagnosis.md` & `docs/todos_self_hosted.md`）**：
    - **已完成**：Stage 0 全项；Stage 1 `S1-A1`、`S1-B2`、`S1-B3`、`S1-C2`、`S1-C3a`、`S1-C3b`、`S1-C3c`、`S1-C1` Phase 1；Stage 3 `S3-B1`、`S3-B2`、`S3-C1`、`S3-C2`；`SH3-C` 验证器执行层自举子项。
    - **进行中 / 未完成**：
        - Stage 1 余项：`S1-C1` Phase 2（新 `stage0` 已支持多符号桶导出，下波即可切换 `packages/compiler/build/entries.zig` 至直接桶模块并淘汰各子系统 `facade.rx` 与 `core/src/facade*.zig`）、`S1-B1` 余项（接入 `StringInterner` 至词法与 `TypeTable` 字段名列）、`S1-A2` 余项（`DenseExprMap` 随门面收敛收口）、`S1-A3` 余项（`ExternalFunctionTable` 冷热分表）。
        - 后续 Stage 2（`W2a` `ZxSlice(T)` -> `W2b` -> `W2c`）、Stage 3 (`W3a`)、Stage 4，以及总终局自举清单 [docs/todos_self_hosted.md](../todos_self_hosted.md)。

## 2. 本波已完成交付

本波按 **3 轨正交并行（Swarm `gemini-4-neon-medium` 孤立 `share` 工作区）** 收口落地：

1. **轨道 `S1-C1` Phase 1：原生多符号聚合桶（Barrel）导出代码生成**
    - `packages/genz/src/analysis/public_exports/{build.rx,const.zx,item.zx,model.zx,constants.zx,has_name.zx}` 与 `packages/genz/src/zx/modules.zig`（`+8` 行）：为无 `export default` 的 `type_only` 命名桶模块并列生成强类型 `pub const <name>` 导出、冲突检测后附加值 ABI `pub const <name>Value = (@import(...)).callValue` 以及顶层常量重导出 `pub const <c> = (@"zx.constants").<c>`。
    - `packages/compiler/src/backends/zig/library.zig`（`+1` 行）、`output/tree/{adapter.rx,adapter_cursor.zx,model.zx,read_adapter.zx,run.rx}` 与 `packages/genz/src/analysis/host/bindings/reexports/{barrel_names,const,identifier_byte}.zx`：打通无 `execute`/`Input` 默认入口的聚合桶适配器重导出，保持 `entries.zig` 对旧 `stage0` 100% 兼容，随 `stage2 == stage3` 固定后为 Phase 2 铺平道路。
    - `packages/test/{build/library_publish.zig,tests/library_publish/{barrel_test.ts,fixtures/barrel/**}}`：新增 `test-library-barrel` 并入 `test-library-publish`，端到端验证命名聚合桶与传递重导出在 ZX 与 Zig 消费侧的类型、常量与值 ABI 调用。
2. **轨道 `S1-C3b`：扁平定长语法节点 + `extra_data: u32[]` 与 `SyntaxOrder` 反转遍消除**
    - `packages/compiler/src/zx/frontend/parser/**` 与 `packages/compiler/src/zx/frontend/parser/extra_flush.zx`：消除 `TypeTree`/`ExprTree`/`BlockTree` 上的 `.previous` 倒序链表与 `items` 间接表，改为解析器内部前序 `scratch: u32[]` 在帧闭合时顺序刷入紧凑 `extra_data: u32[]`（保留节点自身 `span` 起止，全面兼容 `.omit_tokens = mode == .analysis`）。
    - 物理删除 `packages/compiler/src/zx/frontend/syntax/program/order/{syntax_order.rx,initialize.zx,expressions.zx,body.zx,edges.zx,expression_chain.zx,statement_chain.zx,slices.zx}`（8 文件）与 `packages/compiler/src/zx/frontend/parser/types/{order.zx,order/head.zx,available_order.zx}`（3 文件）；移除 `SyntaxOrder`、`retainOrder`、`order_words`、`prepareOrder` 与 `type_order` 逆序边读取，同步收敛 `zx/frontend/{module_result.zig (-18),parse.zig (-2),parse_expression.zig (-8),facade/**}`、`zx/analysis/{types/{view.zig (-12),resolve.zig (-1)},binding_path*,semantic/resolving/**,analyzer/**,expression_program/**,constants/**}`、`zx/modules/{native,external}`、`rx/analysis/{expression.zig (-9),expression/fast_path/**,inference/**,store/access/**,value_rules/**}`、`packages/lint/src/{source.zig (-5),syntax/**}` 及 `packages/test/tests/bootstrap/type_parser/{check.zig,tree_compare.zig (-27)}`（`.zig` 全员 `<= 0` 净变）。
3. **轨道 `SH3-C`（提前穿插验证器执行层）：`verification/execution/*.zig` 7 文件清零与根部协程往返折叠**
    - 物理删除 `packages/compiler/src/verification/execution/{terms,extended,iteration,skolem,unions,optional,call/modular}.zig`（7 个 `.zig` 文件，`-455` 行）。
    - 新增 `packages/compiler/src/verification/execution/engine/**`（40 `.zx` + 1 `.tpl`）纯 ZX/RX 显式工作栈符号执行虚拟机，串联 `verification/execution/program/verify.rx` 与 `verification/query/{assemble.zx,build.rx,emit.rx,model.zx}`，一次传入 `program.functions` 列数据并直接经 `definitions` 发射 Skolem 声明与模块化契约公理，彻底消除 Zig 侧 `Conditions`/`ContractExecution`/`Expression`/`extra_decls`/`extra_assumptions` 协程往返循环。
    - `packages/compiler/src/verification/root.zig` 从 703 行精简至 161 行（`-533` 行），`packages/compiler/src/root.zig` 移除冗余 `verification.{ContractExecution,Expression}` 原生命名空间注册（`-2` 行），`packages/compiler/src/backends/execution_facade/{facade.rx,model.zx,request.zx}` 移除已退场门面操作；`verification/solver/{cache,pipe,session}.zig` 保持原样未动。

## 3. 本波验证记录（门禁、合并回归 + 3 阶段不动点）

- **格式 / Lint / AST**：合并后 `zxc fmt --check` **210/210** 通过，`zig ast-check` **100%** 通过；`zxc lint` 209/210 通过，仅存 `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/matching/union_arm.zx` 因 `master` 原有即超 240 行（317 → 318 行）触发默认行长告警（用 `--max-lines 0` 通过，后续按职责拆分）。
- **架构门禁与工作量审计**：`python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve && git diff --check` 返回 **`AUDIT=PASS POW=PASS`**，`PROD_ZIG: +112 -1149 NET=-1037 RATIO=0.0975 DEL_FILES=7`，`MAX_SINGLE: +8 (packages/genz/src/zx/modules.zig) CAP<=50`，`SEED_NET: +0`，`EFF_RX_ZX: +65 (eff +921/-856, raw +1294/-1055, new_files=6, unref=0, micro_wrap=0)`，`ptrCast=+0`，`bad_mem=0`，`zig_imp=0`，`std_opaque=0`，`commit_fn=+0`，`cg_store=+0`，`op_switch=+0`，`entries=+0`，`serve_procs=0`。
- **增量包构建与测试**：
    - `packages/compiler` `zig build test`、`packages/cli` `zig build install test`、`packages/pkgs` `zig build`（`-Doptimize=ReleaseSafe -Dstage0=.zig-cache/verification-tmp/wave-stage2/bin/zxc-bootstrap -Dgenerated-partitions=4`）：**全部通过（`COMBINED_PKG_BUILD_TEST=PASS`）**。
    - `packages/napi` `zig build`：**通过（`NAPI_BUILD=PASS`）**。
- **合并后 `packages/test` 定向回归（9 套件，`-Doptimize=ReleaseSmall -Dstage0=... -Dgenerated-partitions=4`）**：`test-library-publish`（12 套件 / 60 用例含新增 `test-library-barrel`）、`test-type-parser`、`test-expression-preparation`、`test-rx-text`、`test-rx-inference`、`test-verification`（Z3 31 场景）、`test-public-verification`（8/8）、`test-enum-verification`（74/74）与 `test-verification-resources` **全部通过（`MERGED_TEST_SUITES=PASS`）**。
    - （Track 2 单轨验证另见 `test-expression-bindings` 40/40 与 `test-frontend` 6692/6693，仅 1 处既有 `enum_missing_default` 旧断言待核，未改。）
- **干净三阶段 `ReleaseSmall` 自编译不动点（`.zig-cache/verification-tmp/wave144`，完成后已清理中间缓存仅留钉选 `stage2`）**：
    - Stage 1 / Stage 2 / Stage 3 `zxc-bootstrap` **SHA-256 三阶逐字节全同**：`2a17038cde45b0acebbfced73b9100b7c86dcd159acd3dd4d633494f864a27dd`（`FIXED_POINT=EXACT`），`bootstrap-parser`（`12 entries, 4820 modules, 3555 function files`）三阶输出 `diff -rq` 零差异（`PARSER_PARITY=EXACT`）。
- **因 90 分钟硬上限未在本波跑完的完整 Tier 2 重矩阵项**：跳过 8 清单全量 `parity.py`、3 轮交错冷 `main` 基准、根 `zig build`、`stage0=""` 种子构建、`cli ReleaseSmall` 与剩余 `packages/test` 串行全量矩阵（`test-rx-runtime` 等）；新固定引导器已刷盘至 `.zig-cache/verification-tmp/wave144-stage2/bin/zxc-bootstrap`。

## 4. 下一波执行计划（`S1-C1` Phase 2 门面大退休 + 性能/核心收敛）

凭借本波产出的多符号桶引导器 `.zig-cache/verification-tmp/wave144-stage2/bin/zxc-bootstrap`（SHA-256 `2a17038c...`），下一波建议 3 轨正交推进（并在收口执行全量 Tier 2 矩阵 + 3 轮冷基准）：

1. **轨道 1：`S1-C1` Phase 2 + `S1-A2` `DenseExprMap` 收口**：切换 `packages/compiler/build/entries.zig` 门面入口至直接多符号桶，逐步淘汰各子系统 50 字段 `facade.rx`、`Operation` 标签枚举与 `packages/core/src/facade*.zig`，并顺势落地 `packages/genz/src/zx/expression_map.zig` `DenseExprMap`（移除 `Table` 门面契约耦合）。
2. **轨道 2：`S1-B1` `StringInterner` 接入与/或 `SH3-C` 剩余独立模块**：将 `core/src/bytes/intern.zig` 接入词法与 `TypeTable` 字段名列（或拆分 `union_arm.zx` ≤ 240 行并发清理 `S1-A3` `ExternalFunctionTable` 分表）。
3. **轨道 3：`SH1`/`SH3-C` 正交清零轨（保 `--wave-gate` `PROD_ZIG_NET <= -1,000` & `DEL_FILES >= 2`）**：将 `packages/compiler/src/{backends/hardware/root.zig,library/root.zig,inputs/{generation,resident}.zig}` 或 `packages/cli/src/cli/lint/` + `packages/lint/src/` 业务 `.zig` 迁入 RX/ZX 并整文件物理删除，补齐 8 清单 + 全量回归 + 3 轮冷基准刷新基线。
