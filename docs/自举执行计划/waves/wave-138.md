# Wave 138 自举收口（Tier 1 · 已验收）

| IDEA          | 本波验收                                                                                                           |
| ------------- | ------------------------------------------------------------------------------------------------------------------ |
| Intent · 目标 | 将已迁入 RX/ZX 的 Compiler、Genz、CLI 和 Pkgs 调用链接入正式构建。                                                 |
| Data · 证据   | Git 基线 `b2e11aa8f`、Wave 137 Stage 2、构建生成的入口清单、审计输出与串行回归。                                   |
| Edges · 边界  | 保留 ZX 借用、Store 授权和初始化 seed 路径。生产 Zig、有效 RX/ZX、物理退役和无引用入口按绝对量检查，增删比仅记录。 |
| Answer · 验收 | 通过静态检查、治理审计、空 Stage 0、Stage 1 和 Stage 2 的 30 秒主清单冒烟，以及受影响包的构建和测试。              |

## 集成

- **Compiler**。接入语义类型解析、构造提交、常量借用、XML 解析与发布、资源处理、语法顺序、源码图验证、后端指纹和输出发布。分区工具在既有 RX 计划中读取文件清单，退役独立的 `output_manifest_read` 入口。
- **Genz**。接入共享类型和迭代缓存、函数上下文、成员索引、状态转换、节点与宿主绑定。依赖 `lowering_host` 的元素类型物化和迭代缓存，以及通过 `ast_rows` 发布节点的入口均接入 execution 清单。保留旧生成器使用的状态读取契约。
- **CLI 与 Pkgs**。接入原生范围收口、清单诊断、包安装与归档、工具链、构建观察、库阶段和源码模板。包缓存、下载与工具链接口使用各自宿主注册，注册表校验与选择使用同一 Pkgs RX 入口。
- 语义分析宿主分别提供指向同一源码的字节切片和文本视图。修正正文解析的参数数量、RX 可空值的访问作用域，以及 Genz 向 Zig 传递缓存和匹配环境时的描述类型。
- **Stage 1 崩溃**。类型缓存的容量规划返回八个标量字段，`executeIn` 仍会为返回的对象分配内存。调用传入的 `.failing` 按设计拒绝分配，错误落入 `catch unreachable`，ReleaseSmall 的工作线程随后访问了空指针。ReleaseSafe 构建的探针确认报错为 `OutOfMemory`。改用 `executeValue`，直接读取值返回的计划，保留零分配契约。
- **CLI 类型冲突**。失败日志对应模板边界扫描通过 RX 对象属性传递源字节和扫描状态的版本。收口改为 RX 与 ZX 共享的 `[u8[], State]` 元组，两个参数各自与声明类型匹配，扫描和回退流程沿用原契约。
- **CLI 错误映射**。模板扫描通过后，CLI 宿主构建暴露了第二个错误。`@field(anyerror, ...)` 要求编译期字段名，工作区校验的结果在运行期才确定。用 `inline switch` 按枚举成员展开，类型到错误名的映射由 RX/ZX 决定。

## 接入与验证流程

```mermaid
flowchart LR
    Compiler["Compiler 与 Genz RX/ZX"] --> Entries["Compiler 入口表"]
    CLI["CLI RX/ZX"] --> CLISource["CLI 源清单与宿主绑定"]
    Pkgs["Pkgs RX/ZX"] --> PkgSource["Pkgs 源清单"]
    Entries --> Bootstrap["自举生成器"]
    CLISource --> Bootstrap
    PkgSource --> Bootstrap
    Bootstrap --> Generated["生成的 Zig 模块"]
```

```mermaid
flowchart LR
    Previous["Wave 137 Stage 2"] --> Stage1["Wave 138 Stage 1"]
    Stage1 --> Smoke1["30 秒主清单冒烟"]
    Smoke1 --> Stage2["Wave 138 Stage 2"]
    Stage2 --> Smoke2["30 秒主清单冒烟"]
    Smoke2 --> Packages["Compiler、Pkgs、CLI 回归"]
    Seed["空 Stage 0"] --> SeedBuild["独立 Compiler 构建"]
```

## 静态与治理审计

`git diff --check` 通过。Zig AST 119/119，逐文件 RX/ZX 格式 540/540，lint 540/540。
运行 `python3 skills/codex-executor/scripts/audit_wave.py --base b2e11aa8f --wave-gate --check-serve`。

