# 通用 CLI 标准库 `std:cli`（参考 Brocli）与 `zxc` 命令注册/帮助自动生成重构方案（`CLI-brocli`）

> **目标读者**：`/goal` 主控与执行者  
> **创建日期**：2026-12-15  
> **用户决策来源（2026-12-15 确认）**：
>
> 1. `packages/cli/src/package/command/const.zx` 中硬编码 `cli_build_usage`、`cli_check_usage`、`manifest_usage`、`init_usage`、`install_usage`、`index_usage` 等静态帮助文本是不合理的，帮助信息与参数校验必须由命令注册后自动生成与驱动；
> 2. 优先参考 [`drizzle-team/brocli`](https://github.com/drizzle-team/brocli) 的声明式命令与选项模型（而非 `commander.js` 的可变链式对象风格）；
> 3. **不新建独立 package，直接做成标准库 `std:cli`（源码位于 `packages/std/src/cli/`）**，供所有 zray 应用与 `zxc` 自身通过 `import ... from "std:cli"` 直接复用；先落盘详细设计方案并登记到待办队列，避免与当前工作区正在推进的 `packages/compiler/` 改动冲突。  
>    **登记位置**：[todos_self_hosted.md](todos_self_hosted.md) · [HANDOFF.md](自举执行计划/HANDOFF.md) · [user_request.log](user_request.log)

---

## 1. 现状问题盘点

当前 `zxc` CLI 的命令路由、参数解析、约束校验与帮助文本处于高度割裂状态：

1. **命令分发分散在 5 套平行入口中**：
    - `packages/cli/src/main.zig:26-43` 硬编码前置拦截 `args[1] == "report-unreferenced"` 并直转 `compiler.unreferenced.runReportsCli`；
    - `packages/cli/src/arguments/entry/{classify,package,check}.zx` 单独分流 `pkg`（7 个子命令）与 `check-rx`（`--entry` / 多源文件），`classify.zx:19` 仅在参数严格为单参数 `["--help"]` 时才识别帮助请求；`packages/cli/src/package/manifest/init/options.zx:16-22` 直接按 `in[1]` 硬下标取 `<name>`；
    - `packages/cli/src/arguments/{head,scan,valid,lint_options,build_options,package_init,package_install,options}.zx` 与 `parse.rx` / `resolve.rx` 负责常规编译与样式命令——`scan.zx` 用长达 130+ 行的大 `switch` 扫描选项，再把跨选项约束拆散到 `valid.zx`、`lint_options.zx`、`build_options.zx`、`options.zx` 中做手工交叉判定；
    - `packages/compiler/src/zx/modules/unreferenced.zig:1133-1176` (`runReportsCli`) 自己手写了一套 Zig `while` 循环解析 `--reports`、`--json`、`--out-json`、`--fail-on-findings`；
    - **重复解析闭环**：`packages/compiler/build/generate_parser.zig:16-20` 另行硬编码拦截 `--report-unreferenced` 并转入 `packages/compiler/build/report_unreferenced.zig:47-135`，在里面再写了一遍几乎重复的手写 Zig 解析循环与 5 条硬编码报错，解析出 `--reports` 后又在 `L114-128` 重新拼回 `forward_args` 字符串数组喂给 `runReportsCli` 二次解析。
2. **帮助文本与报错信息静态硬编码且已出现多处漂移**：
    - 全部全局与包管理用法文本静态堆在 `packages/cli/src/package/command/const.zx`（`manifest_usage`、`init_usage`、`install_usage`、`index_usage`、`cli_check_usage`、`cli_build_usage`），连顶层 `build`/`lint`/`format`/`verify`/`fpga`/`check-rx` 的用法也被塞进了 `package/command/`；
    - `packages/cli/src/main.zig:229-231` 直接拼接 `package_usage` 六段字符串打印整屏用法；`main.zig:66-67` 还在 `.RxEntryUsage` / `.RxSourcesUsage` 分支直接硬编码了两条 `check-rx` 用法提示字符串；`packages/cli/src/package/command/usage.zx` 仅在 4 个包管理分支里手写拼接子字符串；
    - 运行期提示中存在多处与选项名强耦合的静态文案（如 `packages/cli/src/cli/configuration/format_status.zx:15`、`packages/cli/src/cli/lint/run.rx:46` 提及 `--kind`，`packages/cli/src/cli/rx/execution/gateway/const.zx:4` 提及 `build --mode app` 与 `--result discard`），修改注册选项时需同步核对；
    - **已实证漂移与能力缺失**：
        - `arguments/const.zx` / `scan.zx` / `lint_options.zx` 已支持 `--check-ownership`，但 `package/command/const.zx` 中完全漏写；
        - `zxc format` 在 `cli_build_usage` 中列有 `--kind manifest|index`，但 `options.zx:114-118` 实际支持 `manifest|index|lock`（`const.zx` 第 13 行仅在 `lint` 行写了 `lock`）；
        - `zxc build --help`、`zxc lint --help`、`zxc pkg init --help` 以及 `-h` 短参数均不支持（`zxc build --help` 会被 `head.zx` 判为缺少位置参数然后整屏吐出全部命令用法）；
        - 参数非法时只打印整屏或笼统用法，无法精准指出具体错误（未知选项、缺失必填项、非法枚举值、互斥选项冲突或缺少依赖选项）。

---

## 2. 为什么优先参考 Brocli（而非 Commander.js）及 zray 适配原则

### 2.1 Brocli 与 Commander.js 的本质差异

| 维度               | `commander.js`（命令式 OOP 链）                           | `drizzle-team/brocli`（声明式 Schema + 组合）                                                         | 对 zray 的契合度                                                                  |
| :----------------- | :-------------------------------------------------------- | :---------------------------------------------------------------------------------------------------- | :-------------------------------------------------------------------------------- |
| **定义方式**       | `program.command(...).option(...).action(...)` 可变实例链 | `command({ name, desc, aliases, options, subcommands, handler })` 纯结构化定义                        | **Brocli 完胜**：zray 无类、无可变方法链、数据不可变                              |
| **选项复用**       | 挂在实例上或靠 `addOption` Imperative 拼装                | 选项组即普通对象/数组，直接展开组合进多个命令                                                         | **Brocli 完胜**：可直接用 ZX 对象/数组复用共享选项组（如通用编译选项、lint 选项） |
| **层级不变量**     | 允许同节点混挂动作与子命令，边界易模糊                    | **硬不变量**：同一节点不能同时有 `subcommands` 与 `positional`；有子命令无 handler 时自动展示该层帮助 | **Brocli 完胜**：天然消除歧义，使自动生成帮助与无环解析树严格一致                 |
| **可测试性与纯度** | 强耦合 `process.argv` 与 `console.log`/`process.exit`     | 内置纯解析与 `test(cmd, args)` 入口，无副作用返回解析结果                                             | **Brocli 完胜**：对齐 zray `pure` 解析/帮助生成 + 薄 I/O `run` 边界               |
| **文档元数据**     | 主要靠字符串拼装或外部 Hook                               | 原生导出 `commandsInfo` 结构化元数据，防止文档与实现漂移                                              | **Brocli 完胜**：可直接驱动 CLI 帮助、测试与网站文档校验                          |

### 2.2 zray 语言约束下的适配原则

1. **零运行时、零反射、纯 RX/ZX**：不使用 Zig 反射或动态字符串回调；所有命令节点、选项规格、位置参数与约束规则均为强类型 ZX 值，编译为普通静态 Zig。
2. **零递归树表示**：遵循 zray 零递归规范，命令树不采用自引用指针嵌套，而采用**扁平索引表**（`CommandNode[]` + `parent?: u32` + `children: u32[]` 索引，或构建期 `buildTree` 展平），解析与帮助遍历全用普通 `loop` 与索引完成。
3. **Zero copy 切片借用**：位置参数、字符串选项值及 `--` 后透传尾参直接复用输入 `args: string[]` 切片或下标索引，不产生额外深拷贝。
4. **纯逻辑与薄宿主彻底分离**：
    - `parse` / `formatHelp` / `formatUsage` / `formatError` / `commandsInfo` 全为**纯 ZX 函数**（不读进程 argv、不直接写 stdout/stderr、不调 `exit`），可被任意测试与工具链直接单测；
    - `run`（可选 RX 编排或薄宿主适配）仅负责接入 argv 与输出终端/退出码。
5. **组合式规则替代 `valid.zx` 硬编码补丁**：将“互斥（`conflicts`）”、“依赖（`requires` / `requires_any`）”、“值域约束（`choices`）”作为声明式规则随命令注册，由通用校验器统一检查并生成精准错误提示。

---

## 3. 标准库 `std:cli` 架构与纯 RX/ZX 接入机制

### 3.1 为什么做成 `std:cli` 且坚持纯 RX/ZX 实现

1. **零配置直接导入复用**：不单独设立新的包，开发者与 `zxc` 自身都无需修改 `pkg.yaml` 依赖表，直接通过 `import { command, flag, str, parse, formatHelp } from "std:cli"` 即可使用。
2. **补齐“源码型 `std:*`”加载机制（为 `FS-1` 铺路）**：
    - 当前 `packages/std/modules.json` 仅支持以 `.d.zx` + Zig 实现注册 `std:*` 模块；
    - 本方案在 `B1` 顺势扩展 `packages/std/modules.json`、`packages/compiler/build/standard.zig`、`packages/compiler/src/zx/modules/project/target/` 与 `packages/cli/src/cli/standard/`，支持**纯 RX/ZX 源码型 `std:*` 标准库模块**（如在 `modules.json` 中登记 `"kind": "source"` 与 `"entry": "src/cli/index.zx"`，按需随模块图编译，未被导入时不产生额外产物与体积开销，也不增加 `zxc-bootstrap` 常驻体积与 RSS）；
    - 该机制同时直接打通后续 `FS-1` 阶段将 `std:json` / `std:url` / `std:path` 等纯值标准库迁入 RX/ZX 的前置基础设施，`std:cli` 全程保持 **0 行手写 Zig 业务代码、0 个 `.d.zx` 胶水**。

### 3.2 分形目录结构（遵守 `snake_case`、`.zx ≤ 360L`、barrel `index.zx` 与零注释规范）

在 `packages/std/modules.json` 中注册 `"specifier": "std:cli"` 指向 `packages/std/src/cli/index.zx`，目录结构如下：

```text
packages/std/src/cli/
├── index.zx                # 统一公开导出 barrel（构造辅助、parse、help、commandsInfo 等）
├── model/                  # Schema 与结果核心类型
│   ├── index.zx
│   ├── schema.zx           # CommandSpec / CommandNode / OptionSpec / PositionalSpec / RuleSpec
│   ├── value.zx            # OptionKind / PositionalKind / OptionValue / ParsedMatch
│   └── outcome.zx          # ParseOutcome / HelpRequest / ErrorKind / HelpTheme / CommandInfo
├── schema/                 # Brocli 风格声明构造与树构建校验
│   ├── index.zx
│   ├── command.zx          # command(...) / tree(...)（校验无“subcommands + positional”冲突）
│   ├── option.zx           # flag(...) / str(...) / u64Opt(...) / enumOpt(...) / strList(...)
│   └── positional.zx       # requiredPos(...) / optionalPos(...) / variadicPos(...)
├── parse/                  # 通用无递归命令树解析与校验引擎
│   ├── index.zx
│   ├── resolve_command.zx  # 匹配子命令路径与默认根命令回退、拦截 -h/--help/-v/--version
│   ├── scan_args.zx        # 扫描 --opt val / --opt=val / -s / 位置参数 / -- 尾参透传
│   ├── validate_rules.zx   # 校验必填、整数范围、枚举值、互斥(conflicts)、依赖(requires)
│   └── parse.rx            # 编排：resolve_command -> scan_args -> validate_rules -> ParseOutcome
├── help/                   # Brocli 风格自动帮助、单行 Usage、精准错误与文档元数据
│   ├── index.zx
│   ├── format_usage.zx     # 生成 `Usage: <path> [subcommand] <pos> [options]`
│   ├── format_help.zx      # 生成对齐的 Usage / Commands / Arguments / Options 分段帮助
│   ├── format_error.zx     # 生成精准错因 + 对应命令 Usage + `--help` 引导
│   └── commands_info.zx    # 导出结构化 CommandInfo[] 供文档生成与一致性检查
└── run.rx                  # 薄运行入口编排（解析 + 分发 + 帮助/报错输出约定）
```

### 3.3 核心 API 与语义契约

#### （1）Schema 构造器（对齐 Brocli 声明体验）

- **命令节点**：
    - `ProgramSpec`: `{ name: string, version?: string, desc?: string, allow_unknown?: bool, commands: CommandSpec[], root?: CommandSpec }`
        - `root` 可选：用于像 `zxc <source.zx>` 这样允许省略显式子命令、直接走默认根命令的场景；若未设 `root`，调用根命令无匹配子命令时直接输出全局帮助（与 Brocli 一致）。
    - `CommandSpec`:
        ```text
        {
            id: string,
            name: string,
            aliases?: string[],
            desc: string,
            short_desc?: string,
            hidden?: bool,
            allow_tail?: bool,          // 是否支持 `-- <tail...>` 透传尾参
            options?: OptionSpec[],
            positionals?: PositionalSpec[],
            rules?: OptionRule[],       // 跨选项互斥与条件依赖规则
            subcommands?: CommandSpec[] // 不变量：非空时禁止定义 positionals
        }
        ```
- **选项类型 (`OptionKind`)**：
    - `flag({ key, long, short?, desc, hidden? })`：布尔开关（支持 `--flag` 与 `-f`，重复传同一开关报重复错误；可选支持显式成对开关互斥组如 `--no-comments` vs `--allow-comments`）。
    - `str({ key, long, short?, value_name?, desc, required?, default_value?, hidden? })`：单值字符串选项，支持 `--opt val` 与 `--opt=val`。
    - `u64Opt({ key, long, short?, value_name?, desc, min?, max?, required?, default_value?, hidden? })`：无符号整数选项（自动校验非负整数与边界）。
    - `enumOpt({ key, long, short?, value_name?, choices, desc, required?, default_value?, hidden? })`：限定离散合法值的选项（自动校验并在帮助中展示 `choices` 列表）。
    - `strList({ key, long, short?, value_name?, min_items?, desc, variadic_until_option?, hidden? })`：支持重复传递或 `--reports a b c` 连续收集多值直至遇到下一个 `--` 选项。
- **位置参数 (`PositionalKind`)**：
    - `Required`（`<name>`）、`Optional`（`[name]`）、`Variadic`（`<name...>` / `[name...]`，只允许位于位置参数末尾）。
- **跨选项规则 (`OptionRule`)**：
    - `Conflicts { a: string, b: string }`（如 `--check` 与 `--write`、`--semantic` 与 `--kind`）；
    - `Requires { when_key: string, needs_key: string }`（如 `--fail-on-findings` 依赖 `--report-unreferenced`、`--node-lib` 依赖 `--host=node`、`--run` 依赖 `--watch`）；
    - `RequiresValue { when_key: string, equals: string, disallow_keys?: string[], require_keys?: string[] }`（如 `--mode=lib` 禁止 `--asm`/`--target`/`--cpu`/`--optimize`/`--result`、`--host=node` 禁止 `--mode=lib`/`--result`）；
    - `RequiresAny { when_key: string, any_of: string[] }`（如 `--project` 在 `lint` 下依赖 `--semantic`）。

#### （2）解析规则 (`parse(program, args) -> ParseOutcome`)

1. **帮助与版本优先拦截**：
    - 任意命令层级遇到 `-h` 或 `--help`（在 `--` 尾参分隔符之前），立即返回 `Outcome.Help { command_index }`，打印**该命中命令节点**的自动帮助，不因缺少必填参数或必填选项而提前报错；
    - 根层级遇到 `-v` 或 `--version`（若 `ProgramSpec.version` 已配置），返回 `Outcome.Version { version }`。
2. **子命令匹配与默认根命令回退**：
    - 从 `args[0]` 起按当前命令的 `subcommands`（含 `aliases`）向下匹配，直到遇到第一个非子命令 token（选项或位置参数）；
    - 若命中某父命令且其定义了 `subcommands` 但无自身 `positionals`/动作（如 `zxc pkg` 或仅有 `zxc` 且无匹配），直接返回该层 `Help`；
    - 若在根层级第一个非选项 token 不是已知子命令（如 `zxc main.zx --out main.zig`）且配置了 `root` 默认命令，则自动回落至 `root` 命令并从 `args[0]` 开始按 `root` 规则解析；
    - 若命中了非选项 token 但既非合法子命令、目标命令又不接受位置参数，报精准错误 `unknown command / unexpected argument`。
3. **参数与选项扫描**：
    - 支持 `--name value`、`--name=value`、`-s value`、`-s=value` 及多处混合；
    - 遇到 `--`（当 `allow_tail == true` 时）停止选项与位置参数扫描，将其后全部参数切片无拷贝存入 `tail_args`；若 `allow_tail == false` 则报错提示不支持尾参透传；
    - 严格区分选项取值缺失（如 `--out` 后无值或紧跟另一选项时的清晰报错）、未知选项（带命令提示）、重复单值选项、非法枚举值、非法整数、位置参数不足或过多。

#### （3）Brocli 风格自动帮助、单行 Usage 与精准错误格式

默认输出采用无颜色、确定性的纯文本布局（可选通过 `HelpTheme` 开启 ANSI 高亮，测试与脚本默认纯文本）：

- **`formatHelp(program, command_index, theme?)` 示例布局（父命令含子命令，如 `zxc` / `zxc pkg`）**：
    ```text
    zxc — zray compiler and toolchain

    Usage:
      zxc <command> [options]
      zxc <source> [options]

    Commands:
      build          Build an executable or library from a source entry
      format         Format .zx, .rx, and pkg.yaml files
      lint           Run syntax, style, barrel, and semantic lint checks
      check          Run ownership conflict analysis on a source or directory
      verify         Formally verify contracts using an SMT solver
      fpga           Generate SystemVerilog kernel from a source entry
      check-rx       Validate standalone or entry RX flow graphs
      report-unreferenced  Merge and report unreferenced modules across reports
      pkg            Manage packages, workspaces, lockfiles, and registry index

    Global Options:
      -h, --help     Show help information
      -v, --version  Show version information

    Run `zxc <command> --help` for command-specific options.
    ```
- **叶子命令帮助示例（如 `zxc build --help`）**：
    ```text
    Usage:
      zxc build <source> --out <program> [options] [-- <app-args...>]

    Arguments:
      <source>                  Entry .zx or .rx source file (required)

    Options:
      --out <program>           Output binary or directory path (required)
      --mode <mode>             Build output mode (choices: app, lib; default: app)
      --host <host>             Execution host (choices: process, node; default: process)
      --node-lib <file>         N-API wrapper output path (requires --host node)
      --result <mode>           Process host result mode (choices: json, discard; default: json)
      --watch                   Watch source files and rebuild on changes
      --run                     Run built native app after watch rebuild (requires --watch)
      --project <pkg.yaml>      Explicit package manifest path
      --asm <program.s>         Emit assembly file
      --target <triple>         Target triple
      --cpu <features>          Target CPU features
      --optimize <mode>         Optimization mode (choices: debug, safe, fast, small; default: safe)
      --solver <solver>         Formal verification solver (e.g. z3)
      --no-cache                Disable incremental compilation cache
      --cache-stats             Print cache statistics
      -h, --help                Show help information
    ```
- **精准错误输出 (`formatError`)**：
    ```text
    error: missing required option '--out' for 'zxc build'

    Usage: zxc build <source> --out <program> [options] [-- <app-args...>]
    Run `zxc build --help` for more information.
    ```
- **全局总览紧凑模式**：如测试或出错回退仅需紧凑用法时，通过 `formatUsage` / `formatAllUsage` 自动遍历注册表生成，**全仓零手写静态 `*_usage` 字符串**。

---

## 4. `zxc` 全量命令树清点与迁移映射

逐一核对现有 `packages/cli/src/arguments/` 与 `main.zig` 实现，完整命令树映射如下（迁移后所有参数行为等价且补齐缺漏帮助）：

| 命令路径                 | 位置参数                                     | 选项（长名 / 值类型 / 默认或枚举）                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  | `--` 尾参               | 核心规则 / 约束                                                                                                                                                                                                                                                               |
| :----------------------- | :------------------------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | :---------------------- | :---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `<source>`（默认根编译） | `<source>` (required)                        | `--project` (str), `--out` (str), `--solver` (str), `--no-cache` (flag), `--cache-stats` (flag), `--warn-loop-copy` (flag), `--warn-shortcuts` (flag), `--warn-redundant-widen` (flag), `--check-ownership` (flag)                                                                                                                                                                                                                                                                                                  | 否                      | 默认无子命令入口                                                                                                                                                                                                                                                              |
| `build`                  | `<source>` (required)                        | `--out` (str, required), `--mode` (enum: `app\|lib`), `--host` (enum: `process\|node`), `--node-lib` (str), `--result` (enum: `json\|discard`), `--watch` (flag), `--run` (flag), `--project` (str), `--asm` (str), `--target` (str), `--cpu` (str), `--optimize` (enum: `debug\|safe\|fast\|small\|Debug\|ReleaseSafe\|ReleaseFast\|ReleaseSmall`), `--solver` (str), `--no-cache` (flag), `--cache-stats` (flag), `--warn-loop-copy` / `--warn-shortcuts` / `--warn-redundant-widen` / `--check-ownership` (flag) | 是（仅 `--run` 时有效） | `mode=lib` 禁 `asm/target/cpu/optimize/result`；`host=node` 禁 `mode=lib/result`；`--node-lib` 需 `host=node`；`--run` 需 `--watch` 且禁 `mode=lib`/`host=node`/`--target`                                                                                                    |
| `format`                 | `[paths...]` (variadic, default `.`)         | `--check` (flag), `--write` (flag), `--kind` (enum: `manifest\|index\|lock`)                                                                                                                                                                                                                                                                                                                                                                                                                                        | 否                      | `--check` 与 `--write` 互斥；禁 `--project`/`--out`/`--solver`/cache/warn                                                                                                                                                                                                     |
| `lint`                   | `[paths...]` (variadic, default `.`)         | `--kind` (enum: `manifest\|index\|lock`), `--semantic` (flag), `--workspace` (flag), `--project` (str), `--max-lines` (u64), `--no-comments` (flag), `--allow-comments` (flag), `--warn-loop-copy` (flag), `--warn-shortcuts` (flag), `--warn-redundant-widen` (flag), `--report-unreferenced` (flag), `--fail-on-findings` (flag), `--check-ownership` (flag)                                                                                                                                                      | 否                      | `--no-comments` 与 `--allow-comments` 互斥；`--workspace` 禁 `--project`/`--kind` 且要求单路径；`--semantic` 禁 `--kind` 且要求单路径；`--project` 需 `--semantic`；`--report-unreferenced` 需 `--semantic` 或 `--workspace`；`--fail-on-findings` 需 `--report-unreferenced` |
| `check`                  | `<source-or-dir>` (required)                 | `--project` (str), `--warn-loop-copy` (flag), `--warn-shortcuts` (flag), `--warn-redundant-widen` (flag), `--report-unreferenced` (flag), `--fail-on-findings` (flag), `--check-ownership` (flag)                                                                                                                                                                                                                                                                                                                   | 否                      | `--fail-on-findings` 需 `--report-unreferenced`；禁 `--out`/`--solver`                                                                                                                                                                                                        |
| `verify`                 | `<source>` (required)                        | `--project` (str), `--solver` (str), `--out` (str), `--no-cache` (flag), `--cache-stats` (flag)                                                                                                                                                                                                                                                                                                                                                                                                                     | 否                      | 禁 `warn-*`/`--check-ownership`                                                                                                                                                                                                                                               |
| `fpga`                   | `<source>` (required)                        | `--out` (str, required), `--project` (str), `--solver` (str), `--clocked` (flag), `--no-cache` (flag), `--cache-stats` (flag)                                                                                                                                                                                                                                                                                                                                                                                       | 否                      | 仅 `fpga` 允许 `--clocked`；禁 `warn-*`/`--check-ownership`                                                                                                                                                                                                                   |
| `check-rx`               | `[modules...]` (variadic, 与 `--entry` 互斥) | `--entry` (str), `--project` (str)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  | 否                      | 传 `--entry` 时仅允许单入口 + 可选 `--project`；不传 `--entry` 时至少 1 个 `<module.rx>` 且禁 `--project`                                                                                                                                                                     |
| `report-unreferenced`    | 无                                           | `--reports` (strList, required, min 1), `--json` (flag), `--out-json` (str), `--fail-on-findings` (flag)                                                                                                                                                                                                                                                                                                                                                                                                            | 否                      | 统一纳入主命令树，消除 `main.zig` 硬编码分支                                                                                                                                                                                                                                  |
| `pkg init`               | `<name>` (required)                          | `--version` (str), `--entry` (str), `--private` (flag)                                                                                                                                                                                                                                                                                                                                                                                                                                                              | 否                      | —                                                                                                                                                                                                                                                                             |
| `pkg install`            | `[pkg.yaml]` (optional)                      | `--index` (str), `--offline` (flag), `--frozen-lockfile` (flag)                                                                                                                                                                                                                                                                                                                                                                                                                                                     | 否                      | `--index` 取值非空且不以 `--` 开头                                                                                                                                                                                                                                            |
| `pkg inspect`            | `[pkg.yaml]` (optional)                      | 无                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  | 否                      | —                                                                                                                                                                                                                                                                             |
| `pkg workspace`          | `[pkg.yaml]` (optional)                      | 无                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  | 否                      | —                                                                                                                                                                                                                                                                             |
| `pkg graph`              | `[pkg.yaml]` (optional)                      | 无                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  | 否                      | —                                                                                                                                                                                                                                                                             |
| `pkg index`              | `[index.json]` (optional)                    | 无                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  | 否                      | —                                                                                                                                                                                                                                                                             |
| `pkg resolve`            | `<name> <range> [index.json]`                | 无                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  | 否                      | 2 个必填 + 1 个可选位置参数                                                                                                                                                                                                                                                   |

### 迁移收口后物理清理清单

- 物理删除 `packages/cli/src/package/command/const.zx` 与 `packages/cli/src/package/command/usage.zx`；
- 移除 `packages/cli/src/main.zig` 中的 `usage()` 硬编码拼接（`L229-231`）、`package_usage` 导入、`check-rx` 两条硬编码用法字符串（`L66-67` `.RxEntryUsage`/`.RxSourcesUsage`）以及 `report-unreferenced` 手工前置拦截（`L26-43`）；
- 移除 `packages/cli/src/package/manifest/init/options.zx:16-22` 的原始 `in[1]` 硬下标位置参数读取（改消费结构化 `ParsedMatch`）；
- 统一消除 `packages/compiler/src/zx/modules/unreferenced.zig:1133` `runReportsCli` 中的手写命令行扫描循环，以及 `packages/compiler/build/report_unreferenced.zig:47-135` 中重复的手写参数循环和 `forward_args` 二次重解析拼装（两处共用同一结构化输入核心）；
- 物理替代并删除旧 `packages/cli/src/arguments/` 下各手工扫描/分流碎片（`head.zx`、`scan.zx`、`valid.zx`、`lint_options.zx`、`build_options.zx`、`package_init.zx`、`package_install.zx`、`entry/{classify,package,check}.zx`），仅保留把 `std:cli` 的 `ParsedMatch` 映射为下游 `Options` / `PackageRequest` 的薄适配器。

---

## 5. 四阶段实施路线与验收门禁（`B1` → `B4`）

> **排期与依赖边界**：`B1` 需要扩展 `std:*` 纯 RX/ZX 源码模块解析能力并晋升一次 `stage0`（以便自举包 `packages/cli` 在 `B2`/`B3` 直接 `import ... from "std:cli"`，同时为 `FS-1` 铺平标准库纯 RX/ZX 化路径）；`B2`–`B4` 均无需新 `stage0`。整体排在 `S4`–`S6` 收口之后、`SH-5.2`/`SH-5.3` 之前执行，严禁与编译器核心或性能波混编。

### 5.1 `B1`：纯 RX/ZX `std:*` 接入机制 + `std:cli` 核心库与单测套件（含 `stage0` 晋升）

- 扩展 `packages/std/modules.json`、`packages/compiler/build/standard.zig`、`packages/compiler/src/zx/modules/project/target/` 与 `packages/cli/src/cli/standard/`，支持纯 RX/ZX 源码型 `std:*` 模块按需编译加载；
- 在 `packages/std/src/cli/` 注册并实现 `"std:cli"`（Schema 构造、无递归命令树、通用解析、跨选项规则校验、Brocli 风格 `formatHelp`/`formatUsage`/`formatError`/`commandsInfo`）；
- 在 `packages/test/tests/std/cli/` 新增纯单元测试与帮助文本快照测试（覆盖子命令嵌套、别名、默认根命令、`-h/--help` 各级拦截、`--` 尾参、枚举/整数/必填/互斥/依赖报错、`commandsInfo` 结构导出）；
- 本阶段**零修改 `packages/cli` 业务命令逻辑**，验证 `zxc lint --no-comments packages/std/src/cli` 通过、确认 `zxc-bootstrap` 体积与 RSS 无退化后执行 Tier 2 不动点晋升 `stage0`。

### 5.2 `B2`：小范围试点接入（`zxc pkg` 7 子命令 + `check-rx` + `report-unreferenced`）

- 严格遵循 [WAY.md](../WAY.md)“先小范围试点再扩面”：先在 `packages/cli` 通过 `import ... from "std:cli"` 接入，仅迁移 `zxc pkg`（`init`/`install`/`inspect`/`workspace`/`graph`/`index`/`resolve`）、`check-rx` 与 `report-unreferenced`；
- 同步消除 `main.zig:66-67` 两条硬编码 `check-rx` 用法提示、`package/manifest/init/options.zx` 的原始 `in[1]` 硬下标位置参数读取，以及 `compiler/build/report_unreferenced.zig` 与 `unreferenced.zig` 之间重复手写解析与 `forward_args` 二次解析路径；
- 校验现有包管理与未引用回归全绿（如 `packages/test/tests/package_manifest/**`、`package_install/**`、`semantic_lint/unreferenced_test.ts`），并对比冷构建耗时、峰值 RSS 与 `zxc` 产物体积无明显回退。

### 5.3 `B3`：全量 `zxc` 命令树迁移与旧解析/硬编码清理

- 将 `<source>`、`build`、`format`、`lint`、`check`、`verify`、`fpga` 全部注册进统一的 `cli` 命令注册表并接入 `std:cli` 解析与帮助输出；
- 物理删除 `packages/cli/src/package/command/{const,usage}.zx` 与旧 `arguments/` 手工解析器，剥离 `main.zig` 硬编码 `usage()` 与 `unreferenced.zig` 手工解析，并逐一核对引用 CLI 选项名的运行期提示（`format_status.zx`、`cli/lint/run.rx`、`gateway/const.zx`）与注册表保持一致；
- 按需微调少量断言旧单行帮助格式的测试（`packages/test/tests/package_manifest/init_cases.ts`、`packages/test/tests/semantic_lint/{comments,options,unreferenced,workspace}_test.ts`），并补充全命令树 `zxc --help`、`zxc -h`、`zxc <cmd> --help`、`zxc pkg <subcmd> --help` 与精准错误回归测试。

### 5.4 `B4`：文档同步、`commandsInfo` 校验与 `FS-1` 契约对齐

- 更新 `packages/std/README.md`、`packages/cli/README.md` 与 `packages/website/content/docs/{en,zh,ja,ko}/cli.md`；
- 在测试中通过 `commandsInfo` 核对注册命令集与文档一致，消除“命令改了文档漏改”；
- 在 `FS-1` 任务中直接复用本次建好的纯 RX/ZX 源码型 `std:*` 加载机制迁入其余纯值标准库模块。

### 5.5 验收硬门禁

1. **零 Zig / 零越界**：`packages/std/src/cli` 100% 为纯 RX/ZX（0 行新增业务 `.zig`、0 个 `.d.zx`、0 个 `zig:*`/`memory.*` 越界写法）；
2. **代码与风格门禁**：`zxc lint --no-comments packages/std/src/cli packages/cli/src` 全绿（所有 `.zx ≤ 360L`、严格 `snake_case` 与 barrel 规范）；
3. **自举基线安全**：`audit_wave.py --base HEAD --diagnosis-gate --check-serve` 返回 `AUDIT=PASS`，`zxc-bootstrap` 体积与冷态基准无退化；
4. **行为回归全绿**：`zxc` 编译、格式化、语义/工作区 lint、所有权检查、包管理、未引用报告与新增 CLI 帮助/报错 E2E 测试全部通过。
