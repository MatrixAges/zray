# Wave 141 自举收口（Tier 1 · 已验收）

| IDEA          | 本波验收                                                                                                                                               |
| ------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Intent · 目标 | 集成 Compiler、Genz 与 CLI 的 RX/ZX 迁移，确认生成入口、源码清单与调用方一致。                                                                         |
| Data · 证据   | Git 基线 `a0d044e4d`、Wave 138 Stage 2、绑定后的 Compiler 清单、单入口探针、构建与回归日志、逐文件静态检查和波次审计。                                 |
| Edges · 边界  | 固定引导器按原路径保留。验证范围为 Tier 1，包含空 Stage 0 及 CLI 安装复验。按波次门禁检查生产 Zig、有效 RX/ZX、物理删除、单文件增量、seed 与保护目录。 |
| Answer · 验收 | Stage 1 能在 30 秒内生成主清单，Compiler、Pkgs、CLI 构建与测试通过，静态检查和波次门禁通过。                                                           |

## 集成与改进

- **Compiler 项目与模块**。由 RX/ZX 完成项目签名、产物声明与初始化器的发布，批量发布解析缓存及混合 RX 调用目标。项目加载的缓存计划、执行指标与导入请求通过显式 Store 交付。XML 格式化和 RX 表达式 span 重定位接入生成入口。
- **Compiler 输入、验证与后端**。输入快照摘要与封装接入 ZX/RX。运行期验证和 Zig 输出发布流程减少 Zig 侧阶段调度，硬件输出在 ZX 中解析目标值。验证前缀在 ZX 中比较借用的列。
- **Genz**。唯一性访问统一处理缓存命中、提前计算与计划复用，重放和轮次调度采用 RX 流程。调用参数、聚合操作数、状态列表与转换的生成职责进入 RX/ZX。
- **CLI**。在 RX 中批量读取项目接口、维护作用域、收集源码引用并编排模板展开与包安装。清单已有 `read_interfaces.rx` 的调用路径，源码树配置包含新增的包映射与列视图依赖。
- **构建入口**。`main` 增加 `project_finish_signature`、`initializer_registry_merge`、`xml_format_text`、`rx_relocate_expression_spans`、`input_snapshot_digest`、`input_snapshot_seal`、`uniqueness_visit_reuse`。`execution` 增加 `parse_cache_drain`，将 `rx_mixed_callees` 切换至 `collect.rx`。`parser.zig` 的 `zx/modules`、`rx/analysis/project/mixed`、`verification` 子树覆盖新增和变更的 Store 文件。
- **入口退役**。核对 Compiler、Genz、CLI 与测试调用方后删除 15 项登记。`main` 退役 `input_snapshot_fits`、`state_bindings`、`fresh_name_suffix`、`invocation_call`、`invocation_builtin`、`field_access`、`dereference_access`、`function_reference_name`。`growth` 退役 `function_adapter_eligible`。`execution` 退役 `bootstrap_output_worker`、`conversion_emit`、`function_reference`、`operand_binding`、`public_entry_forward`、`result_block`、`state_element_type`。
- **生成 ABI 对齐**。Windows 路径接口由其实际调用所在的 `execution` 清单提供。源码表面发布改用双参数生成入口，表达式发布与混合导入借用生成 ABI 的列描述符。后端缓存读取与 Genz 复用调用按各自返回类型绑定可空结果。
- **单入口排查**。去掉解析缓存循环的初始化调用后，`parse_cache_drain` 单入口仍报 `type_mismatch`。将游标计算放在同一份类型定义文件里，保留 RX 中显式的初始化步骤。复验覆盖单入口和 141 项完整执行清单。
- **Stage 1 源码链接**。`loop_postfix`、`parse_cache_probe`、`source_link_tail` 与 `project_finish_signature` 的单入口探针均在共享源码链接处失败。生成 Zig 显示前缀比较会分配临时列描述符。源码链接接入按次释放的临时分配器，ZX 在结构校验后复用共享列，继续逐列检查来自不同存储的前缀。
- **Genz 元组解构**。CLI 安装流程的 nonce 暴露出生成器把普通元组的字节切片登记为带存储信息的值。局部变量登记改为检查源元组的表示，生成代码在消费处借用原始切片并补齐值描述符。

