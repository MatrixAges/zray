# Barrel 导入导出规范与 Lint 整改方案（`H-barrel`）

> **目标读者**：`/goal` 主控与执行者  
> **创建日期**：2026-12-14  
> **决策来源（用户 2026-12-14 确认）**：
>
> 1. 同一非当前、非祖先目录导入 **≥ 2 个**不同非子桶文件时必须使用 barrel（`index.zx`）；
> 2. 在 `zxc lint` 层面同时限制导入侧（`prefer-barrel-import`、`no-barrel-bypass`、`barrel-explicit-index`、`barrel-self-import`）与导出侧（`barrel-local-exports-only`、`barrel-min-sources`）；
> 3. 先以非阻断 `warning[barrel]` 落地并分批清零全仓存量，全部清零后升级为阻断式 `error[barrel]` 与仓规硬门禁；
> 4. 现存 `42` 个重导出非本目录外部依赖的 RX 别名跳板 `index.zx` 列为独立阶段（`H-barrel-4`）整改，不阻塞首波规则落地与消费侧试点；
> 5. 排期紧接 `[x] H-clean` 之后、`S2-rev` 之前执行。  
>    **登记位置**：[todos_self_hosted.md](todos_self_hosted.md) 与 [HANDOFF.md](自举执行计划/HANDOFF.md)。

---

## 1. 全仓实测基线（2026-12-14 审计，不含 `packages/{test,skills,website}`）

| 治理项                                             | 实测存量与分布                                                                                                                                                                                                                                                                                                                      | 现状归因与风险提示                                                                                                                      |
| :------------------------------------------------- | :---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :-------------------------------------------------------------------------------------------------------------------------------------- |
| **`prefer-barrel-import`（≥ 2 项同目录分散导入）** | 共 **`3,084`** 组（覆盖 **`2,228`** 个 `.zx` 文件，指向 **`424`** 个目录：`genz` 142 目录 / 2,028 组、`compiler` 240 目录 / 954 组、`cli` 19 目录 / 63 组、`lint` 10 目录 / 14 组、`core` 7 目录 / 13 组、`pkgs` 6 目录 / 12 组）                                                                                                   | 纯工具/AST 目录广泛逐文件导入；`424` 个目标目录中 **`404` 个直接建 barrel 零环风险**，**`20` 个**存在目录成员反向可达外部消费者的双向边 |
| **高扇入零环热点目录**                             | `genz/src/ast/context`（51 文件 / 1,203 外部消费者）、`genz/src/ast/statements/builder`（20 文件 / 540 消费者）、`genz/src/ast/expressions`（27 文件 / 313 消费者）、`compiler/src/zx/frontend/parser/expressions/state`（13 文件 / 211 消费者）、`genz/src/analysis/host/json_codec/decode/util`（20 文件 / 37 消费者 / 129 导入） | 全部属于零环高内聚目录，优先小范围试点实测耗时与 RSS，再按职责审慎推广超大目录                                                          |
| **`no-barrel-bypass`（绕过已有 `index.zx`）**      | 共 **`132`** 处非当前、非祖先目录的直接子文件导入                                                                                                                                                                                                                                                                                   | 既有消费者绕过目录 `index.zx` 直连内部文件，或原 `index.zx` 未导出本目录成员                                                            |
| **`barrel-explicit-index`（显式 `/index`）**       | ZX **`10`** 处 + RX **`76`** 处                                                                                                                                                                                                                                                                                                     | 写为 `../lint/index`、`../index` 等冗余后缀，未直接使用目录路径                                                                         |
| **`barrel-self-import`（同目录自引 barrel）**      | ZX **`2`** 处（`./index`）+ RX **`187`** 处（`from="index"` / `fn="index.*"`）                                                                                                                                                                                                                                                      | 同目录文件引用自身目录的 `index.zx`，极易导致自环或混入假跳板                                                                           |
| **现有 `index.zx` 质量**                           | 全仓 **`50`** 个（仅 **`6`** 个合规：仅导出 `./` 且 `≥ 2` 来源）；**`42`** 个含非 `./` 外部重导出；**`20`** 个仅 `< 2` 个来源                                                                                                                                                                                                       | 多数历史 `index.zx` 被同目录 `.rx` 当作 `std:*` / `memory` / `*_host` / `@/` 的重命名跳板，并非对外目录 barrel                          |

---

## 2. 6 条 `zxc lint` 规则精确规格与实现架构

### 2.1 规则清单

