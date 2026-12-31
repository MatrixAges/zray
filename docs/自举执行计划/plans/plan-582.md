# Plan 582: `BT-2` AI 友好代码图谱查询（`zxc map`/`show`）与编译器自观测 CLI（`--self-profile` / `zxc profile --static`）

> 模式：`--diagnosis-gate`（纯工具链 CLI 新命令与观测能力，核心分析/扫描/JSON 格式化全量用纯 ZX/RX 实现，Zig 仅保留薄分发与阶段计时；零新语法、免重编 `stage0`，生产 `.zig` 零删行且单文件增量 `<= 50`）  
> 基线：`1ba588a68`，pinned `stage0`：`.zig-cache/verification-tmp/w579-stage3/bin/zxc-bootstrap`（`14.28 MB`，SHA-256 `cba6d75ad3890a70b7101494a081cb4f1aa40aa046dc9f4252970e3c9ee1fd44`）  
> 方案依据：[docs/blood_as_teacher.md](../../blood_as_teacher.md) §4（`BT-2`）。

## 共享辅助与唯一归属清单（`AR-31`）

| 归属目录 / 文件集合                                                                                                                                                                            | 唯一归属轨道                                            | 职责边界                                                                                                                                                                                                                                                                                                          |
| :--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :------------------------------------------------------ | :---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `packages/cli/src/arguments`                                                                                                                                                                   | **Track 582A (`BT-2` 命令树与选项解析)**                | 在 `std:cli` 命令树注册 `zxc map` (`17`)、`zxc show` (`18`)、`zxc profile` (`19`)，为 `check`/`build` 新增 `--self-profile`/`--self-profile-json`，并在 `entry/` 与 `options.zx` 暴露结构化请求与选项                                                                                                             |
| `packages/cli/src/cli/inspect`, `packages/cli/src/cli/profile`, `packages/cli/src/cli/facade/cli_exports.zx`, `packages/cli/build/pkg.yaml`, `packages/cli/build/source.zig`                   | **Track 582B (`BT-2` 纯 ZX/RX 图谱扫描与静态剖析引擎)** | 以纯 ZX/RX 实现 `inspect/{map,show}.rx`（规范路径、签名、`std:*` effect 行、`<State>` 边界、直接依赖、反查调用方行列号与 `--json`）及 `profile/{static_scan,format_self_profile}.zx`（统计 `fromSlice(..., 0)` / `duplicate` / 循环堆分配 / 越界检查、`--compare` 基线回退判定与 `--self-profile[-json]` 格式化） |
| `packages/cli/src/main.zig`, `packages/cli/src/cli/profile_cmd.zig`, `packages/cli/src/cli/compilation/state.zig`, `packages/cli/src/cli/loop_copy.zig`, `packages/cli/src/cli/rx/compile.zig` | **Track 582C (`BT-2` 薄 Zig 入口分发与阶段计时)**       | 在 `main.zig` 分发 `.Map`/`.Show`/`.Profile`，在 `profile_cmd.zig`（`<= 48` 行）桥接 `profile --static` 生成 Zig 与 RSS 采样，并在 `loop_copy.zig`/`compilation/state.zig`/`rx/compile.zig` 记录 `--self-profile[-json]` 各阶段墙钟耗时与峰值 RSS                                                                 |
| `packages/cli/README.md`, `packages/website/content/docs/{en,zh,ja,ko}/cli.md`, `packages/test/build/semantic_lint.zig`, `packages/test/tests/semantic_lint/inspect_profile_test.ts`           | **Track 582D (`BT-2` 文档同步与 E2E 快照测试)**         | 在 5 份 CLI 文档同步登记 `zxc map` / `zxc show` / `zxc profile`（对齐 `cli_help_test.ts`），新增 `inspect_profile_test.ts` 端到端覆盖 `map`、`show --callers`、`check                                                                                                                                             | build --self-profile[-json]`与`profile --static --compare` |

## 严格互斥并发轨道与待办清单

### Track 582A (`BT-2`)：`"std:cli"` 命令树、选项与入口分发

- **OWNS**: `packages/cli/src/arguments`
- [x] 注册 `cmd_map` (17)、`cmd_show` (18)、`cmd_profile` (19) 及 `check`/`build` 的 `--self-profile`/`--self-profile-json`，更新 `entry/{model,const,classify,map,show,profile}.zx` 与 `options.zx`

### Track 582B (`BT-2`)：纯 ZX/RX 代码图谱与静态剖析核心

- **OWNS**: `packages/cli/src/cli/inspect`, `packages/cli/src/cli/profile`, `packages/cli/src/cli/facade/cli_exports.zx`, `packages/cli/build/pkg.yaml`, `packages/cli/build/source.zig`
- [x] 实现 `./inspect_map` (`inspect/map.rx`) 与 `./inspect_show` (`inspect/show.rx`)：递归枚举 `.zx`/`.rx`/`.gateway.rx`/`.state.zx`/`.listener.zx`，提取 `Input`/`Output` 签名、`std:*` effect 行、`<State>` 边界、直接依赖与 `--callers` 精确行列号，支持文本与 `--json`
- [x] 实现 `analyze_static_zig` 与 `format_self_profile` 并接入 `cli_exports.zx`、`build/pkg.yaml` 与 `build/source.zig`

### Track 582C (`BT-2`)：薄 Zig 分发与阶段计时

- **OWNS**: `packages/cli/src/main.zig`, `packages/cli/src/cli/profile_cmd.zig`, `packages/cli/src/cli/compilation/state.zig`, `packages/cli/src/cli/loop_copy.zig`, `packages/cli/src/cli/rx/compile.zig`
- [x] 接入 `.Map`/`.Show`/`.Profile` 分发、`profile_cmd.zig`（`<= 48` 行）与 `check`/`build`（含 RX 与 ZX）`--self-profile[-json]` 各阶段计时、缓存命中与峰值 RSS 输出

### Track 582D (`BT-2`)：CLI 五语文档与 E2E 快照单测

- **OWNS**: `packages/cli/README.md`, `packages/website/content/docs/en/cli.md`, `packages/website/content/docs/zh/cli.md`, `packages/website/content/docs/ja/cli.md`, `packages/website/content/docs/ko/cli.md`, `packages/test/build/semantic_lint.zig`, `packages/test/tests/semantic_lint/inspect_profile_test.ts`
- [x] 同步 5 份 CLI 文档（确保 `cli_help_test.ts` 全绿）并补齐 `inspect_profile_test.ts` 端到端测试

## 主控串行验收清单（`BT-2`）

- [x] 编译 `packages/cli` (`ReleaseSafe`, `-Dstage0=w579-stage3`)，运行 `packages/cli` 单测、`test-semantic-lint`（含 `cli_help_test.ts` 与 `inspect_profile_test.ts`）、`doc_examples_drift_test.ts`、`pnpm run test:rules`、`pnpm run format:check`、`check_repo_rules.py` 与 `audit_wave.py --base HEAD --diagnosis-gate --check-serve` 全绿，勾选 `[x] BT-2` 并提交推送
