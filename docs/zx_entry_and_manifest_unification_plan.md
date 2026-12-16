# 入口与多模块清单统一方案（`EU-1..EU-4`）

> **目标读者**：`/goal` 主控与执行者  
> **创建日期**：2026-12-16  
> **用户决策来源（2026-12-16 确认）**：
>
> 1. 应用 / 可执行入口（含 `pkg.yaml` `entry`、单入口程序与服务）统一只用 `.rx`（含 `.gateway.rx`）；
> 2. 多模块库导出（`pkg.yaml` `exports`）按职责自然指向 `.rx`（有编排）或 `.zx`（纯计算 / 纯类型 / 纯常量），不造空 `.rx` 壳子；
> 3. 内部自举构建与测试的私有 JSON 多模块清单分步淘汰：先收敛 `packages/cli/build/source.json` 150 个碎片入口，再以标准 `pkg.yaml`（`exports`）替代内部 JSON 清单并退役 `zxc-bootstrap --manifest <*.json>`；
> 4. 原生标准库注册表 [packages/std/modules.json](../packages/std/modules.json) 保持接口声明映射角色，不属于业务多模块执行入口。  
>    **登记位置**：[todos_self_hosted.md](todos_self_hosted.md) · [统一库设计](2026-10-05/统一库设计.md) · [RX开发约定](../rules/RX开发约定.md) · [user_request.log](user_request.log)

---

## 1. 现状盘点与核心问题

### 1.1 内部自举构建的私有 JSON 多模块清单（现状实测数据）

| 位置                                                                                    | 当前规模与构成                                                                                                                                                                                                                                                                             | 调用链与现状                                                                                                                                                                                                              | 治理去向                                               |
| :-------------------------------------------------------------------------------------- | :----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | :----------------------------------------------------- |
| [packages/cli/build/source.json](../packages/cli/build/source.json)                     | `150` 个 `entries`（`67` `.rx` + `83` `.zx`，其中 `16` 个纯常量 `const.zx`、`67` 个零散辅助/单函数 `.zx`）+ `3` 个 `.zx` `packages`                                                                                                                                                        | 由 [packages/cli/build/source.zig](../packages/cli/build/source.zig) 拷贝零散源码目录/文件后送入 `--manifest`                                                                                                             | `EU-2` 收敛碎片入口 → `EU-3` 迁至 `pkg.yaml` `exports` |
| [packages/pkgs/build/source.json](../packages/pkgs/build/source.json)                   | `3` 个 `entries`（`2` `.rx` + `1` 纯常量 `lock/const.zx`）                                                                                                                                                                                                                                 | 由 [packages/pkgs/build.zig](../packages/pkgs/build.zig) 送入 `--manifest`                                                                                                                                                | `EU-3` 首批试点迁至 `pkg.yaml` `exports`               |
| [packages/compiler/build/entries.zig](../packages/compiler/build/entries.zig)           | 已收敛至 `23` 个 `entries`（`20` 个 `.rx` 子系统门面 + `3` 个 `.zx`：[bootstrap_constants.zx](../packages/compiler/src/zx/modules/bootstrap_constants.zx)、[core exports.zx](../packages/core/src/facade/exports.zx)、[genz exports.zx](../packages/genz/src/analysis/facade/exports.zx)） | 构建期由 [parser.zig](../packages/compiler/build/parser.zig) 按 [generation_manifest.zig](../packages/compiler/build/generation_manifest.zig) 序列化成 `main.json` / `execution.json` / `io.json` / `host.json` 4 份 JSON | `EU-3` 扩面迁至 `pkg.yaml` `exports`（联动 `SH6-A`）   |
| `packages/test/build/{parser_programs,function_effects,loan_report,types_sharding}.zig` | `4` 处测试构建脚本借 Node 脚本动态拼出临时 JSON 清单调用 `--manifest`                                                                                                                                                                                                                      | 依赖 `compiler` 导出的 `generation_manifest` 生成测试用 `*.json`                                                                                                                                                          | `EU-4` 迁至标准 `pkg.yaml` `exports` 或原生多导出驱动  |

