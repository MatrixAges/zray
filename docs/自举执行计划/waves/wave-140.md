# Wave 140 自举收口（Tier 1 · 已验收）

| IDEA          | 本波验收                                                                                                                           |
| ------------- | ---------------------------------------------------------------------------------------------------------------------------------- |
| Intent · 目标 | 完成 Compiler、Genz 与 CLI 两批迁移的集成，修复 Genz 语义编译错误，验证正式构建、seed 路径与受影响回归。                           |
| Data · 证据   | Git 基线 `74052ddc3`、Wave 138 Stage 2、绑定版 `main.json` 和 `execution.json`、单入口隔离结果、构建日志、Stage 1 哈希及波次审计。 |
| Edges · 边界  | 保留 ZX 借用、编译期布局和 RX 显式 Store 授权。生产 Zig、有效 RX/ZX、物理删除、单文件增量、seed 和保护目录均按波次门禁检查。       |
| Answer · 验收 | 逐文件静态检查、波次审计、Stage 1 与 30 秒主清单冒烟、空 Stage 0、Compiler/Pkgs/CLI 及四个 Store/包清单目标全部通过。              |

## 集成与改进

- **Compiler**。四个生成入口 `artifact_node_mapping`、`native_program_header`、`native_syntax_tables`、`ownership_native` 登记进 `main`。接入产物重映射、原生语法表、所有权校验、类型登记与复用、输出树扫描与渲染、验证表达式缓存和初始化器发布。
- **Genz**。接入循环布局与投影、状态与 AST span 发布、函数错误推断、原生签名和唯一性重放。单入口语义探针确认 span 错误出在同一个返回字段混用了裸切片和带所有权的数组表示。恢复 span 记录的单表达式返回，保留借用路径与原有拼接语义。
- **CLI**。接入源码缓存、原生引用扫描、Gateway 编排、工作区清单和安装回执，减少 6 个业务宿主函数声明。
- **单入口隔离**。首次全量生成失败后，从绑定清单分别切出 `main` 343 项和 `execution` 147 项。初次探测 `main` 341 通过、2 失败，`execution` 145 通过、2 失败。保留索引语法读字段时省略原生节点引用的契约。旧历史记录继续使用字节前缀接口，新的列式初始化器前缀计算归入自身的发布流程。修复后的完整清单分别生成 343 和 147 个入口。
- **Zig ABI**。静态布局保存不可变描述符。函数前缀校验按静态偏移、种类、宽度和掩码借用列，消除指针列表到值列表的表示冲突。验证与发布调用使用生成值入口的实际输入类型。布尔验证的 `reject.zx` 显式分支处理可空失败并构造拒绝效果，保留为一项校验职责。

- **生成 Zig 的声明顺序**。首次 Stage 1 冒烟与 seed 构建通过，Compiler、Pkgs、CLI 与 Store/包清单构建在生成代码中发现列表操作数未声明。更新流程恢复收集此前的目标、索引和值的求值语句，再合并写入 span，由 RX 发布完整代码块。
- **CLI 宿主 ABI**。Gateway 错误标签由 Zig 的编译期分支选择，引用角色按生成枚举的整数宽度传递，验证器通过只读指针借用类型表，Gateway 索引列和可写性列以只读描述符传递。

## 接入与验证流程

```mermaid
flowchart LR
    Compiler["Compiler 与 Genz RX/ZX"] --> Manifests["Compiler main 与 execution 清单"]
    CLI["CLI RX/ZX"] --> CLIManifest["CLI 源清单"]
    Manifests --> Generator["自举生成器"]
    CLIManifest --> Generator
    Generator --> Generated["生成的 Zig 模块"]
```

```mermaid
flowchart LR
    Fixed["Wave 138 Stage 2"] --> Stage1["Wave 140 Stage 1"]
    Stage1 --> Smoke["30 秒主清单冒烟"]
    Smoke --> Regressions["Compiler、Pkgs、CLI、Store 和包清单回归"]
    Seed["空 Stage 0"] --> SeedBuild["Compiler seed 构建"]
```

## 静态与治理审计

`git diff --check` 和 `git diff --cached --check` 通过。Zig AST `96/96`，RX/ZX 格式 `450/450`，lint `450/450`。受保护目录无改动。

运行 `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve`。