## 接入与验证流程

```mermaid
flowchart LR
    Project["Compiler 项目、输入与验证"] --> Main["Compiler main"]
    Project --> Execution["Compiler execution"]
    Genz["Genz 降级与唯一性分析"] --> Main
    Genz --> Execution
    CLI["CLI 源码工作流"] --> Source["CLI 源清单"]
    Main --> Zig["生成的 Zig 模块"]
    Execution --> Zig
    Source --> Zig
```

```mermaid
flowchart LR
    Stage0["Wave 138 Stage 2"] --> Stage1["Wave 141 Stage 1"]
    Stage1 --> Smoke["主清单与生成 Zig 语法抽检"]
    Smoke --> Regression["Compiler、Pkgs 与 CLI 回归"]
    Seed["空 Stage 0"] --> SeedBuild["Compiler seed 构建"]
```

## 静态与治理审计

`git diff --check` 与 `git diff --cached --check` 均通过。Zig AST `91/91`，RX/ZX 格式 `354/354`，lint `354/354`。受保护目录无改动。

运行 `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve`。

```text
AUDIT=PASS POW=PASS GATE=wave BASE=HEAD FILES_ZIG=95
PROD_ZIG: +2026 -3553 NET=-1527 RATIO=0.5702 DEL_FILES=4
MAX_SINGLE: +50 (packages/compiler/src/zx/modules/artifact.zig) CAP<=50 | SEED_NET: +0
EFF_RX_ZX: +1846 (eff +3162/-1316, raw +4768/-2474 net +2294, new_files=78, unref=0, micro_wrap=0)
GOV: ptrCast=-53(+30/-83) bad_mem=0 zig_imp=0 std_opaque=0 op_switch_warn=3 prot_empty=True diff_check=ok serve_procs=0
DELETED_PROD_ZIG(4): packages/compiler/src/zx/ir/compare/initializer.zig, packages/compiler/src/zx/modules/artifact/prepared/run.zig, packages/compiler/src/zx/modules/compiled/initializer_registry.zig, packages/compiler/src/zx/modules/project/execution/signatures/module.zig
DELETED_RX(8): packages/cli/src/cli/project/scopes/publication.store.rx, packages/compiler/src/zx/modules/artifact/surface/export_rows.store.rx, packages/compiler/src/zx/modules/artifact/surface/next_export.rx, packages/compiler/src/zx/modules/artifact/surface/own.rx, packages/compiler/src/zx/modules/artifact/surface/own_constants.rx, packages/compiler/src/zx/modules/artifact/surface/own_exports.rx, packages/compiler/src/zx/modules/link/initializer/publish.rx, packages/compiler/src/zx/modules/link/source/declarations/publish.rx
TOP_ZIG_GAIN: packages/compiler/src/zx/modules/artifact.zig(+50), packages/compiler/src/zx/modules/source_signature.zig(+50), packages/compiler/src/zx/modules/module_record.zig(+48), packages/compiler/src/zx/modules/compiled.zig(+46), packages/genz/src/zx/module/execution/frame.zig(+28)
TOP_ZIG_CUT : packages/compiler/src/zx/modules/artifact/prepared/run.zig(-216), packages/compiler/src/zx/modules/project/execution/signatures/module.zig(-179), packages/genz/src/zx/uniqueness/program/visits.zig(-178), packages/compiler/src/zx/modules/compiled/initializer_registry.zig(-166), packages/genz/src/zx/uniqueness/trace.zig(-120)
```

生产 Zig 净删 **1527** 行，保留 Zig 单文件最大净增 **50** 行，seed Zig 净变 **+0** 行。三处 `op_switch_warn` 对应 Zig 输出文件生成或复用、项目导入宿主请求分派、唯一性重放访问类型选择。

物理删除的生产 Zig 文件

- `packages/compiler/src/zx/ir/compare/initializer.zig`
- `packages/compiler/src/zx/modules/artifact/prepared/run.zig`
- `packages/compiler/src/zx/modules/compiled/initializer_registry.zig`
- `packages/compiler/src/zx/modules/project/execution/signatures/module.zig`