> **显式排除边界**：[packages/std/modules.json](../packages/std/modules.json) 属于原生标准库 `std:*` 接口声明映射表（将 `std:*` 映射到 `.d.zx` 与 Zig 命名空间或源码模块），不属于业务多模块执行入口，继续按标准库注册机制演进。

### 1.2 用户侧与 CLI 应用入口的 `.rx` / `.zx` 双轨混用

1. **编译分发双轨**：[entry.rx](../packages/cli/src/cli/compilation/entry.rx)、[project.rx](../packages/cli/src/cli/compilation/project.rx)、[application.rx](../packages/cli/src/cli/compilation/application.rx) 与 [state.zig](../packages/cli/src/cli/compilation/state.zig) 长期通过 `is_rx` 在 `.rx` 与 `.zx` 应用入口之间维持两套分支逻辑。
2. **清单 Schema 未约束 `entry` 后缀**：[const.zx](../packages/cli/src/package/manifest/schema/const.zx)、[surface.zx](../packages/cli/src/package/manifest/schema/root/surface.zx) 与 [check.rx](../packages/cli/src/package/manifest/schema/root/check.rx) 目前只校验 `entry` 与 `exports` 互斥、`library` 必须用 `exports`，未约束 `entry` 只能指向 `.rx`。
3. **CLI 默认模板与 lint 历史特例**：[package_init.zx](../packages/cli/src/arguments/package_init.zx)、`packages/cli/src/arguments/spec/{compile_commands,check_commands,tool_commands}.zx` 以及 [policy.zig](../packages/cli/src/cli/lint/policy.zig)（`"main.zx"`）仍保留 `.zx` 应用主入口假设。

### 1.3 问题根因

- **应用入口双轨**：允许 `.zx` 直接作为可运行程序入口，模糊了“RX 负责编排与入口边界、ZX 负责纯计算与状态逻辑”的语言分层，也迫使工具链持续维护两条路径。
- **内外清单格式分裂**：外部用户项目使用 `pkg.yaml`（`exports`），内部自举与测试却另维护一套私有 JSON 清单与 `--manifest` 协议，无法真正用自己的包管理体系编译自己。
- **CLI 入口过碎**：`packages/cli/build/source.json` 堆积了 150 个细粒度入口（83 个为零散 `.zx`），远未像编译器本体那样按高内聚子系统收敛。

---

## 2. 目标架构与分场景统一规则

不采取“全仓一刀切禁用 `.zx` 入口”的方案，基于以下 3 条架构硬约束做分场景统一：

1. **RX 不适合承载纯常量 / 纯类型 / 多函数集合**：RX 表达单模块 `Input -> Output` 编排；纯 `export const` 常量表、纯类型导出或多函数工具包强套 `.rx` 会制造空壳转发和常量包装函数，直接违背常量直出、禁微包装、禁假编排约束，也违背 [统一库设计](2026-10-05/统一库设计.md)“纯计算模块无需造空 RX 壳”的准则。
2. **多模块导出不能硬揉进单个巨型 `<Switch>` 门面**：一个包暴露大量独立模块时，强行并入单个 `.rx` 会破坏按需裁剪并引发 ABI 输入输出结构体膨胀（此前编译器拆分重型门面已实测显著缩小 `Input`/`Output` 体量）。
3. **应用主入口完全应收口为 `.rx` 单轨**：应用、服务与可执行程序天然代表一条主流程或路由入口，收敛到 `.rx` 语义最清晰，也能彻底消除编译入口双轨判断。

### 分场景统一规则表

