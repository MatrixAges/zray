# 模块路径四种层级与前缀简化语法、作用域包 `~scope/pkg` 正交化及存量代码改造执行计划（`MP-1..6`）

> **定位**：（1）将外部/工作区作用域包（Scoped Package）语法由 `@scope/pkg` 统一改为 **`~scope/pkg`**（如 `~scope/page`、`~scope/math/one`），使首字符 `@` 100% 专属路径前缀、首字符 `~` 100% 专属作用域包，从词法根源彻底消除冲突；（2）一次性打通 ZX 与 RX 统一的四类模块路径简化语法——数字回退层级 `..N/<subpath>`、祖先目录名锚点 `^<dir>/<subpath>`、文件内局部前缀声明（ZX `import prefix` / RX `<Prefix>` + `@<name>/<subpath>`）、`pkg.yaml` 包级 `prefixes` 路径别名（`"@<name>": "<dir>"` + `@<name>/<subpath>`）；（3）在新 `stage0` 晋升后分三批完成全仓存量深层路径改造。
> **核心原则**：首字符词法完全正交无歧义；纯前端编译期零成本静态展开（归约为同一规范化物理文件路径，零新 IR 节点、零运行时开销、不改 `genz` 代码生成、生成 `.zig` 逐字节不变）；严守包边界与依赖防火墙；所有语法、格式化、排序、未引用与规范检查 100% 由 `zxc`（`packages/{compiler,pkgs,lint,cli}`）作为唯一事实源实现；新 `stage0` 三阶段不动点晋升前，自举源码严禁写入新语法。

---

## 1. 背景与全仓存量路径实测基线

随着编译器、代码生成器与标准库按职责分形拆分为多层目录（部分子系统达 7–10 层），现行仅靠 `./`、`../`、固定单包根 `@/` 与跨包 `<pkg>/` 的路径体系暴露出三类可读性与维护痛点。对全仓 `packages/{compiler,genz,cli,lint,pkgs,core,std}/src` 共 **`15,492` 个 `.zx` / `.rx` 源文件**的实测统计如下：

| 指标类别                                             | `compiler` (5,897f) | `genz` (6,137f) | `cli` (1,657f) | `lint` (267f) | `pkgs`/`core`/`std` (1,534f) |  全仓合计 |
| :--------------------------------------------------- | ------------------: | --------------: | -------------: | ------------: | ---------------------------: | --------: |
| **`≥3` 层原始 `../../../` 引用**                     |                 120 |              12 |             96 |           120 |                            0 |   **348** |
| **2 层 `../../` 相对引用**                           |               1,944 |           1,989 |            391 |            93 |                           71 | **4,488** |
| **包根 `@/` 引用总数**                               |               2,903 |           6,189 |            283 |            88 |                            0 | **9,463** |
| **其中 `≥4` 段长 `@/a/b/c/...` 引用**                |               2,074 |             541 |             23 |            25 |                            0 | **2,663** |
| **单文件重复相同 `≥3` 段长前缀 `≥3` 次的文件数**     |                 127 |              47 |              0 |             2 |                            0 |   **176** |
| **单文件重复相同 `≥3` 段长前缀 `≥4` 次的重度文件数** |                  56 |              15 |              0 |             0 |                            0 |    **71** |

主要痛点集中在三个层面：

1. **多层 `../../../../` 肉眼不可数且极脆**：全仓仍残留 `348` 处 3–6 层原始 `../`（含 `compiler` 中跨向 `genz/`、`core/` 的 `../../../../genz/...`、`lint/src/semantic/**` 中 `120` 处 `../../../../zx/frontend/parser/...`，以及 `compiler`/`cli` 内部 3–6 层上溯），多拆一层子目录即大面积失效。
2. **固定单包根 `@/` 迫使深层子系统重复抄写顶层全路径**：例如 `compiler` 内 `@/zx/frontend/...`（`1,105` 处）、`@/zx/analysis/...`（`862` 处）、`@/zx/modules/...`（`265` 处）、`@/rx/analysis/...`（`192` 处），`genz` 内 `@/analysis/lower_state/...`（`778` 处）、`@/ast/statements/...`（`562` 处）。同子系统内跨深层分支访问邻居也被迫从包根完整抄起，既冗长又破坏子目录整体搬移的内聚性。
3. **同一文件密集调用同一深层目录时反复突破 90 列宽**：全仓有 `176` 个文件在同一文件顶部或编排步骤中重复书写相同的深层目录前缀 `≥3` 次，导致单条 `import` 或 `<Call>` 被迫拆成多行。