| 规则标识                        | 作用域                              | 判定条件与豁免边界                                                                                                                                                                                                                                                                                                 |
| :------------------------------ | :---------------------------------- | :----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **`prefer-barrel-import`**      | `.zx`（不含 `.d.zx` 与 `index.zx`） | 来自同一非当前、非祖先目录（`./subdir/*`、`../sibling/*`、`@/pkg/dir/*`）的**不同非子桶目标文件**导入数 `>= 2` 时触发。**豁免**：同目录 `./x`、纯祖先上溯 `../model` / `../../const`（防父子循环依赖）、原生前缀 `std:`/`zig:`/`c:`，以及目标本身解析为目录 barrel（`<target>/index.zx` 存在，防止逼出“大总桶”）。 |
| **`no-barrel-bypass`**          | `.zx`（不含 `.d.zx` 与 `index.zx`） | 当目标所在目录 `<target_dir>/index.zx` 在磁盘上已存在，且 `<target_dir>` 既不是当前目录也不是纯祖先目录时，即使仅导入 1 个文件也禁止绕过 `index.zx` 直接导入子文件。                                                                                                                                               |
| **`barrel-explicit-index`**     | `.zx`（不含 `.d.zx`）与 `.rx`       | 禁止显式 `/index` 路径（`.zx` `from ".../index"` / `"../index"`；`.rx` `from`/`module`/`fn` 以 `/index` 结尾或包含 `/index.`），统一改写为目录路径。                                                                                                                                                               |
| **`barrel-self-import`**        | `.zx`（不含 `.d.zx`）与 `.rx`       | 禁止同目录文件导入自身目录 barrel（`.zx` `"."`、`"./"`、`"./index"`；`.rx` `from="index"`、`from="./index"`、`fn="index.*"`）。                                                                                                                                                                                    |
| **`barrel-local-exports-only`** | `index.zx`                          | `index.zx` 的 `export ... from` 只能引用本目录及子目录的 `./...` 模块；禁止 `../`、`@/`、`std:`、`zig:`、`c:` 及裸包名/宿主机名（与既有“禁本地声明”规则互补）。                                                                                                                                                    |
| **`barrel-min-sources`**        | `index.zx`                          | `index.zx` 必须汇总至少 **`2`** 个不同的本地模块来源，禁止仅包装单一来源的纯转发空壳。                                                                                                                                                                                                                             |

### 2.2 分层实现与关键约束

1. **纯语法层（`packages/lint/src/imports/barrel/`）**：
    - 新增 `const.zx`、`collect.zx`、`entry.rx`，经 `packages/lint/src/facade/{model.zx,facade.rx}`（`Op.LintBarrel` / `lint_barrel`）与 `packages/lint/src/source.zig` 暴露。
    - 负责单文件静态可见的 `barrel-explicit-index`、`barrel-self-import`、`barrel-local-exports-only`、`barrel-min-sources` 及纯语法前缀归组计数；复用 `ViewRequest` / `ShortcutIssue` 契约，不引入冗余桥接结构。
2. **文件系统感知 CLI 层（`packages/cli/src/cli/lint/source.zig`）**：
    - 仅在 `context.options.linting` 为真时执行（绝不影响 `zxc fmt`）。
    - 解析相对路径与 `@/`（`.../src/` 内锚定包 `src` 根，否则锚定最近祖先 `pkg.yaml` 目录），查盘判断：
        - 目标是否为子目录 barrel（`<target>/index.zx` 存在 -> 从 `prefer-barrel-import` 组内剔除，避免 mega-barrel）；
        - 目标目录是否已有 `index.zx`（触发 `no-barrel-bypass`）。
    - 扫描 `.rx` 的 `from`/`module`/`fn` 属性，检测 `barrel-explicit-index` 与 `barrel-self-import`。
    - `H-barrel-1..4` 期间统一输出 `warning[barrel]: <path>:<line>:<col>: <message>`（保持 exit 0）；`H-barrel-5` 升级为阻断式 `error[barrel]`（exit 1）。
3. **关键红线 — `zxc-bootstrap` `13.00 MB` 二进制体积裕度**：
    - 当前 `zxc-bootstrap` 体积为 `12.99 MB`（`13,620,432 B`），距 `smoke_stage1.py` `13.00 MB` 硬红线仅余约 `10.8 KB`，且 `lint_facade` 直接链入 `zxc-bootstrap`。
    - `packages/lint/src/imports/barrel/` 必须保持极简；若触及体积红线，优先将导入头扫描辅助与 `deep_relative` 合并复用，或精简 `lint_facade` 重复模式，严禁调宽 `smoke_stage1.py` 阈值。
4. **编译器语义与零运行时约束**：
    - `index.zx` 仅在编译期汇总静态身份并参与无环依赖边检查（含未消费导出），零运行时转发开销。
    - 成员文件存在同名导出（如 `ast/statements/builder/*` 的 `Columns`、`host/tree/{ast,model}.zx` 的 `State`）时禁止使用 `export *`，统一使用显式具名再导出（`export { default as camelName } from "./snake_name"` 与 `export type { ... } from "./..."`）。

---

## 3. 分阶段实施路线（`H-barrel-1` → `H-barrel-5`）

