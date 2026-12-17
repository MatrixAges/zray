---
name: zray-constraints
description: zray 仓库按需查阅约束集：涵盖无法被自动脚本/lint 完全捕获的架构判断边界、自举迁移与分层验收口径、RX/ZX/Store 实战陷阱、Zig 0.17.1 与 macOS 工具链已知问题，以及协作边界。仅在涉及架构设计、自举迁移、编写调试 RX/ZX/Store 或排查构建/性能问题时按需阅读。
---

# zray 按需约束与实战陷阱

> 已被 `zxc` / `zxc lint` / `zxc format` / `scripts/check_repo_rules.py` 机械强制执行的规则（提交格式、`snake_case` 命名、禁 `src/` 内嵌 Zig `test`、`.d.zx` 声明顺序、TS 禁 `any`/`void fn()`/`#private`、零越界逃生口子、禁 `std.meta.fields`、Store+契约混用、断链等）不在此重复。

## 1. 核心架构与语义边界（设计/重构模块时核对）

- **RX 编排 vs ZX 原子逻辑**：RX 显式表达阶段、数据依赖、分支、短路与 `<Store>` 授权；ZX 承担内聚原子逻辑（纯输入→纯输出，或仅更新 RX `setter` 授权的 `<Store>`）。禁止“RX 只套一层巨型 ZX 总控”的假编排，也禁止为拆文件制造纯转发微包装；若复用整段 RX 需要叠加分支或模式开关，应先重整底层 ZX 职责，仅流程、顺序与效果全同时才复用整段 RX。
- **Zero runtime 与静态链接**：所有特性编译为普通 Zig 并静态链接，不得新增或嵌入 zray 专用运行库、解释器或动态加载层；允许应用语义所需的 Zig 标准库调用与显式静态原生模块。
- **Zero copy 契约**：ZX 复合值默认共享或借用已有存储，不可变更新复用未改部分，不得先整份复制再指望后端优化消除；优先就地构造、静态借用、转移所有权或通过切片共享。
- **Store 生命周期边界**：`<Store>` 是应用生命周期内的显式共享内存，跨调用/请求保留、应用结束释放；严禁自动落盘、序列化、恢复或引入状态目录。严禁通过 `mutable_opaque` 或带副作用的 `.d.zx` 回调绕开 `<Store>` 维护可变状态，也禁止为只读选项/布尔/路径分类添加 `.d.zx` getter 回调。
- **结构化 Zig 生成**：Zig 代码必须通过 `genz` 的结构化 IR/AST 构造并由统一 `printer` 输出；禁止模板、插值、字符串拼接或 `RawCode` 直接生成完整 Zig 语句或模块。
- **统一库与依赖方向**：RX 与 ZX 围绕同一模块和公开接口组织，不拆成独立 RX/ZX 库；ZX 只导入 ZX 逻辑、类型或已注册接口，严禁导入或再导出 RX。

## 2. 自举迁移与分层验收（执行 Zig → RX/ZX 自举或性能对比时核对）

- **正向迁移与禁反向退回**：以完整子系统或端到端调用链为单位将手写 Zig 算法、编排与状态迁入 RX/ZX/`<Store>` 并物理删除旧 Zig。**严禁**把 `A.zig` 合并/内联进 `B.zig` 或 `*_seed.zig` 刷删文件数；**严禁**删掉已有 RX/ZX 退回手写 Zig 来压低 `.d.zx`/`entries.zig`/`@ptrCast` 计数；**严禁**新造“外层 Zig + Store 操作码解释循环”的双向胶水跳板。
- **通用能力优先与先试点再扩面**：遇到语言、标准库或生成器能力缺失时，先补齐通用原语并独立验收，再迁移消费代码，不用专用 Zig 桥或改写算法凑合。严禁“先大步全量实现再 debug/调优”，凡高风险或大范围改造必须先用小部分代表性代码测验功能、编译耗时与内存占用，确认效果无严重回退后再大范围铺开。
- **分层验证策略**：
    - **常规迭代（Tier 1）**：仅跑受影响包的局部测试（复用缓存、带 `-Dgenerated-partitions=4`）；触及 `compiler`/`genz`/`core`/`lint` 时增量编 `stage1` + 30s 限时单 manifest 冒烟，跳过 `stage2`/`stage3`、全量 `packages/test` 矩阵与冷基准。
    - **里程碑/底座大改（Tier 2，每 5 波或触及分配器/性能/`<Store>` 运行时/公开 ABI 时）**：清缓存 3 阶段自编译（验证 `stage1 == stage2 == stage3` 字节一致）、固定基线无竞争冷构建对比与全量回归。
- **性能验收口径**：文档、格式、命名及等价写法调整不做性能测试；实际开销变化须在同一工具生成阶段、同一优化模式与固定基线下测受影响路径（墙钟/CPU 单阶段容差 ±1s，相对固定基线累计退化 >3s 必须定位；不得把 seed 与自编译产物混比）。

## 3. RX / ZX / `<Store>` 实战陷阱（编写或调试 `.rx`/`.zx` 时核对）