```text
AUDIT=PASS POW=PASS GATE=wave BASE=HEAD FILES_ZIG=111
PROD_ZIG: +2497 -4301 NET=-1804 RATIO=0.5806 DEL_FILES=15
MAX_SINGLE: +50 (packages/cli/src/cli/watch/observation/read.zig) CAP<=50 | SEED_NET: +0
EFF_RX_ZX: +2551 (eff +4540/-1989, raw +6722/-3387 net +3335, new_files=86, unref=0, micro_wrap=0)
GOV: ptrCast=-16(+20/-36) bad_mem=0 zig_imp=0 std_opaque=0 op_switch_warn=2 prot_empty=True diff_check=ok serve_procs=0
DELETED_PROD_ZIG(15): packages/cli/src/cli/abi/input.zig, packages/cli/src/cli/native_sources/references/ast.zig, packages/cli/src/cli/rx/gateway/analyze.zig, packages/cli/src/cli/rx/references/events.zig, packages/cli/src/cli/sources/text.zig, packages/cli/src/package/manifest/model.zig, packages/compiler/src/rx/analysis/inference/known.zig, packages/compiler/src/zx/modules/artifact/nodes/remap.zig
DELETED_RX(11): packages/compiler/src/backends/zig/partition/emission/operation.store.rx, packages/compiler/src/zx/modules/artifact/dependencies/materialize.rx, packages/compiler/src/zx/modules/artifact/dependencies/next.rx, packages/compiler/src/zx/modules/artifact/dependencies/rows.store.rx, packages/compiler/src/zx/modules/artifact/surface/binding_rows.store.rx, packages/compiler/src/zx/modules/artifact/surface/next_binding.rx, packages/compiler/src/zx/modules/compiled/loading/interface/next_member.rx, packages/compiler/src/zx/modules/compiled/loading/interface/next_type.rx
TOP_ZIG_GAIN: packages/cli/src/cli/watch/observation/read.zig(+50), packages/compiler/src/zx/modules/compiled/initializer_registry.zig(+50), packages/compiler/src/zx/modules/link/source.zig(+50), packages/cli/src/cli/sources.zig(+49), packages/compiler/src/zx/modules/native.zig(+49)
TOP_ZIG_CUT : packages/compiler/src/zx/modules/link/source/surface/host.zig(-259), packages/compiler/src/zx/modules/semantic_cache/host/native.zig(-157), packages/cli/src/package/store.zig(-138), packages/compiler/src/backends/zig/output.zig(-124), packages/cli/src/cli/rx/gateway/analyze.zig(-121)
```

生产 Zig 净删 **1804** 行，保留生产 Zig 单文件最大净增 **50** 行，seed Zig 净变 **+0** 行。两条 `op_switch_warn` 均来自 parser 将生成的类型行或绑定模式行映射到 Zig AST 联合类型。

物理删除的生产 Zig 文件

- `packages/cli/src/cli/abi/input.zig`
- `packages/cli/src/cli/native_sources/references/ast.zig`
- `packages/cli/src/cli/rx/gateway/analyze.zig`
- `packages/cli/src/cli/rx/references/events.zig`
- `packages/cli/src/cli/sources/text.zig`
- `packages/cli/src/package/manifest/model.zig`
- `packages/compiler/src/rx/analysis/inference/known.zig`
- `packages/compiler/src/zx/modules/artifact/nodes/remap.zig`
- `packages/compiler/src/zx/modules/link/source/surface/host.zig`
- `packages/compiler/src/zx/modules/semantic_cache/host/native.zig`
- `packages/genz/src/zx/collections/branch.zig`
- `packages/genz/src/zx/error_effects.zig`
- `packages/genz/src/zx/external.zig`
- `packages/genz/src/zx/iteration_layout.zig`
- `packages/genz/src/zx/iteration_value/result.zig`

| 治理指标                                         |               基线 |               本波 | 本波分布                                    |
| ------------------------------------------------ | -----------------: | -----------------: | ------------------------------------------- |
| `mutable_opaque` 类型声明                        |                  2 |                  2 | Genz 2                                      |
| `opaque` 类型声明                                |                  1 |                  1 | Core 1（`AtomicRows`）                      |
| 原子读调用                                       |                  8 |                  8 | Genz 8                                      |
| 业务 `.d.zx` 函数声明                            |                 61 |                 55 | CLI 13、Compiler 0、Genz 6、Core 36、Pkgs 0 |
| `.d.zx` 函数声明（含 Std）                       |                251 |                245 | Std 190                                     |
| RX `fn="host.*"`                                 |                  0 |                  0 | 各包均为 0                                  |
| `.store.rx`（非 CLI）                            |         131（102） |          129（99） | CLI 30、Compiler 67、Genz 31、Pkgs 1        |
| `void` ZX（授权 setter / 纯校验 / 越界）         | 163（162 / 1 / 0） | 162（161 / 1 / 0） | CLI 38、Compiler 66、Genz 57、Pkgs 1        |
| 内存写、列写、Arena、RX `memory.*`、`zig:*` 导入 |                  0 |                  0 | 各项均为 0                                  |
| Std 非透明句柄、原子并发接口，生产 `U32Buffer`   |                  0 |                  0 | 各项均为 0                                  |

## 增量回归（Tier 1）

| 项目                                             | 实测                                                                                                                        |
| ------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------- |
| Stage 1（Wave 138 Stage 2，ReleaseSmall 四分区） | `29/29 steps succeeded`。SHA-256 `34475b6c5d3a487dd9ada236414eda7745be335de19c40c854e1dadfaacfdb59`                         |
| Stage 1 主清单冒烟                               | 退出码 `0`，`6.56s`，`343` 个入口，`4929` 个输出文件                                                                        |
| Compiler 测试                                    | `33/33 steps succeeded; 20/20 tests passed`。完整运行 `372/372`，最后复验重跑 `20/20` 项集成测试，其他套件命中缓存。        |
| Compiler 空 Stage 0                              | `41/41 steps succeeded`                                                                                                     |
| Pkgs 构建                                        | `7/7 steps succeeded`                                                                                                       |
| CLI 测试                                         | `104/104 steps succeeded; 34/34 tests passed`                                                                               |
| Store loop、memory state、reclamation 与包清单   | `107/107 steps succeeded`，四个目标全通过。包图 `1534/1534`、导入 `30/30`、初始化 `27/27`、清单 `399/399`、工作区 `31/31`。 |

