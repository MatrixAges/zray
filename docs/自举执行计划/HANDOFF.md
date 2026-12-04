# 自举接力交接文档（HANDOFF）

> 本文件遵循“单文件覆写不堆叠”原则，仅记录当前最新基线、刚完成波次交付与下一波可执行计划。开始新波前请先阅读 `AGENTS.md` 与 `docs/todos_diagnosis.md`。

## 1. 当前基线与环境状态

- **起跑基线**：`master@b4f235c1f`（本波收口提交后以当前 `master` 最新提交为下波起点）。
- **固定引导器（`stage0`）**：仍沿用 `.zig-cache/verification-tmp/wave144-stage2/bin/zxc-bootstrap`（SHA-256: `2a17038cde45b0acebbfced73b9100b7c86dcd159acd3dd4d633494f864a27dd`，登记于 `.zig-cache/.cleanup-keep`；本波触发 2 次压缩熔断而跳过 Tier 2，建议下波收口刷新新 `stage2` 不动点）。
- **任务清单总体进度（`docs/todos_diagnosis.md` & `docs/todos_self_hosted.md`）**：
    - **已完成**：Stage 0 全项；Stage 1 `S1-A1`、`S1-A2`、`S1-B2`、`S1-B3`、`S1-C1`、`S1-C2`、`S1-C3a`、`S1-C3b`、`S1-C3c`；Stage 3 `S3-B1`、`S3-B2`、`S3-C1`、`S3-C2`；`SH3-C` 验证器执行层、[`SH1-C` 旧 XML/grammar 退役]、[`SH5-B` `core/error_effects*` 与 `object_selection` 退役] 部分子项。
    - **进行中 / 未完成**：
        - Stage 1 余项：`S1-A3`（`ExternalFunctionTable` 冷热分表）与 `S1-B1`（`TypeTable` 字段名列或按需评估 `StringInterner`，已核实 `zx/frontend/lex.zig` 只产出 `{ kind, span }` 无标识符字符串表）。
        - 后续主线：Stage 2（`W2a` `ZxSlice(T)` 平铺布局 → `W2b` `CanonicalStruct` → `W2c` ANF/SSA 降级）、Stage 3（`W3a` `<Store>` 3 纪元快照与并发 Gateway）、Stage 4，以及 [docs/todos_self_hosted.md](../todos_self_hosted.md) 全仓剩余 `.zig` 清零。

## 2. 本波已完成交付

本波按 **3 轨正交并行（Swarm `gemini-4-neon-medium` 孤立 `share` 工作区）** 收口落地（含 10 个 `.zig` 文件整文件物理删除）：

1. **轨道 1：`S1-C1` Phase 2 + `S1-A2` `DenseExprMap` + `SH5-B` `core/error_effects*` 退役**
    - **多符号聚合桶迁移（`S1-C1` Phase 2）**：移除无调用者的 `cache_facade` 释放 `entries.zig` 槽位（维持 25 入口、净变 `0`），将 `core_facade` 由 `facade.rx`/`model.zx` 切为直接多符号桶 `packages/core/src/facade/exports.zx`（更新 `core/src/{type_table/root.zig,function_table/storage.zig}`），并在 `packages/genz/src/analysis/facade/exports.zx`（`genz_exports`）直接导出 22 个纯 `.zx` 操作；同步精简 `.rx` 子分发器与 15 个 `genz` `.zig` 调用方，物理删除 `packages/genz/src/zx/comptime_operation.zig`、`packages/genz/src/analysis/facade/cache/{facade.rx,model.zx}` 与 `packages/genz/src/analysis/expressions/cache/write.rx`。
    - **`DenseExprMap` 彻底去哈希化（`S1-A2`）**：物理删除 `packages/genz/src/zx/expression_map.zig` 中的 `Table`、`hashKey`、`overwrite`、`applyColumns` 与哈希 `view`（`-132` 行，仅余 `gens`/`values`/`current_gen`/`count` 稠密世代数组）；新增 `packages/genz/src/analysis/expressions/cache/{lookup,read_value,put}.zx` 并迁移全部 45 个 `genz` `.zx` 缓存调用点与 `iteration_consumer.zig`/`iteration_value/types.zig`/`state_value/root.zig`，物理删除 `aggregate/operands/observe.zx`、`iteration/resources/apply_cache.zx`、`state/entry/publish.zx`。
    - **早期退役 `core/error_effects*`（`SH5-B`）**：物理删除 `packages/core/src/{error_effects.zig (-208),error_effects/functions.zig (-197),error_effects/expression.zig (-127)}`（3 文件 `-532` 行）；在 `packages/core/src/root.zig` 新增惰性 `pub fn errorEffects` 调用 `generated_core_facade.error_effects`（保持 `core` `standalone` 构建零外部依赖）并更新 `packages/test/tests/{collections/predicates/ir/transform_test.zig,language/expressions/tasks/cancel_analysis/shape_test.zig}`。