---

## 2. 首字符完全正交设计：作用域包改用 `~scope/pkg` + 四种路径简化语法

### 2.1 全局模块标识符首字符正交分区表

通过将作用域包（Scoped Package）从 `@scope/pkg` 切换为 **`~scope/pkg`**，全语言所有模块路径在**第一个字符（或协议前缀）**上实现 100% 互斥正交，彻底消除 `@<name>/...` 路径前缀与外部包名的任何命名冲突：

| 形式                             | 首字符特征                | 唯一归属语义                                                      | 路由分类                                   | 示例                                                        |
| :------------------------------- | :------------------------ | :---------------------------------------------------------------- | :----------------------------------------- | :---------------------------------------------------------- |
| **`std:*` / `zig:*` / `c:*`**    | 含 `:` 协议头             | 标准库与原生接口协议                                              | `Interface` / `Intrinsic`                  | `"std:fs"`、`"std:json"`                                    |
| **`./<path>` / `../<path>`**     | `./` 或 `../`             | 0–2 层局部相对文件路径                                            | `File`                                     | `"./model"`、`"../../partition/print"`                      |
| **`..N/<subpath>`**              | `..` + 正整数 `N` + `/`   | 数字回退 `N` 层父目录路径                                         | `File`                                     | `"..4/partition/print"`、`"..12/bbb"`                       |
| **`^<dir>/<subpath>`**           | `^`                       | 向上匹配祖先目录名锚点路径                                        | `File`                                     | `"^zig/partition/print"`、`"^backends/zig/partition/print"` |
| **`@/<subpath>`**                | `@/`                      | 内置当前包根目录路径                                              | `File`                                     | `"@/helper"`                                                |
| **`@<name>/<subpath>`**          | `@` + 标识符 + `/`        | **100% 专属路径前缀**（文件内 `prefix` 或 `pkg.yaml` `prefixes`） | `File`（局部 `prefix` 亦可展开至跨包目标） | `"@zig_backend/partition/print"`、`"@part/exports/indexed"` |
| **`~<scope>/<pkg>[/<subpath>]`** | `~` + 作用域 + `/` + 包名 | **100% 专属作用域包（Scoped Package）**                           | `Package`                                  | `"~scope/page"`、`"~scope/math/one"`                        |
| **`<pkg>[/<subpath>]`**          | 普通小写字母/数字段       | 普通无作用域包（Unscoped Package）                                | `Package`                                  | `"genz/printer/render_checked"`、`"core/bytes/index"`       |

### 2.2 作用域包（Scoped Package）切换为 `~scope/pkg` 完整规格

- **包名合法性规则（`packages/pkgs/src/metadata/name.zx` & `packages/cli/src/package/manifest/decode/const.zx`）**：
    - 作用域包首字符由 `@`（`ascii_at`）切换为 **`~`（`ascii_tilde`）**：合法作用域包名格式为 `~<scope>/<name>`，其中 `<scope>` 与 `<name>` 均以小写字母或数字开头，仅含 `[a-z0-9._-]`，且严格只含一个 `/` 分隔符（不允许 `~scope`、`~/name`、`~a/b/c`）；
    - `@` 字符在包名中彻底禁用；当用户在 `pkg.yaml` 的 `name` / `dependencies` / `dev_dependencies` / `zxc pkg init` 中误写旧式 `@scope/name` 时，输出清晰迁移诊断：
      `invalid package name; use lowercase name or ~scope/name`；
    - 模块分类器 `packages/compiler/src/zx/modules/specifier/check.zx`：以 `~` 开头的模块路径必须满足 `~<scope>/<pkg>[/<export_subpath>]`（至少两段非空路径段，且禁止 `.` 或 `..` 段），归类为 `Kind.Package`；裸 `~`、`~/foo` 或单段 `~foo` 直接归类为 `Kind.Invalid`。
