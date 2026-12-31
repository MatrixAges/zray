模块由路径标识。让文件组织与业务职责保持一致，便能在不依赖任意别名注册表的情况下理解导入。

### RX 服务路径

`Call.module` 和 `Import.from` 相对调用方模块解析 `.rx` 模块（省略 `.rx` 后缀时会自动补齐：`./load` 与 `load.rx` 指向同一个同级模块）。`Call.fn`、`Module.fn` 和 `Type.from` 解析 `.zx` 模块（省略 `.zx`；`Call.fn` 和 `Module.fn` 也支持 `<module>.<exportName>` 指向具名导出），`State.from` 解析 `.state.zx` 状态文件。

所有 RX 路径属性（`Call.module`、`Call.fn`、`Module.fn`、`Type.from`、`State.from`、`Import.from`）均支持同一套正交路径形式：

| 形式                                                              | RX 行为                                                   |
| ----------------------------------------------------------------- | --------------------------------------------------------- |
| `users/load`、`./load`、`../shared/load`、`../../shared/load`     | 相对调用方 0–2 层的模块，位于所属包根目录内               |
| `..3/shared/load`（`..N/<subpath>`，`N >= 1`）                    | 向上回退 `N` 层父目录，位于所属包根目录内                 |
| `^shared/load`、`^parent/shared/load`                             | 所属包根目录内的祖先目录锚点                              |
| `@/shared/load`                                                   | 所属包或项目根目录                                        |
| `@ops/double`（`@<name>/<subpath>`）                              | 文件内 `<Prefix>` 或包清单 `pkg.yaml` `prefixes` 路径别名 |
| `~acme/orders/create`、`orders/create`（`<pkg>/...`）             | 作用域包（`~scope/pkg`）或普通包导出路径                  |
| `/users/load`                                                     | 拒绝：绝对路径                                            |
| 越出所属包或项目根目录的路径                                      | 拒绝                                                      |
| 反斜杠、冒号（`std:`/`zig:`/`c:` 协议除外）或末尾斜杠             | 拒绝                                                      |
| 将 `app.rx`、Gateway 文件或 State 文件（`.state.zx`）作为 RX 服务 | 拒绝                                                      |

`app.rx` 是保留文件名，嵌套目录中也不能用它命名普通模块。路径规范化是词法处理，不会解析文件系统符号链接。

### 声明依赖

```rx
<Module>
    <Prefix as="ops" from="@/shared/ops" />

    <Import from="shared/validate" />

    <Call module="orders/create" in={$in} />

    <Call fn="@ops/double" />

    <Return value={$ctx.double} />
</Module>
```

`<Prefix as="..." from="..." />` 用于在 `<Module>` 顶部（`<Type>`、`<State>`、`<Args>` 与执行步骤之前）声明仅在当前文件生效的编译期路径前缀。声明时 `as` 不写 `@`，引用时写为 `@<name>/<subpath>`。`from` 支持相对路径、`..N/`、`^<dir>/`、`@/`、`pkg.yaml` 中的 `@<prefix>/` 或外部包路径（禁止指向 `std:`/`zig:`/`c:` 或另一个文件内 `<Prefix>`），不可遮蔽 `pkg.yaml` `prefixes`，且必须在当前模块中使用。

`Import` 声明一条图上的边，不会执行被导入模块，也没有 `as` 别名。服务调用本身已经声明依赖边，无需为了启用调用而重复导入。

### ZX 导入

ZX 文件导入必须省略 `.zx` 后缀。使用 `./calculate_quote`；显式写成 `./calculate_quote.zx` 会报错。所有模块标识符均按首字符实现正交分区：

| 形式                                              | 含义与规则                                                                                                                                                                                                                                                              |
| ------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `./...`、`../...`、`../../...`                    | 相对导入文件 0–2 层的局部路径                                                                                                                                                                                                                                           |
| `..N/<subpath>`                                   | 向上回退 `N` 层父目录（`N >= 1`，无前导零），不可越出包根目录。`zxc format` 会将 `>=3` 层连续 `../` 自动折叠为 `..N/`，并将 `..1/`/`..2/` 展开为 `../`/`../../`；`zxc lint` 会以 `deep-relative-import` 拦截原始 3 层及以上的 `../`                                     |
| `^<dir>/<subpath>`                                | 包根目录内的祖先目录锚点。若祖先链存在重名目录会触发 `ambiguous-ancestor-prefix`，需补充父目录消歧，如 `^<parent>/<dir>/<subpath>`                                                                                                                                      |
| `@/<subpath>`                                     | 所属包或项目根目录；没有项目配置时使用 CLI 当前工作目录                                                                                                                                                                                                                 |
| `@<name>/<subpath>`                               | 命名路径前缀，来自文件内 `import prefix <name> from "<base>"` 或 `pkg.yaml` 的 `prefixes: { "@<name>": "<dir>" }`。普通默认导入 `import prefix from "./prefix"` 仍合法；禁止遮蔽 `pkg.yaml` `prefixes`（`prefix-shadow-conflict`）或声明未使用的前缀（`unused-prefix`） |
| `~<scope>/<pkg>[/<subpath>]`                      | 作用域包名（取代旧的 `@scope/pkg`；`@` 专用于路径与前缀）                                                                                                                                                                                                               |
| `<pkg>[/<subpath>]`、`std:`、`lib:`、`zig:`、`c:` | 普通无作用域包、标准库模块、库接口与原生接口                                                                                                                                                                                                                            |

```zx
import prefix ops from "@/pricing/ops"

import round from "~acme/math/round"

import applyDiscount from "@ops/discount"

import calculateQuote from "./calculate_quote"

import type { Money } from "./types"

export type Input = Money

export type Output = Money

export default function (in: Input): Output {
    return round(applyDiscount(calculateQuote(in)))
}
```

`zxc format` 会将 ZX 导入按五组排序：文件内 `import prefix` 声明、内置模块与外部包（`std:`、`zig:`、`c:`、`~scope/pkg`、`<pkg>`）、包内锚点（`@/`、`@<prefix>/`、`^<dir>/`）、相对路径（`..N/`、`../../`、`../`、`./`），以及 `import type` 语句（内部子顺序相同）。

目录聚合文件 `index.zx` 仅允许再导出本目录子树内的 `./...` 本地模块，禁止再导出 `../`、`..N/`、`^<dir>/`、`@/`、`@<prefix>/` 或外部包。

默认函数导入来自可执行 ZX 文件，共享类型和枚举导入来自纯类型文件。纯类型文件至少导出一个类型或枚举，没有默认函数。不要用可执行模块导出的 `Input` 替代共享类型模块。

无扩展名的文件路径只补齐 `.zx`，不会搜索目录入口或其他语言后缀。包名与 `std:`、`lib:`、`zig:`、`c:` 导入仍按各自的模块规则解析。

### 两种依赖图都必须无环

编译器检查的依赖也包括未使用的导入。即使某个分支从不执行，也不能让依赖环变得合法。将共享工作移入更底层的模块，通过输入传递父模块持有的值。

继续阅读[依赖设计](/docs/keep-dependencies-acyclic)。