```text
AUDIT=PASS POW=PASS GATE=wave BASE=b2e11aa8f FILES_ZIG=128
PROD_ZIG: +1913 -4845 NET=-2932 RATIO=0.3948 DEL_FILES=9
MAX_SINGLE: +39 (packages/genz/src/zx/types.zig) CAP<=50 | SEED_NET: -494
EFF_RX_ZX: +2189 (eff +4279/-2090, raw +6521/-3620 net +2901, new_files=122, unref=0, micro_wrap=0)
GOV: ptrCast=-5(+27/-32) bad_mem=0 zig_imp=0 std_opaque=0 op_switch_warn=0 prot_empty=True diff_check=ok serve_procs=0
DELETED_PROD_ZIG(9): packages/genz/src/zx/inline_call/seed.zig, packages/genz/src/zx/inline_call/seed/mapping.zig, packages/genz/src/zx/inline_call/seed/selection.zig, packages/genz/src/zx/iteration_layout/forwarded_seed.zig, packages/genz/src/zx/scope/reads/seed.zig, packages/genz/src/zx/scope/reuse/seed.zig, packages/genz/src/zx/simd/seed/expression.zig, packages/genz/src/zx/simd/seed/root.zig
DELETED_RX(9): packages/compiler/src/backends/zig/output/tree/operation.store.rx, packages/compiler/src/zx/analysis/publication/entry/pending.store.rx, packages/compiler/src/zx/analysis/publication/module/pending.store.rx, packages/compiler/src/zx/analysis/semantic/resolving/publication/run.rx, packages/compiler/src/zx/frontend/parser/expression.rx, packages/compiler/src/zx/frontend/resources/scan.rx, packages/compiler/src/zx/frontend/syntax/program/order/build.rx, packages/genz/src/analysis/iteration/resources/cache_row.rx
TOP_ZIG_GAIN: packages/genz/src/zx/types.zig(+39), packages/compiler/src/zx/frontend/resources/root.zig(+29), packages/genz/src/zx/module/execution/frame.zig(+28), packages/genz/src/zx/entry.zig(+21), packages/genz/src/zx/functions/body.zig(+13)
TOP_ZIG_CUT : packages/genz/src/zx/inline_call/seed/mapping.zig(-281), packages/genz/src/zx/simd/seed/root.zig(-233), packages/genz/src/zx/inline_call/seed/selection.zig(-230), packages/genz/src/zx/inline_call/seed.zig(-185), packages/compiler/src/backends/zig/output.zig(-144)
```

| 治理存量                        | 实测                                                               |
| ------------------------------- | ------------------------------------------------------------------ |
| 业务声明、含标准库声明          | `53 → 60`，`243 → 250`。CLI 增加 7 个归档、下载和工具链 I/O 接口。 |
| Store（其中非 CLI）             | `132（104）→ 129（101）`                                           |
| 可变句柄、非透明类型、原子读    | `2 / 1 / 8`                                                        |
| void ZX（授权 / 纯校验 / 越界） | `156 / 1 / 0`                                                      |

## 串行回归

| 项目                                                            | 实测                                                                                                                                  |
| --------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------- |
| Stage 1，Wave 137 Stage 2，ReleaseSmall 四分区                  | `29/29 steps succeeded`                                                                                                               |
| Stage 1 30 秒主清单冒烟                                         | 退出码 `0`，墙钟 `6.17s`                                                                                                              |
| Stage 2，Wave 138 Stage 1，ReleaseSmall 四分区                  | `29/29 steps succeeded`                                                                                                               |
| Stage 2 30 秒主清单冒烟                                         | 退出码 `0`，墙钟 `7.65s`                                                                                                              |
| Compiler 空 Stage 0，ReleaseSafe                                | `41/41 steps succeeded`                                                                                                               |
| Compiler `zig build test`，ReleaseSafe 四分区，Wave 138 Stage 2 | `33/33 steps succeeded; 372/372 tests passed`                                                                                         |
| Pkgs `zig build`，ReleaseSafe 四分区，Wave 138 Stage 2          | `7/7 steps succeeded`                                                                                                                 |
| CLI `zig build test`，ReleaseSafe 四分区，Wave 138 Stage 2      | `104/104 steps succeeded; 30/30 tests passed`。4 项 Store 测试命中通过缓存，随后独立执行 `4/4`。34 项测试均零泄漏。                   |
| `packages/test`，ReleaseSafe，Wave 138 Stage 2                  | `107/107 steps succeeded`。`test-rx-store-loop`、`test-rx-memory-state`、`test-store-reclamation`、`test-package-manifest` 全部通过。 |

两个冒烟探针使用 Compiler 构建后写入 `.zig-cache/o/` 的绑定版 `manifests/main.json`，均从空输出目录和函数缓存开始，生成 342 个入口、4,740 个文件。Stage 1 和 Stage 2 的二进制 SHA-256 一致。

Tier 1 省略 Stage 3、八清单三阶段逐字节对照和三轮冷基准。本波因删除 seed 文件，增加空 Stage 0 构建。

## 产物与交接

Wave 138 以 `b2e11aa8f` 为 Git 基线，变更交付在工作树。构建环境为 Darwin arm64、Zig 0.17.1，全程设置 `ZXC_RESIDENT_GENERATOR=0`。

Wave 139 固定 Stage 0 为 `.zig-cache/verification-tmp/wave138/stage2/bin/zxc-bootstrap`，SHA-256 `011601163d11fec70e4319cbe2761e1e92228dde2fbafad3f31e40f79d7c32ec`。下一波接力安排见 [交接单](../HANDOFF.md)，下一个 Tier 2 里程碑是 Wave 142。