| 使用场景                                                                                                | 入口载体                     | 允许指向的目标后缀                                                                | 禁止模式                                                            |
| :------------------------------------------------------------------------------------------------------ | :--------------------------- | :-------------------------------------------------------------------------------- | :------------------------------------------------------------------ |
| **应用 / 可执行程序 / 服务**（`zxc build`、`zxc run`、`zxc check`、`pkg.yaml` `entry`、`zxc pkg init`） | `*.rx` 或 `pkg.yaml` `entry` | 唯一允许 `.rx`（含 `.gateway.rx`）                                                | 禁止将 `.zx` 作为应用主入口                                         |
| **多模块库导出**（`pkg.yaml` `exports`、`zxc build --library`）                                         | `pkg.yaml` `exports`         | 按职责自然指向 `.rx`（有编排）或 `.zx`（纯计算 / 纯类型 / 纯常量 / 目录聚合导出） | 禁止按后缀分裂成“RX 库 / ZX 库”，禁止为纯计算造空 `.rx` 壳子        |
| **内部自举构建与测试多模块清单**                                                                        | 标准 `pkg.yaml`（`exports`） | `.rx` 子系统门面 + 极少量纯常量 / 多导出 `.zx` 聚合桶                             | 禁止新增私有 `source.json`、临时 JSON `--manifest` 或无节制零散入口 |
| **单文件源码检查与格式化**（`zxc lint` / `zxc format`）                                                 | 文件 / 目录 / 工作区         | 全量支持 `.zx`、`.d.zx`、`.rx`                                                    | 不受应用入口后缀限制影响                                            |

---

## 3. 四阶段实施方案（`EU-1` → `EU-4`）

### 3.1 `EU-1`：应用入口统一收口为 `.rx`（CLI + `pkg.yaml` `entry` + 回归迁移）

- **排期定位**：独立功能收敛分支，无需新 `stage0`，与性能波及删 Zig 波分离。
- **核心改动**：
    1. **Manifest Schema 校验**：在 `packages/cli/src/package/manifest/schema/{const.zx,root/surface.zx,root/check.rx}` 增加校验，要求 `pkg.yaml` 的 `entry` 必须以 `.rx` 结尾（含 `.gateway.rx`），拒绝 `.zx` 并输出清晰迁移提示（应用请使用 `.rx` 入口，纯计算 / 类型 / 常量库请改用 `exports`）。
    2. **CLI 入口与初始化收敛**：更新 [package_init.zx](../packages/cli/src/arguments/package_init.zx) 与 `packages/cli/src/arguments/spec/*` 的默认入口名称及帮助示例为 `.rx`；在 `packages/cli/src/cli/compilation/{entry.rx,project.rx,application.rx,state.zig}` 收敛应用构建 / 运行的 `is_rx` 双轨分流，对传入单 `.zx` 文件执行应用构建或运行的请求给出清晰错误指引；保留 `zxc build --library`（经 `pkg.yaml` `exports`）以及 `zxc lint` / `zxc format` 对 `.zx` 的完整支持。
    3. **清理历史特例**：从 [policy.zig](../packages/cli/src/cli/lint/policy.zig) 移除 `"main.zx"` 应用入口特例。
    4. **测试与文档同步**：盘点 `packages/test/**` 中直接以 `.zx` 为应用入口的夹具，应用类用例迁移为 `.rx` 入口，纯计算 / 类型 / 编译器单元测试改由库 `exports` 或测试专用驱动覆盖（严禁删减或放宽既有断言）；同步更新 [编码约定](../packages/skills/rx/编码约定.md)、[RX开发约定](../rules/RX开发约定.md)、[cli README](../packages/cli/README.md) 与 `packages/website/content/docs/*`。

### 3.2 `EU-2`：收敛 `packages/cli/build/source.json` 150 个碎片入口

- **排期定位**：可独立作为清理波推进，或与 `SH-5.2`/`SH-5.3` 自然衔接（零新增手写 Zig）。
- **核心改动**：
    1. **按高内聚子系统收口**：参照 [entries.zig](../packages/compiler/build/entries.zig)（23 入口）的粒度，将 `packages/cli/build/source.json` 的 `150` 个入口（`67` `.rx` + `83` `.zx`）按子系统（如 `arguments`、`package`、`library`、`compilation`、`watch`、`lint`、`toolchain`、`sources` 等）收敛至约 `15–25` 个 `.rx` 门面 + 极少量纯常量 / 聚合导出 `.zx`，消除零散单函数 `.zx` 入口。
    2. **精简构建拷贝与防膨胀护栏**：同步精简 [packages/cli/build/source.zig](../packages/cli/build/source.zig) 中逐文件拷贝清单；严禁将不相干子系统硬塞进单个巨型 `<Switch>` 导致 ABI 膨胀，按“小试点 → 扩面”实测 `cli` 编译耗时、峰值 RSS、产物体积与全仓 `unref == 0` 无回退。