1. **`H-barrel-1`（Lint 规则落地 + 单测 + 3 目录试点与性能/RSS 实测）**：
    - 落地 6 条 `warning[barrel]` 规则，补齐 Zig 单元测试（`packages/test/tests/ergonomics/`）与 CLI E2E 测试（`packages/test/tests/semantic_lint/barrel_test.ts`，接入 `packages/test/build/semantic_lint.zig`），覆盖正反例、祖先豁免、子桶豁免及既有 `semantic_lint` 零回归。
    - 在 `packages/genz/src/analysis/` 下试点 3 个零碰撞、零环、零 RX 消费者目录：
        - `host/json_codec/decode/util`（20 成员，37 个外部消费者 / 129 导入；导出 `SavedScope` 与 20 个默认函数）；
        - `map_runtime/declarations/ast`（17 成员，57 个外部消费者 / 162 导入）；
        - `store/epoch/ast`（9 成员，85 个外部消费者 / 132 导入）。
    - 验收：`smoke_stage1.py`（墙钟 `<= 12s`、峰值 RSS `<= 1200 MB` 且相对基线 `~8.4s / 277 MB` 无退化、二进制 `<= 13.00 MB`）、`ZXC_CHECK_OWNERSHIP=1 total=0`、`unref == 0`、Tier 1 相关测试通过，且试点文件 0 条 `warning[barrel]`。
2. **`H-barrel-2`（低扇入包与 `genz` 核心热点扩面）**：
    - 按包清理 `core`（7 目录）、`lint`（10 目录）、`pkgs`（6 目录）、`cli`（19 目录）与 `genz` 其余 139 个目录（含 `ast/statements/builder`、`ast/context`、`ast/expressions`、`printer/model`、`store/lifecycle`、`host/tree`），同步清零 ZX 10 处显式 `/index` 与 2 处 `./index` 自引。
    - **超大目录实测门禁**：在完成 `ast/statements/builder`（540 消费者）与 `ast/context`（1,203 消费者）后分别立即实测 `smoke_stage1.py` 耗时、峰值 RSS 与增量重建；若单一超大 barrel 导致编译缓存失效扇出或 RSS 明显回退，按职责将原目录拆分为更内聚的子目录 barrel，而非硬塞单桶。
3. **`H-barrel-3`（`compiler` 240 个目录 + 20 个双向环目录专项治理）**：
    - 分批迁移 `compiler` 零环目录；对全仓 20 个“成员反向依赖外部消费者”的目录，通过抽离共享 `model`/叶子辅助或仅暴露无环公共子集消除循环边，保证 `unref == 0` 与所有权全绿。
4. **`H-barrel-4`（历史 42 个 RX 跳板、20 个 `< 2` 来源空壳与 RX `/index`/`index.*` 清理）**：
    - 逐一审视 42 个导出外部模块的历史 `index.zx`（[约定](../rules/RX开发约定.md#编排复杂度与复用)）：单次外部调用直接由 `.rx` 调用或下沉进内聚 ZX 步骤；因多处重复 `<Call>` 需要不同 `$ctx.*` 名称而借壳重导出的（如 `transform/execute/index.zx`），优先收整重复步骤进 ZX 辅助或在不违反规范前提下最小化消除中转；清理 `< 2` 来源 `index.zx` 空壳，替换 76 处 RX `/index` 与 187 处 RX `index.*` 自引。
5. **`H-barrel-5`（硬门禁锁死与文档同步）**：
    - 确认 7 个核心包在默认 `zxc lint --no-comments` 下 0 条 `warning[barrel]`。
    - 将 6 条规则由 `warning[barrel]` 升级为阻断式 `error[barrel]`（exit 1），在 `scripts/check_repo_rules.py` 启用仓规静态门禁，更新 [代码规范](../rules/代码规范.md) 与 `packages/skills/rx/编码约定.md`（用户文档严禁泄露内部路径）。

---

## 4. 验收标准清单

1. **`H-barrel-1`**：6 条规则单测与 E2E 全绿；既有 `test-semantic-lint` 全绿；3 个试点目录清零分散导入，`smoke_stage1.py` 耗时/RSS/体积（`<= 13.00 MB`）全部达标。
2. **`H-barrel-2`–`3`**：`core`/`lint`/`pkgs`/`cli`/`genz`/`compiler` 全量导入侧 `prefer-barrel-import` 与 `no-barrel-bypass` 归零；无环、无未引用导出、端到端与增量构建无退化。
3. **`H-barrel-4`**：全仓 `index.zx` 仅保留合规本目录多来源聚合，`barrel-local-exports-only`、`barrel-min-sources`、`barrel-explicit-index`、`barrel-self-import` 全仓归零。
4. **`H-barrel-5`**：`zxc lint` 全仓硬报错 0 违例退出 0，`scripts/check_repo_rules.py` 门禁启用并通过，规则与用户文档同步完成。