- **`$store` 读写限制**：
    - RX 禁止在 `<If on={...}>` 或 `<Return value={...}>` 中直接读取 `$store.*`，必须先经纯 ZX `<Call fn="..." in={$store.alias.obj} />` 读取后再分支或返回。
    - Store setter ZX 函数（`{ $store }`）**只能赋值** `$store.alias.obj = ...`，**不能**在 setter 函数体内读取或展开 `$store.alias.obj`；当前值须由 RX 通过 `in={...}` 传入。
    - 不得向含 `<Store>` 的入口传 `.failing` 或 0 字节 `FixedBufferAllocator`。
- **Store 与契约不可混于同一构建图**：`zxc build` 拒绝在含 `<Store>` 能力的 RX 模块中直接调用带 `requires`/`ensures` 契约的 `.zx` 函数；契约验证请放在独立纯函数模块中。
- **1-Entry Manifest 隔离排障法**：多入口 manifest（`execution.json`/`main.json`）在**未改动的旁观者 `.rx`** 上报 `type_mismatch: input uses require different concrete types` 时，**切勿修改旁观者文件**——先逐入口构造 1-entry manifest 对 `$STAGE0`（`zxc-bootstrap --manifest`）隔离定位真正出错的波次改动入口。
- **Auto-rooted `.store.rx`**：`packages/compiler/src` 下的 `.store.rx` 会被所有 manifest 自动纳根，其 `<Type>` 导入必须仅为纯 ZX 类型。
- **CLI 与语法细节**：
    - `zxc format` 与 `zxc lint` 支持单文件与多目录批量执行（内置多线程扫描并自动跳过 `docs/`；`--write`、`--check`、`--no-comments` 等标志可写在文件/目录前或后）。
    - `loop(initial, { while, next })` 回调不得修改外层绑定、消耗外层 Task 或逃逸闭包；数组操作（`push`/`pop`/`concat`/`map`/`filter`/`reduce`）返回不可变二元组 `[new_list, value]`。

## 4. Zig 0.17.1 & macOS 工具链与产物管理（构建/测试/调试时核对）

- **非驻留与防卡死**：所有 `zig`、`zxc`、`zxc-bootstrap` 命令必须设置 `export ZXC_RESIDENT_GENERATOR=0`，一律经 `python3 scripts/run_bounded.py --timeout <N> -- <cmd>` 执行以提供进程组硬超时与 8 GB RSS / 2 GB Swap 增量看门狗回收（严禁在排查时裸跑临时 `zig build`/`zig test`/`zig build-exe`，Apple Silicon 宿主禁止运行 `zig test -fno-llvm`）；刚编出的 `stage1` 先跑 ≤30s 限时单 manifest 冒烟再接 `stage2`/`stage3`。
- **调试/检索禁令与后台超时**：严禁在沙箱中运行 `lldb`、`gdb`、`debugserver`（macOS SIP/符号解析可干挂 30 分钟以上），禁止对 `-fstrip` 二进制跑 `sample`，定位崩溃一律用 `ReleaseSafe` 最小 `std.debug.print` 探针或隔离 `zig test`；严禁对 `.zig-cache/o` 或 `node_modules` 跑无 `-maxdepth` 的 `find`（改用 `git ls-files` 或 `rg`）；严禁直接执行含 `--listen=-` 的 `.zig-cache/args/*`；后台长命令必须设置 `NotificationTimeoutSeconds`（调试/冒烟 `≤ 60`，构建/测试 `≤ 300`，硬上限 `≤ 900`）。
- **生成 ABI 字段序**：`zxc` 生成的 Zig 结构体字段按字母序排列，Zig 侧优先直接复用生成的 ABI 类型。
- **macOS Zig 0.17.1 已知编译器 SEGV**：`packages/test` 中直接链接完整 `compiler` 模块的目标（如 `test-native-declarations`、`test-xml-expression`、`test-library-link`、`test-function-analysis`）用 `-Doptimize=Debug`/`ReleaseSafe`/`-Dstrip=false` 会触发 Zig 0.17.1 编译器 SEGV，须使用 `-Doptimize=ReleaseSmall`；`test-expression-bindings` 须使用 `-Doptimize=ReleaseSafe`。
- **包构建差异**：`packages/pkgs` 无 `test` 步骤（仅 `zig build`）；`packages/test` 的 `test-verification` 不接受 `-Dgenerated-partitions=4`。
- **构建产物清理**：隔离核验将 `TMPDIR` / `ZIG_GLOBAL_CACHE_DIR` 指向 `.zig-cache/verification-tmp` 与 `.zig-cache/verification-global`；使用中的引导器与固定基线逐行登记于 `.zig-cache/.cleanup-keep`；清理先运行 `python3 scripts/clean_build_artifacts.py` 预览，确认无活跃进程后再加 `--apply`。

## 5. 协作与代码风格边界（非 hook/lint 覆盖项）

- **分支与收口**：未经用户明确要求不自动创建本地或远程 Git 分支；提交推送前统一处理并验收全部未提交变更，确保工作区干净。
- **用户原话记录**：仅将有持续需求或约束意义的用户原话按时间顺序作为单行纯文本追加到 `docs/user_request.log`（无 JSON 包装、无空行、无多余字段）。
- **代码边界与 TS/TSX 命名**：不顺手重构任务外旧代码，不改写既有外部契约，用清晰命名代替解释性注释；自有 TS/TSX 普通内部变量用 `snake_case`、callable 用 `camelCase`、类型/组件用 `PascalCase`，≥3 参数的内部新函数收束为 `args` 对象并在首行解构。
