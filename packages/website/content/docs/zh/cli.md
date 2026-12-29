CLI 用于编译 ZX 与 RX 模块、格式化并静态检查源码、管理包依赖、执行形式化验证以及生成硬件代码。从仓库构建后得到 `zig-out/bin/zxc`；若已放入 `PATH`，也可以直接使用 `zxc`。

### 编译与构建

```sh
zxc packages/cli/examples/quote.zx --out /tmp/quote.zig
zxc build main.rx --out ./app
zxc build pkg.yaml --mode lib --out ./dist/pkg
zxc build main.rx --host node --out addon.node
zxc build main.rx --out ./app --watch --run -- --port 8080
```

| 命令                | 用途                                                                                                                                  |
| ------------------- | ------------------------------------------------------------------------------------------------------------------------------------- |
| `zxc <source>`      | 从入口 `.zx` 或 `.rx` 生成 Zig 源码（`--out`）                                                                                        |
| `zxc build <input>` | 构建本机可执行文件、Node 原生插件（`--host node`）或库产物（`--mode lib`），支持 `--target`、`--cpu`、`--optimize` 与 `--watch --run` |

### 格式化、Lint 与检查

```sh
zxc format packages/cli/examples/quote.zx --write
zxc lint pkg.yaml --semantic --report-unreferenced
zxc check src --check-ownership
zxc check-rx --entry main.rx --project pkg.yaml
zxc report-unreferenced --reports comp.json cli=cli.json --fail-on-findings
```

| 命令                      | 用途                                                                                                  |
| ------------------------- | ----------------------------------------------------------------------------------------------------- |
| `zxc format`              | 格式化 `.zx`、`.rx` 或包配置文件（`--check`、`--write`、`--kind`）                                    |
| `zxc lint`                | 对单文件、配置、整包语义图（`--semantic`）或工作区（`--workspace`）静态检查                           |
| `zxc check`               | 检查 `.zx`/`.rx` 文件或目录的所有权、循环复制告警及未引用代码                                         |
| `zxc check-rx`            | 检查 RX 模块集合或 `--entry` 指定的 RX/Gateway/State 项目                                             |
| `zxc map`                 | 列出模块路径、导出签名（`--sig`）、依赖和副作用（`--deps`），支持 `--json`                            |
| `zxc show`                | 查看模块信息，用 `--callers` 查找调用位置，支持 `--json`                                              |
| `zxc profile`             | 用 `--static` 统计生成的 Zig 代码中的复制、内存分配和边界检查，用 `--compare` 对比基线，支持 `--json` |
| `zxc test`                | 按变更分类、缓存并运行受影响的测试（`--changed`、`--since`、`--classify-only`、`--json`）             |
| `zxc report-unreferenced` | 合并跨包未引用分析 JSON 报告                                                                          |

### 形式化验证与硬件输出

| 命令         | 用途                                                               |
| ------------ | ------------------------------------------------------------------ |
| `zxc verify` | 对模块或 `pkg.yaml` 运行 SMT 形式化验证（`--solver`、`--out`）     |
| `zxc fpga`   | 从 ZX 源码生成 SystemVerilog 硬件模块（`--out`，可选 `--clocked`） |

### 包管理

通过 `zxc pkg` 管理包清单、锁文件、工作区与索引解析：

- `zxc pkg init` — 创建新的 `pkg.yaml` 清单
- `zxc pkg install` — 解析依赖并安装生成 `pkg.lock.json`
- `zxc pkg inspect` — 以 JSON 输出规范化后的清单元数据
- `zxc pkg workspace` — 检查工作区成员及共享配置
- `zxc pkg graph` — 打印解析后的依赖拓扑图
- `zxc pkg index` — 查看索引中的可用包
- `zxc pkg resolve` — 按版本范围解析索引中的目标包版本

作用域包在 `pkg.yaml` 中使用 `~scope/pkg` 命名（用于 `name`、`dependencies` 以及 `workspace:~scope/pkg@^1.0.0` 等 `workspace:` 依赖声明）；`@` 专用于路径前缀。你也可以在 `pkg.yaml` 中通过 `prefixes` 定义包级路径别名（例如 `"@ops": shared/ops`），使模块能够以 `@ops/<subpath>` 导入。

### 内置帮助与路径解析

可在任意命令层级附加 `--help` 或 `-h`（例如 `zxc --help`、`zxc build --help`、`zxc pkg --help`、`zxc pkg init --help`）查看完整选项与约束规则。

相对导入（`./`、`../`、`../../`）和数字回退路径（`..N/`）以导入方文件为起点且位于所属包根目录内；祖先目录锚点（`^<dir>/`）、包根路径（`@/`）和前缀别名（`@<prefix>/`）相对于所属包根目录解析（无项目配置时相对于 CLI 工作目录），而作用域外部包使用 `~scope/pkg`。应从明确的项目根目录运行命令，确保同一导入在本地和自动化环境中含义一致。

继续阅读[诊断信息](/docs/troubleshooting)或 [Zig 宿主集成](/docs/host-integration)。