- **与 `workspace:` 版本范围语法的零歧义协同（`packages/pkgs/src/workspace/specifier.zx`）**：
    - `workspace:` 依赖声明使用 `@` 作为“目标包名”与“SemVer 版本范围”的唯一分隔符：
        - 无包别名、仅声明 `~` 版本范围（如 `dependencies: { "~scope/b": "workspace:~" }` 或 `"workspace:~1.2.0"`）：字符串中**不含 `@`**，`specifier.zx` 直接识别为 `Kind.Name` 并将 `~` / `~1.2.0` 解析为版本范围；
        - 带包别名指向作用域包（如 `dependencies: { local: "workspace:~scope/b@^2.0.0" }` 或 `"workspace:~scope/b@~2.0.0"`）：字符串中**唯一一个 `@`** 精确切分左侧包名 `~scope/b` 与右侧版本范围 `^2.0.0` / `~2.0.0`，不仅零冲突，还顺带消除了旧写法 `workspace:@scope/b@^2.0.0` 双 `@` 混用的视觉歧义。
- **全仓存量 `@scope/...` 影响面核查**：
    - 经全仓扫描，生产包源码、`docs/` 与官网 `packages/website/` 中 `@scope/` 存量为 **`0` 处**；
    - 仅 `packages/pkgs/src/metadata/name.zx`（1 处）、`packages/cli/src/package/manifest/decode/const.zx`（1 处）及 `packages/test/tests/` 下 **11 个测试文件**（`compiled_packages/runtime_test.ts`、`formatting/configuration/index_cases.ts`、`formatting/zx/imports/{cli_cases.ts,groups_test.zig}`、`package_index/cases.ts`、`package_lock/workspace/{check.zig,target_test.zig}`、`package_manifest/{export_import_cases.ts,graph_cases.ts,import_cases.ts,init_cases.ts,inspect_cases.ts}`）含 `@scope/...` 用例，可在 `MP-1` 一次性平滑切换并新增拒绝旧 `@scope/name` 的负向测试。

### 2.3 语法一：数字回退层级前缀 `..N/<subpath>`

- **词法格式**：`..` + 无前导零十进制正整数 `N`（`N >= 1`，首字符为 `'1'..'9'`，后续为 `'0'..'9'`，上限 `N <= 64`）+ `/` + 非空相对子路径 `<subpath>`。
    - 合法示例：`..3/source/state/model`、`..12/bbb`。
    - 非法并直接报错：`..0/foo`、`..01/foo`、`..-2/foo`、`..3`（缺 `/<subpath>`）、`..3//foo`、`..3/../foo`（禁止在 `..N/` 后再混写 `..` 段）。
- **解析语义与包边界硬约束**：从当前源文件所在目录向上回退 `N` 层父目录后解析 `<subpath>`；回退后的目录必须仍位于当前文件所属包根目录（`package_root` / `alias_root`）之内，越出包根立即报跨包越界错误（`file import crosses a package boundary; declare and import the package dependency`）。
- **`zxc format` 自动规范化规则**：
    - `0–2` 层保持 `./`、`../`、`../../`：手写 `..1/foo`、`..2/foo` 由 `zxc format --write` 自动展开为 `../foo`、`../../foo`；
    - `≥3` 层自动折叠：手写连续 `K`（`K >= 3`）个前导 `../`（如 `../../../../foo`）由 `zxc format --write` 自动折叠为 `..4/foo`。

### 2.4 语法二：祖先目录名锚点 `^<dir>/<subpath>`（含多级消歧 `^<parent>/<dir>/<subpath>`）