库存以 `HEAD` 和当前工作树中的 `packages/` 文件为准，计入未跟踪源码，排除已物理删除及忽略的文件。业务声明采用与 Wave 140 一致的口径，统计 CLI、Compiler、Genz、Core、Pkgs 中排除 `tests/` 的 `.d.zx` `export declare function`，并单列 Std 和测试夹具。

| 治理指标                                              |               基线 |               本波 | 本波分布                                                           |
| ----------------------------------------------------- | -----------------: | -----------------: | ------------------------------------------------------------------ |
| `mutable_opaque` 类型声明                             |                  2 |                  2 | Genz 2                                                             |
| `opaque` 生产类型声明                                 |                  1 |                  1 | Core 1（`AtomicRows`）                                             |
| 原子读调用                                            |                  8 |                  8 | Genz 8                                                             |
| 业务 `.d.zx` 文件 / 函数声明                          |            60 / 55 |            58 / 54 | CLI 20 / 12、Compiler 6 / 0、Genz 22 / 6、Core 10 / 36、Pkgs 0 / 0 |
| `.d.zx` 文件 / 函数声明（含 Std）                     |           83 / 245 |           81 / 244 | Std 23 / 190                                                       |
| `.d.zx` 文件 / 函数声明（全 `packages/`）             |          125 / 346 |          123 / 345 | 另计测试夹具 42 / 101                                              |
| RX `fn="host.*"`                                      |                  0 |                  0 | 各包均为 0                                                         |
| `.store.rx`（非 CLI）                                 |          129（99） |         131（102） | CLI 29、Compiler 70、Genz 31、Pkgs 1                               |
| `void` ZX（授权 setter / 纯校验 / 越界）              | 162（161 / 1 / 0） | 166（165 / 1 / 0） | CLI 37、Compiler 72、Genz 56、Pkgs 1                               |
| 内存写、列写、手动 Arena、RX `memory.*`、`zig:*` 导入 |                  0 |                  0 | 各项均为 0                                                         |
| Std 非透明句柄与原子并发接口、生产 `U32Buffer`        |                  0 |                  0 | 各项均为 0                                                         |

## 增量回归（Tier 1）

在 Darwin arm64、Zig 0.17.1 上运行。Stage 1 的 `install` 和 `bootstrap-stage` 分别安装 Compiler 库及引导器。套件采用 Wave 140 的 `ReleaseSafe` 配置，共用四分区参数和包级缓存。

| 项目                                             | 实测                                                                                                |
| ------------------------------------------------ | --------------------------------------------------------------------------------------------------- |
| Stage 1（Wave 138 Stage 2，ReleaseSmall 四分区） | `32/32 steps succeeded`，SHA-256 `522300acfd048af4f52a3c556ea533bc42c8e509bf3fc9e50a221063f65e0224` |
| Stage 1 主清单冒烟                               | 退出码 `0`，`4.83s`，342 个入口，4927 个文件，其中 4925 个 Zig 文件，语法抽检 `9/9`                 |
| Compiler 测试（Wave 138 Stage 2）                | `33/33 steps succeeded; 372/372 tests passed`                                                       |
| Compiler 空 Stage 0                              | `43/43 steps succeeded`                                                                             |
| Pkgs 构建                                        | `21/21 steps succeeded`                                                                             |
| CLI 测试（本波 Stage 1）                         | `104/104 steps succeeded; 34/34 tests passed`                                                       |
| CLI 安装复验（本波 Stage 1）                     | `75/75 steps succeeded`，刷新 `packages/cli/zig-out/bin/zxc`                                        |