2. **轨道 2：`SH1-C` 旧 XML/Grammar 退役 + `rx/checks.zig` 合并前收敛**
    - 更新 `packages/compiler/src/zx/frontend/format_xml.zig`（`-69` 行净变）移除 `dsl.parseXmlWith` 及相关 `templateEnd`/`interpolationEnd`/`boundary` 胶水，统一经 `parseXml`（`IndexedSyntax` + `xml_adapter`）路径处理。
    - 物理删除无调用旧 `packages/dsl/src/grammar.zig`（`-203`）与单一调用方 XML 解析器 `packages/dsl/src/xml/{parser.zig (-376),attribute_location.zig (-69),expression.zig (-6)}`，精简 `dsl/src/{root.zig,xml/root.zig}` 与 `dsl/README.md`（保留 `XmlResult` 与 `comptime` schema 构建器待 `SH4-A`）。
    - 物理删除 `packages/compiler/src/rx/checks.zig`（`-275`），将仅余薄校验桥迁入 `rx/schema.zig`（`+36`）与 `rx/steps.zig`（`+3`）并精简 `rx/syntax_adapter/root.zig`（`-8`）与 `rx/modules.zig`（`-1`）。
3. **轨道 3：`SH5-B`/`SH1-B`/`unit_meta` 与超长 `.zx` 拆分**
    - 物理删除 `packages/compiler/src/zx/frontend/object_selection.zig`（`-120`）并更新 `zx/frontend.zig`、`rx/analysis/expression.zig`（`-43` 删死 AST `ValuePolicy.validateValue`）与 `rx/analysis/inference/objects.zig`（切至索引化 `SyntaxObjectSelection`）。
    - 将 `packages/compiler/src/backends/zig/modules.zig` 的 `buildUnitMeta`/`UnitMeta`/`StringHashMapUnmanaged`（`-4` 净变）上收至 `packages/compiler/src/backends/facade/unit_meta/{model,prepare,entry_input,apply}.zx` 与 `{step,entry}.rx`（`FunctionUnitMeta`）。
    - 按职责拆分超 240 行文件：`union_arm.zx`（`318` → `200` 行，析出 `union_pattern.zx` `161` 行）与 `resume.zx`（`245` → `180` 行，析出 `subject.zx` `88` 行）；并清除 `packages/lint/src/{root.zig (-255),source.zig (-80)}` 死 Zig 封装。

## 3. 本波验证记录（Tier 1 门禁、合并回归与诚实跳过项）