- **词法格式**：以 `^` 开头，后接至少两段以 `/` 分隔的非空合法路径段（禁止 `.`、`..`、空段、`\` 或尾斜杠）。
- **解析语义**：
    - 在当前文件父目录至所属包根目录（`package_root`，严格不越出包根）的祖先目录段序列 `[d_0, d_1, ..., d_{m-1}]` 中匹配锚点目录（支持单段 `^zig/partition/print` 或连续多段 `^backends/zig/partition/print`），命中祖先目录 `D` 后以 `D/<subpath>` 解析目标模块。
    - **重名祖先零猜测防歧义硬规则**：若锚点段在当前文件到包根的祖先链上命中 **`≥ 2` 个不同层级**（如 `src/output/tree/output/leaf.zx` 中写 `^output/helper`），编译器与 `zxc lint` 严禁静默猜测，直接报错提示重名歧义并指引写成 `^tree/output/helper` 或 `^src/output/helper`。
    - **未命中清晰诊断**：若包内祖先链不存在匹配目录段，直接报错并列出当前文件可用的祖先目录名列表。

### 2.5 语法三：文件内局部前缀声明（ZX `import prefix` / RX `<Prefix>` + `@<name>/<subpath>`）

- **ZX 语法**：
    ```zx
    import prefix part from "genz/analysis/partition"
    import prefix expr from "@/zx/analysis/analyzer/expressions"

    import indexed from "@part/exports/indexed"
    import evaluate from "@expr/calls/list"

    import type { Module } from "@part/root/model"
    ```
    - **上下文修饰词无破坏解析**：仅当 `import` 后紧跟标识符 `"prefix"` **且下一 token 为标识符 `<name>`**（再接 `from "<base>"`）时解析为局部前缀声明；普通默认导入 `import prefix from "./prefix"`（`prefix` 后紧跟 `from`）保持 100% 兼容，不新增全局保留字；禁止 `export prefix` 与 `import type prefix`。
- **RX 语法**：
    ```xml
    <Module>
        <Prefix as="part" from="genz/analysis/partition" />
        <Prefix as="zig_part" from="^zig/partition" />

        <Type from="model" as="Tree" />

        <Args in={Tree.Render} out={Tree.Render} />

        <Call
            module="@part/exports/indexed"
            in={{
                names: $in.names,
                entries: $ctx.render.root.entries,
                variants: $ctx.variant_names
            }}
        />

        <Call fn="@zig_part/print" />

        <Return value={$in} />
    </Module>
    ```
    - `<Prefix as="..." from="..." />` 仅作为 `<Module>` 顶部纯编译期声明节点（位于 `<Args>` 与一切执行节点之前，由 `zxc format` 自动置顶排列）。
- **约束规则**：
    - `<name>` 匹配 `^[a-zA-Z0-9_-]+$`（声明时 `as="part"` / `import prefix part` 不带 `@`，使用时写 `@part/<subpath>`）；
    - `<base>` 支持跨包路径（`genz/...`、`~scope/pkg/...`）、包根路径（`@/...`）、包级 `prefixes`（`@zig_backend/...`）、祖先锚点（`^zig/...`）及相对目录（`../...`、`..3/...`）；禁止指向 `std:*`/`zig:*`/`c:*`，**禁止套娃引用同一文件内声明的另一个局部 `prefix`**；
    - 禁止同文件重复声明同名 `prefix`；禁止与所属包 `pkg.yaml` `prefixes` 中的 `@<name>` 重名遮蔽（`prefix-shadow-conflict`）；声明后在当前文件零次引用时由 `zxc lint` 报 `unused-prefix` 错误。

### 2.6 语法四：`pkg.yaml` 包级 `prefixes` 路径别名（`prefixes: { "@<name>": "<dir>" }` + `@<name>/<subpath>`）

- **`pkg.yaml` 清单定义**：
    - 顶层键名固定为 **`prefixes`**，值为 `Record<string, string>` 映射：
        ```yaml
        name: zxc-compiler
        version: 0.1.0
        private: true

        prefixes:
            '@frontend': zx/frontend
            '@zx_analysis': zx/analysis
            '@rx_analysis': rx/analysis
            '@zig_backend': backends/zig
        ```
    - **键值校验**：Key 必须匹配 `^@[a-zA-Z0-9_-]+$`（禁止 `"@"`、`"@/"`、含 `/` 或重复 key）；Value 为相对当前包源码根（与 `@/<value>` 同基准）的非空规范化包内目录路径（禁止前导 `/`、反斜杠 `\`、尾斜杠 `/` 或 `.`/`..` 越出包根）。
    - **确定性展开与清晰诊断**：由于作用域包已迁至 `~scope/pkg`，任何 `@<name>/<subpath>` 只需查当前文件局部 `prefix` 表与当前包 `pkg.yaml` `prefixes` 表；若均未命中，编译器直接报明确错误：
      `unknown path prefix "@<name>"; declare it in pkg.yaml prefixes or file-level prefix (use "~<name>/..." for scoped packages)`。

### 2.7 统一适用位置、模块唯一身份、`index.zx` Barrel 与导入排序

```mermaid
flowchart LR
    S1["..N/subpath"] --> E["前端静态路径展开器"]
    S2["^dir/subpath"] --> E
    S3["文件级 @local/subpath"] --> E
    S4["包级 @prefix/subpath"] --> E
    S5["~scope/pkg 与既有 @/ ./ ../ pkg/"] --> E
    E --> N["唯一规范化物理路径 / 包导出目标"]
    N --> G["DAG 无环图 / 类型身份 / State 边界 / 增量指纹 / genz"]