```sh
export ZXC_RESIDENT_GENERATOR=0
REPO_ROOT="$(pwd)"
SCRATCH="$REPO_ROOT/.zig-cache/verification-tmp/wave141"
STAGE0="$REPO_ROOT/.zig-cache/verification-tmp/wave138/stage2/bin/zxc-bootstrap"
STAGE1="$SCRATCH/stage1/bin/zxc-bootstrap"
MANIFESTS="$REPO_ROOT/packages/compiler/.zig-cache/o/7762a86ed684f449b4179b3cd780cf19/manifests"
SMOKE=/tmp/w141_stage1_smoke
export TMPDIR="$SCRATCH"

(cd packages/compiler && timeout 30s "$STAGE0" --manifest /tmp/w141_iso_drain/manifest.json /tmp/w141_iso_drain/out "$PWD/.zig-cache/bootstrap-functions")
(cd packages/compiler && timeout 30s "$STAGE0" --manifest "$MANIFESTS/execution.json" "$SCRATCH/verify-execution" "$PWD/.zig-cache/bootstrap-functions")
(cd packages/compiler && timeout 300s zig build install bootstrap-stage --prefix "$SCRATCH/stage1" -Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0="$STAGE0" --summary all -freference-trace=18)
(cd packages/compiler && /usr/bin/time -p timeout 30s "$STAGE1" --manifest "$MANIFESTS/main.json" "$SMOKE/out" "$SMOKE/functions")

(cd packages/compiler && timeout 900s zig build test -Doptimize=ReleaseSafe -Dgenerated-partitions=4 -Dstage0="$STAGE0" --summary all -freference-trace=18)
(cd packages/compiler && timeout 900s zig build -Doptimize=ReleaseSafe -Dgenerated-partitions=4 -Dstage0= --summary all -freference-trace=18)
(cd packages/pkgs && timeout 900s zig build -Doptimize=ReleaseSafe -Dgenerated-partitions=4 --summary all -freference-trace=18)
(cd packages/cli && timeout 900s zig build test -Doptimize=ReleaseSafe -Dgenerated-partitions=4 --summary all -freference-trace=18)
(cd packages/cli && timeout 900s zig build test -Doptimize=ReleaseSafe -Dgenerated-partitions=4 -Dstage0="$STAGE1" --summary all -freference-trace=18)
(cd packages/cli && timeout 900s zig build -Doptimize=ReleaseSafe -Dgenerated-partitions=4 -Dstage0="$STAGE1" --summary all -freference-trace=18)

zig ast-check "$f"
packages/cli/zig-out/bin/zxc fmt "$f" --check
packages/cli/zig-out/bin/zxc lint "$f"
git diff --check
git diff --cached --check
python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve
```

`main.json` 的语法抽检包含 `root.zig`、`types.zig` 和本波 7 个新增入口的生成 Zig 文件。逐文件静态检查覆盖 Git 已跟踪改动和未跟踪源码，跳过已删除文件，RX/ZX 检查另排除 `docs/`。

Compiler 的首次默认 Debug 测试在 Zig 编译阶段出现 3 个 `SIGSEGV`，`26/33` 步成功。使用 Wave 140 的 `ReleaseSafe` 配置后，定位到 RX 模块注册需显式标注可空切片。修复前其余两组已通过 `333/333` 项测试，修复后受影响的 `39/39` 项通过。Genz 元组解构修复后完整复验通过 `372/372` 项。

CLI 的首次测试沿用空 Stage 0，构建 `79/116` 步成功。seed 生成器产物缺少 `watch.run.State`、`uniqueness_flow_solve.State` 和 `project_import_delivery.State`，各调用方在 Wave 140 中已经使用这些生成类型。首次使用本波 Stage 1 时构建 `73/104` 步成功，已运行 `4/4` 项测试，随后修复元组解构的生成错误并完成 CLI 测试与安装。

## 产物与交接

已清理 `.zig-cache/verification-tmp/wave141`、`/tmp/w141_stage1_smoke` 及两个单入口探针目录。开工与清理后均未发现 `zxc-bootstrap --serve` 进程。CLI 安装产物保留在 `packages/cli/zig-out/bin/zxc`。固定引导器 `.zig-cache/verification-tmp/wave138/stage2/bin/zxc-bootstrap` SHA-256 复核为 `011601163d11fec70e4319cbe2761e1e92228dde2fbafad3f31e40f79d7c32ec`。

波次改动留在当前工作区。验收范围为 Tier 1，三阶段自编译、产物逐字节对照与冷基准属于里程碑验收。
