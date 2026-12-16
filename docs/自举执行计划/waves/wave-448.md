# Wave 448: CLI-brocli B1 源码型 `std:*` 加载器、纯 ZX `std:cli` 与 `stage0` 晋升

**结论**：完成 `[x] B1`：打通 `packages/std/modules.json` 源码型 `std:*` 模块（`kind="source"`）的编译器/缓存/RX 全链路加载与按需嵌入，零手写 Zig 业务与零 `.d.zx` 在 `packages/std/src/cli/` 实现 Brocli 风格 `std:cli`（41 个纯 ZX 模块，最大单文件 308 行），补齐 ZX 源码/库编码与 RX 集成测试，完成三阶段按位不动点自编译晋升 `w448-stage3`，并补齐 `calc.zx` 与全冷 `boot_cold` 端到端实测。

- **Smoke**: `bin=12.82 MB`, `wall=9.73s`, `max_rss=332MB`
- **Boot**: `boot_cold=113.58s / 1134.4 MiB`（`w448-stage3`, `13,439,984 B`, SHA-256 `134a1b0b2897b3c0eaef568c317b851ba0cb6f23978b7be8fee4b4bc1fedf5cf`, `stage2 == stage3` 按位不动点）
- **Calc**: `cold=4.39s / 314.1 MiB`, `b1=0.76s / 173.9 MiB`, `warm=0.73s / 173.2 MiB`, `hot=10.0ms / 13.3 MiB`, `calc_bin=184,584 B`（stdout `42`）
- **Verify**: `Tier 2 PASS`（`stage2 == stage3`, `test-standard-cli` `source`/`library` + `rx_main.rx` 全通, `packages/compiler` `test-rx` PASS, `test:rules 45/45`, `REPO_RULES=PASS`, `AUDIT=PASS` `GATE=diagnosis` `unref=0`）

## 核心改动

- **源码型标准库加载基础设施（`packages/std/modules.json`、`packages/compiler/build/standard.zig`、`compiler/src/{zx/modules/standard_sources.zig,rx/}`、`packages/cli/build/cache_identity.zig`）**：`standard.zig` 按序遍历 `src/cli` 经 `host-metadata --catalog` 生成 `standard_source_catalog`；`standard_sources.augment` 幂等注入源码与受作用域包裹的 `std:cli` 包入口，串联 `zx/modules/project`、`load/target.rx`、`target/host.zig`、`rx/analysis/project.zig`、`source_graph` 与 `rx/schema/attribute/reference.zx`。
- **纯 ZX `std:cli` 标准库（`packages/std/src/cli/{model,schema,parse,help,index.zx}`）**：以扁平 `CliSpec`/`CommandSpec[]` 迭代游标与无递归 `loop` 实现多级子命令与别名路由、`root_executable` 回退、全选项类型（`Flag`/`String`/`Int`/`Float`/`StringList`/`Enum`/`Positional`）、短标志捆绑、POSIX `--`/`--no-*`、`OptionRule` 四类约束、Brocli 不变量校验及 `formatHelp`/`formatUsage`/`formatError`/`commandsInfo`。
- **测试、规范响应与基线晋升（`packages/test/build/standard_cli.zig`、`packages/test/tests/standard/cli/`、`AGENTS.md`、`docs/behavior_health_diagnosis.md`）**：覆盖源码/库编解码往返、RX `<Type from="std:cli" />` 与全量功能断言，晋升 `w448-stage3` 并清理旧基线。
- **Diff**：编译器/构建层净增 `+262L` 宿主加载代码，新增 41 个纯 ZX 标准库模块、完整端到端测试与文档/监控更新，零工作区残留。