```

1. **ZX / RX 全位置通用**：覆盖 ZX `import` / `import type` / `export ... from` 与 RX `<Type from>` / `<State from>` / `<Import from>` / `<Call fn>`（含 `模块路径.公开函数` 点号写法，如 `<Call fn="^zig/partition/operations.normalize" />`）/ `<Call module>` / `<Module fn>`。
2. **模块身份绝对唯一**：不同写法展开到同一物理文件时，共享唯一 `ModuleId`、名义类型身份、State 槽位与编译缓存，生成 `.zig` 逐字节不变。
3. **目录 `index.zx` Barrel 6 规则无缝延续**：`index.zx` 仍严守 `barrel-local-exports-only`（只允许 `./...` 本地导出，禁止重导出 `@/`、`@<prefix>/`、`^<dir>/`、`..N/`、`~scope/`）；其余 `prefer-barrel-import`、`no-barrel-bypass`、`barrel-explicit-index`、`barrel-self-import` 全部对展开后的规范化目标路径生效。
4. **`zxc format` 导入排序分组（`packages/lint/src/imports/order/{category,path_order}.zx`）**：
    1. 顶部局部前缀组：`import prefix <name> from "..."`（按 `<name>` 字典序，与下方导入空一行）；
    2. 值导入组：
        - 组 0（外部与内置）：`std:*` → `zig:*` → `c:` → 作用域包 `~scope/pkg` 与普通跨包 `<pkg>/...`（明确规定 `~scope/...` 在跨包组内的确定性排序位置并同步更新测试）；
        - 组 1（包内命名锚点）：`@/...` → `@<name>/...` → `^<dir>/...`；
        - 组 2（局部相对路径）：`..N/...`（按层数 `N` 降序再按子路径字典序）→ `../../...` → `../...` → `./...`；
    3. 类型导入组：`import type ...`（内部子顺序与值导入组一致）。

---

## 3. 编译器与工具链分模块实现计划（Feature 落点）

### 3.1 包名规范切换 `~scope/pkg` 与 `pkg.yaml` `prefixes` 清单层（`packages/pkgs` + `packages/cli` + `packages/compiler/build`）

- **`packages/pkgs/src/metadata/name.zx` & `packages/cli/src/package/manifest/decode/const.zx`**：
    - 将 `scoped` 首字符判定由 `ascii_at`（`'@'`）改为 `ascii_tilde`（`'~'`），更新错误提示文案为 `~scope/name`，验证 `packages/pkgs/src/workspace/specifier.zx` 对 `workspace:~`、`workspace:~1.2.0` 与 `workspace:~scope/b@^2.0.0` / `workspace:~scope/b@~2.0.0` 全用例通过。
- **`packages/cli/src/package/manifest/schema/{const,field,index}.zx` & `decode/{model,fields,own}.zx` & `presentation/render.zx` & `same_manifest.zx`**：
    - 新增 `prefixes_key: string = "prefixes"` 与 `Field.Prefixes`，校验 key `^@[a-zA-Z0-9_-]+$` 与包内相对目录 value（禁越界 `..`、绝对路径、反斜杠、重复 key），接入清单指纹等价比较。
- **`packages/compiler/build/{manifest_loader,source_graph/root,source_graph/resolve,report_unreferenced}.zig`**：
    - 自举 `pkg.yaml` 加载器同步解析 `~scope/pkg` 与 `prefixes`，将包级 `prefixes` 透传给编译器前端与未引用分析器。

### 3.2 ZX / RX 前端语法与统一静态路径展开核（`packages/compiler`）

- **`packages/compiler/src/zx/modules/specifier/check.zx`**：
    - `~<scope>/<pkg>[/...]` 校验并路由至 `Kind.Package`（拦截裸 `~`、`~/...`、单段 `~foo`）；
    - `@/`、`@<name>/...`、`..N/...`、`^<dir>/...`、`./...`、`../...` 统一路由至 `Kind.File`（词法层即与 `Kind.Package` 彻底解耦）。
- **ZX `import prefix` 解析（`packages/compiler/src/zx/frontend/parser/imports/{model,begin,step,finish,reference}.zx`）**：
    - 在 `Phase.Binding` 单 token 前瞻识别 `import prefix <ident> from "<base>"`，单独存入解析结果 `prefixes` 表，校验同文件重名与禁局部 `prefix` 链式套娃。
- **RX `<Prefix>` Schema 与声明提取（`packages/compiler/src/rx/schema/{execution,tree,attribute}/` & `rx/syntax/declaration/`）**：
    - 注册 `<Module>` 顶部纯声明标签 `<Prefix as="..." from="..." />`（位于 `<Args>` 之前），在 RX 引用提取阶段先构建当前模块局部前缀映射表。
- **ZX + RX 共用路径展开核（`packages/compiler/src/zx/modules/{path,project}/` & `packages/compiler/src/rx/{dependency_graph,path_segments}/`）**：
    - 单一事实源实现 `expandLocalPrefix` → `expandPackagePrefix` → `parseNumericLevel`（`..N/` + 包根越界阻断）→ `resolveAncestorAnchor`（`^<dir>/` + 多层同名祖先歧义阻断），ZX 与 RX 共用同一套展开与错误文案。

### 3.3 格式化、Lint 单一事实源与代码图谱 CLI（`packages/lint` + `packages/cli`）

- **`zxc format`（`packages/lint/src/formatting/{zx,rx}/` & `imports/order/`）**：
    - 支持 `import prefix` 与 `<Prefix>` 置顶标准排版、新分组排序（含 `~scope/pkg`、`@<name>/`、`^<dir>/`、`..N/`）、`..1/`/`..2/` 自动展开为 `../`/`../../` 以及 `≥3` 层原始 `../../../` 自动折叠为 `..N/`。
- **`zxc lint`（`packages/lint/src/{imports,policy,semantic}/` & `packages/cli/src/cli/lint/`）**：
    - `prefix-shadow-conflict`（阻断 error）：文件内局部 `prefix` 与同文件另一 `prefix` 或所属包 `pkg.yaml` `prefixes` 重名遮蔽时报错；
    - `unused-prefix`（阻断 error）：声明了 `import prefix` 或 `<Prefix>` 但当前文件零次使用时报错；
    - `ambiguous-ancestor-prefix`（阻断 error）：`^<dir>/...` 在包内祖先链命中多个同名目录段时报错并提示多级消歧写法；
    - 展开后物理路径接入全部 6 条 `index.zx` Barrel 规则；存量清零后将手写原始 `≥3` 层 `../../../` 升格为阻断 error。
- **代码图谱 CLI（`packages/cli/src/cli/inspect/callers.zx`）**：
    - `zxc map` 与 `zxc show --callers` 同步复用统一路径展开，准确解析 `~scope/pkg`、`@<prefix>/`、`^<dir>/`、`..N/`。

---

## 4. 全仓现有代码改造计划（存量 `15,492` 文件分三批演进）

> **铁律**：存量代码改造**必须在 `MP-3` 完成三阶段自编译不动点（`stage1 == stage2 == stage3`）并正式晋升新 `stage0` 之后**启动；每批改造均使用带双端目标路径一致性自检的确定性工具 + `zxc format --write`，且**改造前后自举生成的 `.zig` 代码必须 100% 逐字节一致**（零语义变化、零编译耗时与峰值 RSS 退化）。

### 4.1 写法选型准则

| 场景                                            | 标准写法                                                           | 示例                                                                              |
| :---------------------------------------------- | :----------------------------------------------------------------- | :-------------------------------------------------------------------------------- |
| **普通跨包 / 作用域跨包调用**                   | `<pkg>/...` / `~<scope>/<pkg>/...`                                 | `"genz/printer/render_checked"`、`"~scope/page"`                                  |
| **同目录及 1–2 层紧邻目录**                     | `./`、`../`、`../../`                                              | `"./model"`、`"../const"`、`"../../partition/print"`                              |
| **同子系统内跨 `≥3` 层子目录访问上层/兄弟分支** | 优先 **`^<祖先目录>/...`**（纯层级回退用 **`..N/...`**）           | `backends/zig/output/type_shards/render/file.rx` 调 `"^zig/partition/print"`      |
| **跨子系统访问包内核心公共域**                  | **`pkg.yaml` `prefixes`（`@<prefix>/...`）**（包根浅层用 `@/...`） | `"@frontend/lexer"`、`"@ast/declarations/builder"`                                |
| **同一文件内重复引用同一深层长前缀 `≥3` 次**    | **文件顶部 `import prefix` / `<Prefix>` + `@<local>/...`**         | `<Prefix as="part" from="genz/analysis/partition" />` + `"@part/exports/indexed"` |

### 4.2 三批次改造路线

1. **第一批（`MP-4`）：清零全仓 `348` 处原始 `≥3` 层 `../../../` 并锁死阻断规则**
    - `compiler`/`cli` 中跨向 `genz/`、`core/` 的越界相对路径（如 `../../../../genz/analysis/partition/exports/indexed`、`../../../../../core/type_table/empty`）统一归位为 `"genz/..."`、`"core/..."`；
    - `lint/src/semantic/**` 共 `120` 处 `../../../../zx/frontend/parser/...` 在 `lint` 构建清单与 `pkg.yaml` 中收敛为标准前缀；
    - `compiler`（~90 处）、`cli`（95 处）、`genz`（12 处）同包 `≥3` 层 `../../../` 按语义迁为 `^<dir>/...`、`@/...` 或 `..N/...`；
    - 全仓原始 `../../../` 归零后，在 `zxc lint` 中将手写原始 `≥3` 层 `../` 升格为阻断 error。
2. **第二批（`MP-5a`）：四大包 `pkg.yaml` `prefixes` 落地与 `2,663` 处超长 `@/a/b/c/...` 瘦身**
    - 为 `packages/compiler`（`@frontend`、`@zx_analysis`、`@zx_modules`、`@zx_ir`、`@zx_ownership`、`@rx_syntax`、`@rx_analysis`、`@zig_backend`）、`packages/genz`（`@ast`、`@printer`、`@lower`、`@uniqueness`、`@expr_analysis`、`@state_analysis`）、`packages/cli`（`@manifest`、`@compilation`、`@rx_cli`、`@lint_cli`）、`packages/lint`（`@layout`、`@formatting`、`@semantic`）配置标准 `pkg.yaml` `prefixes`；
    - 将同子系统内部的深层 `@/<subsystem>/...` 改写为高内聚可搬移的 `^<sub_anchor>/...`，将跨子系统的超长 `@/zx/frontend/parser/...` 改写为 `@frontend/parser/...`，运行 `zxc format --write` 重排并校验生成 `.zig` 逐字节不变。
3. **第三批（`MP-5b`）：单文件高频重复长前缀抽取 `import prefix` / `<Prefix>`**
    - 对全仓同一文件内重复相同 `≥3` 段深层目录前缀（长度 `≥ 24` 字符）`≥ 3–4` 次的 `71–176` 个高密度 `.zx` / `.rx` 文件，在文件顶部抽取 `import prefix` / `<Prefix>`，配合 `zxc format --write` 将原本因路径超长被迫多行折行的 `import` 与 `<Call>` 自动收拢为单行，再次校验生成 `.zig` 逐字节不变。

---

## 5. 分期排期与验收清单（对应 `todos_self_hosted.md` `MP-1..6`）

- [x] **`MP-1`（作用域包切换 `~scope/pkg`、`pkg.yaml` `prefixes` 清单支持 + `..N/` 与 `^<dir>/` 解析底座；免自举源码新语法）**：
    - 完成 `packages/pkgs`、`packages/cli`、`packages/compiler/src/zx/modules/specifier/` 对 `~scope/pkg` 的切换（禁包名 `@`，保持 `workspace:~` / `workspace:~scope/b@^2.0.0` 零歧义）并同步迁移 `packages/test/tests/` 下 11 个存量 `@scope/...` 测试文件 + 新增旧 `@scope/pkg` 报错提示测试；
    - 落地 `pkg.yaml` `prefixes` 字段解码/序列化/缓存指纹/`manifest_loader.zig` 透传，以及 ZX + RX 共用路径核的 `@<pkg_prefix>/...`、`..N/...`（含包根越界阻断）与 `^<dir>/...`（含多层同名祖先歧义阻断），补齐正反例与模块唯一身份单测。
- [x] **`MP-2`（ZX `import prefix` / RX `<Prefix>` + `zxc format` + `zxc lint` + `zxc map/show` 全工具链闭环；前置：`MP-1` `[x]`）**：
    - 落地 ZX 上下文 `import prefix <name> from "<base>"`（保留 `import prefix from "./prefix"` 默认导入兼容）与 RX `<Prefix as="..." from="..." />`；
    - 落地 `zxc format`（顶部前缀排版、新导入分组排序、`..1/`/`..2/` 实时展开与 `≥3` 层原始 `../../../` 折叠 `..N/` 辅助实现；实时开启推迟至 `MP-4` 以免阻塞 `MP-3` 三阶段自编译）、`zxc lint`（`prefix-shadow-conflict`、`unused-prefix`、`ambiguous-ancestor-prefix`、展开后 Barrel 6 规则校验）及 `zxc map`/`zxc show --callers`/`report-unreferenced` 适配，补齐格式化幂等与 Lint 正反例测试。
- [x] **`MP-3`（三阶段自编译不动点与新 `stage0` 晋升；前置：`MP-2` `[x]`）**：
    - 清缓存执行 `stage0 -> stage1 -> stage2 -> stage3`，确认 `stage2 == stage3` 逐字节一致且空闲隔离 `smoke_stage1.py` 编译耗时与峰值 RSS 零退化，正式晋升新 `stage0` 并更新 `.zig-cache/.cleanup-keep`。
- [x] **`MP-4`（现有代码改造第一批：清零全仓 `366` 处原始 `≥3` 层 `../../../` 并启用实时折叠与阻断 Lint；前置：`MP-3` `[x]`）**：
    - 全量归位 `compiler`/`cli`/`lint`/`genz` 中跨包越界相对路径与同包 `≥3` 层 `../../../`，确认生成 `.zig` 逐字节不变、`unref == 0`，启用 `zxc format` `≥3` 层 `../../../` 自动折叠 `..N/` 并将 `zxc lint` 手写原始 `≥3` 层 `../` 升格为阻断 error。
- [x] **`MP-5`（现有代码改造第二、三批：四大包 `pkg.yaml` `prefixes` 落地、深层 `@/` 与 `^<dir>/` 瘦身及高密度文件局部 `prefix` 抽取；前置：`MP-4` `[x]`）**：
    - 为 `compiler`/`genz`/`cli`/`lint` 配置 `pkg.yaml` `prefixes`，批量收敛 `2,663` 处超长 `@/a/b/c/...` 与同子系统 `^<dir>/`，对 `71–176` 个高密度重复前缀文件抽取 `import prefix` / `<Prefix>` + `zxc format --write` 折叠单行；验证生成 `.zig` 逐字节一致、`zxc lint` 全仓零告警、`smoke_stage1.py` 零退化。
- [x] **`MP-6`（全仓规范、技能与官网四语种文档同步及防漂移闭环；前置：`MP-5` `[x]`）**：
    - 同步更新根目录 `SKILL.md`、`rules/{代码规范,RX开发约定}.md`、`docs/{zx,rx}_design_doc.md` 与 `packages/website/content/docs/{en,zh,ja,ko}/`（原 `packages/skills/rx/` 已并入 `rules/` 规范；含 `~scope/pkg` 作用域包规范与 4 种路径语法），更新 `packages/test/tests/ergonomics/doc_examples_drift_test.ts` 并验证全绿。