### 3.3 `EU-3`：以标准 `pkg.yaml`（`exports`）替代内部自举 JSON 清单（试点 → 扩面）

- **排期定位**：前置依赖 `EU-2` `[x]`，并与 `SH-5` / `SH-6` 构建精简协同。
- **核心改动**：
    1. **对齐包能力边界**：用工作区依赖 + 私有包 `exports` + `native_interfaces` 表达内部多包依赖与原生接口映射，替代私有 JSON 中的 `roots`/`packages`/`interfaces`（严禁把内部构建期私有字段污染进公开用户 `pkg.yaml` 规范）。
    2. **三步试点扩面替代**：
        - 试点 `packages/pkgs`（最小，仅 `3` 个入口）：以标准 `pkg.yaml` 替代 [packages/pkgs/build/source.json](../packages/pkgs/build/source.json)，实测构建耗时、RSS 与输出符号一致；
        - 扩面 `packages/cli`：替代已收敛的 [packages/cli/build/source.json](../packages/cli/build/source.json)；
        - 扩面 `packages/compiler`：替代 [entries.zig](../packages/compiler/build/entries.zig) 与 [parser.zig](../packages/compiler/build/parser.zig) 序列化出的 4 份 JSON 清单（保持分区编译与增量缓存语义完全等价）。

### 3.4 `EU-4`：退役 `zxc-bootstrap --manifest <*.json>` 与测试临时 JSON 夹具

- **排期定位**：前置依赖 `EU-3` `[x]`，与 `SH-6` / `FS-5`（构建系统自举）衔接闭环。
- **核心改动**：
    1. **迁移测试动态 JSON 夹具**：将 [parser_programs.zig](../packages/test/build/parser_programs.zig)、[function_effects.zig](../packages/test/build/function_effects.zig)、[loan_report.zig](../packages/test/build/loan_report.zig) 与 [types_sharding.zig](../packages/test/build/types_sharding.zig) 及其配套 `*.ts` 清单生成脚本迁至标准 `pkg.yaml`（`exports`）或原生多导出驱动。
    2. **退役 `--manifest <*.json>` 私有协议**：清理 [generate_parser.zig](../packages/compiler/build/generate_parser.zig)、[generation_manifest.zig](../packages/compiler/build/generation_manifest.zig)、[parser.zig](../packages/compiler/build/parser.zig)、[report_unreferenced.zig](../packages/compiler/build/report_unreferenced.zig) 与 [const.zx](../packages/compiler/src/inputs/resident/const.zx) 中的 `--manifest <*.json>` 私有协议；确认全仓除 [packages/std/modules.json](../packages/std/modules.json) 外零 JSON 多模块编译入口，跑通三阶段自编译不动点与全量回归验收。

---

## 4. 风险控制、红线与验收标准

1. **禁止制造空壳与微包装**：纯常量、纯类型和纯计算库在 `pkg.yaml` `exports` 中直接指向 `.zx`，严禁套用无意义 `<Module fn="..." />` 或常量包装函数。
2. **禁止巨型 `<Switch>` 引发 ABI 膨胀**：收敛 `cli` 与内部门面时必须保持子系统正交边界；任何收敛试点若引发编译时间或峰值 RSS 大幅退化（RSS > 1.5x 或墙钟显著恶化），立即回退并拆小门面。
3. **禁止削弱测试与污染公共 Schema**：`EU-1`/`EU-4` 迁移测试时必须保持原有语义覆盖与断言强度；`EU-3` 不得向用户态 `pkg.yaml` 注入编译器构建专用字段。
4. **分阶段验收门禁**：每阶段须通过 `zxc lint`、仓规检查、`packages/test` 对应回归矩阵与未引用分析（`unref == 0`）；涉及生成器或自举链路时，必须通过 `stage1 -> stage2 -> stage3` SHA-256 逐字节不动点验证。