- **格式 / Lint / AST**：合并后 81 个变更/新建 `.zx`/`.rx` 文件 **`zxc fmt --check` 81/81 通过**、**`zxc lint` 81/81 通过**；全部变更 `.zig` 文件 `zig ast-check` **100%** 通过。
- **架构门禁与工作量审计**：`python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve && git diff --check` 返回 **`AUDIT=PASS POW=PASS`**，`总 Zig 净删行=-2,164`（`PROD_ZIG: +290 -2454 NET=-2164 RATIO=0.1182 DEL_FILES=10`），`单文件最大 Zig 净增=+36 (packages/compiler/src/rx/schema.zig) CAP<=50`，`seed Zig 净变=+0`，`EFF_RX_ZX: -232 (eff +281/-513, raw +496/-1308 net -812, new_files=7, unref=0, micro_wrap=0)`，`ptrCast=+0`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=+0`、`entries=+0`、`prot_empty=True`、`serve_procs=0`。
- **包构建、新 `stage1` 冒烟与 CLI 测试**：
    - `packages/core` `zig build`（standalone）、`packages/dsl` `zig build example`、`packages/pkgs` `zig build -Dstage0=.../wave144-stage2/bin/zxc-bootstrap -Dgenerated-partitions=4`：**全部通过**。
    - `packages/compiler` `zig build bootstrap-stage test -Doptimize=ReleaseSafe -Dstage0=.../wave144-stage2/bin/zxc-bootstrap -Dgenerated-partitions=4`：**通过**；新编译的 `packages/compiler/zig-out/bin/zxc-bootstrap`（Wave 145 `stage1`）直接编译 `packages/pkgs`（`STAGE1_PKGS_SMOKE=PASS`）**通过**。
    - `packages/cli` `zig build test -Doptimize=ReleaseSafe -Dstage0=.../wave144-stage2/bin/zxc-bootstrap -Dgenerated-partitions=4`：**通过**。
- **`packages/test` 定向回归（`-Dstage0=.../wave144-stage2/bin/zxc-bootstrap -Dgenerated-partitions=4`）**：
    - **全部通过项（`exit 0`）**：`test-library-publish`（`ReleaseSafe`，12 子套件含 `test-library-barrel`）、`test-type-validation`、`test-type-merge`、`test-contracts`、`test-rx-inference`、`test-rx-text`、`test-library-codec`、`test-module-generation`、`test-list-predicates`（含 `ir/transform_test.zig` 与 4 模式运行器）、`test-zx-cancel-analysis`（4 套件含 `shape_test.zig`）、`test-predicate-allocation` 与 `test-predicate-reviews`（`ReleaseSmall`）；`test-rx-cli` 子项 `cli_test`（11/11）、`project_test`（9/9）、`state_app_test`（8/8）全过，且 `watch_test.ts` 对本波 `ReleaseSafe` `zxc` CLI **1/1 通过（19.7s）**。
    - **既有非阻断观测记录**：
        - `test-expression-bindings`：40/40 用例断言通过，但存在 26 处诊断分支 `120–154B` `SafeAllocator` 泄漏——经隔离工作树实测未改动的 **`master@b4f235c1f` 基线完全同现该 26 处泄漏**（非本波引入）。
        - `test-xml-expression`：15/15 用例断言通过，存在 6 处既有 `120B` `SafeAllocator` 泄漏。
        - `test-rx-cli`：`store_paths_test.ts` 中 `RX Store check: identical contents in separate files` 在 macOS `os.tmpdir()`（`/var` 软链路径）下复现 `main.rx:1:51: capability: Store definition is not registered`（`/Users/...` 普通目录同用例返回 `EXIT=0`，`RX Store generate` 8/8 通过，本波未触碰该路径）；另 `watch_test.ts` 在 `ReleaseSmall` 下偶发 1 次 `main.rx: InvalidRange`（`ReleaseSafe` 下稳定通过）。
        - `test-library-link`：基线既未同步编译（`tests/library/imports/native_conflicts_test.zig:63` 调用已移除的 `nominal_origins.seed`）。
- **因触发 2 次压缩上限未在本波执行的 Tier 2 重矩阵项（下波必须补跑）**：
    - 干净三阶段 `ReleaseSmall` 自编译不动点验证（`stage1 == stage2 == stage3` 并刷新 `stage0`）、8 清单对照、3 轮交错冷 `main` 基准、全量 `packages/test` 10 套件串行矩阵、根 `zig build`、`cli` `ReleaseSmall` 与 `stage0=""` 种子构建。

## 4. 下一波执行计划（Tier 2 里程碑收口 + Stage 2 铺路 / 独立清零）

> 本波未跑 Tier 2，且自上次刷新 `wave144-stage2` 已过完整一轮大幅改动，**下一波建议按 Tier 2 里程碑验收收尾（含干净 3 阶段 `stage1 == stage2 == stage3`、8 清单对照、全量 `packages/test` 串行矩阵与 3 轮交错冷 `main` 基准）**。

1. **前置核查与修复（极小独立点）**：在开展 Stage 2 `W2a` 前顺手排查 `test-expression-bindings` / `test-xml-expression` 的诊断路径 120B `Arena` 泄漏以及 `watch_test.ts` 在 `ReleaseSmall` 下的偶发 `InvalidRange` / `store_paths_test.ts` 在 `/var` 软链下的 `check-rx` 差异，恢复全矩阵零已知隐患基线。
2. **Stage 2 前置与并行收口候选**：
    - 若直入 `todos_diagnosis.md` Stage 2 **`W2a`**：按 [todos_diagnosis.md](../todos_diagnosis.md) §2 串行规划落地 `ZxSlice(T)` 无头可增长切片与平铺布局（须保留 64 桶分片契约并刷新 `stage2` 引导器）。
    - 或先行 2–3 轨正交清零与收口：`S1-A3` `ExternalFunctionTable` 冷热分表 / `SH1-A` (`packages/pkgs` 业务 `.zig` 清零) / `SH1-B` (`packages/lint/src/{root,source}.zig` 剩余清零) + `SH4-A` (`rx/root.zig` / `rx/modules.zig` / `rx/syntax_adapter/root.zig`)。