首轮回归 Compiler 为 `21/33`、Pkgs 为 `4/7`、CLI 为 `61/104`、Store 与包清单为 `61/107`，均因生成 Zig 中缺少操作数声明失败。补齐 span 后 Compiler、Pkgs 和 seed 构建通过，CLI 为 `73/104`（已运行测试 `4/4`）、Store 与包清单为 `98/107`，均卡在同一个 CLI 宿主编译步骤。枚举与类型表修复后，复验进一步定位到 Gateway 两个列描述符的只读类型。上表记录修复后的结果。

### 验证命令

在 Darwin arm64、Zig 0.17.1 上执行以下命令。逐文件静态检查包含 Git 已跟踪改动和未跟踪源码，跳过物理删除的文件，RX/ZX 另排除 `docs/`。

```sh
export ZXC_RESIDENT_GENERATOR=0
REPO_ROOT="$(pwd)"
SCRATCH="$REPO_ROOT/.zig-cache/verification-tmp/wave140"
STAGE0="$REPO_ROOT/.zig-cache/verification-tmp/wave138/stage2/bin/zxc-bootstrap"
STAGE1="$SCRATCH/stage1/bin/zxc-bootstrap"
export TMPDIR="$SCRATCH"
MANIFESTS="$REPO_ROOT/packages/compiler/.zig-cache/o/d242dd504af98f36434efb5e1ff5bdba/manifests"

zig ast-check "$f"
packages/cli/zig-out/bin/zxc fmt "$f" --write
packages/cli/zig-out/bin/zxc fmt "$f" --check
packages/cli/zig-out/bin/zxc lint "$f"
git diff --check
git diff --cached --check

(cd packages/compiler && timeout 30s "$STAGE0" --manifest "$MANIFESTS/main.json" "$SCRATCH/fixed-main" "$PWD/.zig-cache/bootstrap-functions")
(cd packages/compiler && timeout 30s "$STAGE0" --manifest "$MANIFESTS/execution.json" "$SCRATCH/fixed-execution" "$PWD/.zig-cache/bootstrap-functions")

(cd packages/compiler && timeout 300s zig build bootstrap-stage -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0="$STAGE0" --prefix "$SCRATCH/stage1" --summary all -freference-trace=15)
shasum -a 256 "$STAGE1"
(cd packages/compiler && /usr/bin/time -p timeout 30s "$STAGE1" --manifest "$MANIFESTS/main.json" "$SCRATCH/smoke-main" "$SCRATCH/smoke-functions")

(cd packages/compiler && timeout 900s zig build test -Doptimize=ReleaseSafe -Dgenerated-partitions=4 -Dstage0="$STAGE1" --summary all)
(cd packages/compiler && timeout 900s zig build -Doptimize=ReleaseSafe -Dstage0= --summary all)
(cd packages/pkgs && timeout 900s zig build -Doptimize=ReleaseSafe -Dgenerated-partitions=4 -Dstage0="$STAGE1" --summary all)
(cd packages/cli && timeout 900s zig build test -Doptimize=ReleaseSafe -Dgenerated-partitions=4 -Dstage0="$STAGE1" --summary all -freference-trace=15)
(cd packages/test && timeout 900s zig build test-rx-store-loop test-rx-memory-state test-store-reclamation test-package-manifest -Doptimize=ReleaseSafe -Dstage0="$STAGE1" --summary all -freference-trace=15)
```

单入口隔离使用 `timeout 300s python3 /tmp/w140_isolate.py "$MANIFESTS/main.json" "$MANIFESTS/execution.json"`。脚本保留原清单的根目录与接口，将 `entries` 缩为一项，并在 `packages/compiler` 用固定引导器逐项执行 `zxc-bootstrap --manifest`，每项限时 30 秒。修复后用固定引导器直接复验 `main.json` 和 `execution.json`。

按 Tier 1 范围执行，Stage 2/3、八清单三阶段对照、三轮冷基准、根构建、CLI ReleaseSmall 和全量 `test-verification` 跳过。

## 产物与交接

Stage 1 SHA-256 已在清理前复核。已删除 `.zig-cache/verification-tmp/wave140`、本波模块探针目录和 `/tmp/w140_genz_probe`，确认 `/tmp/w140_*_probe*` 无残留、`serve_procs=0`。Codex 执行日志仍在 `/tmp/codex-executor-runs`。

固定引导器 `.zig-cache/verification-tmp/wave138/stage2/bin/zxc-bootstrap` 继续登记于 `.zig-cache/.cleanup-keep`，SHA-256 为 `011601163d11fec70e4319cbe2761e1e92228dde2fbafad3f31e40f79d7c32ec`。波次改动留在当前工作区供汇总。
