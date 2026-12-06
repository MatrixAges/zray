# Goal Session Handover (`HANDOFF.md`)

## 1. 当前定位与最新基线

- **最新基线**：`master`（已按 120 分钟停机止损红线移除全部探针、清理残余进程并干净还原 `packages/`，仅保留验证记录；最新增量工作区已无损归档至 `.zig-cache/verification-tmp/` 并通过 `git apply --check`）：
    - `.zig-cache/verification-tmp/p0-rss-verified-20261206.patch`（96 KB）：纯 RSS 修复集（`compiler` 与 `genz` COW `.cap=0` 泄漏修复，实测 `max_rss = 1,012 MB`）。
    - `.zig-cache/verification-tmp/p0-stage2b-facades-borrow-wip-20261206.patch`（581 KB）：包含上述 RSS 修复 + Pilot 5（`LowerLoop` `Continuation` 6 变体 `TaggedUnion`）+ 3 路 Facade 收缩（`compiler-exec-facade`、`genz-exec-facade`、`frontend-modules-facade`）+ 内部 `*const` 传参试点 Steps A–D（含 `body.zig` `req.source` 同步刷新与 `operand.zig`/`evaluate.zig` `allow_borrowed_pointer` 作用域清零修复，可零报错编出自编译 `stage2`）。
    - 历史参考补丁仍保留：`.zig-cache/verification-tmp/p0-collect-list-pilot-20261206.patch`、`p0-stage2b-archive-20261206.patch`。
- **固定可用引导器（`.zig-cache/.cleanup-keep` 已按顺序登记，切勿颠倒或误删）**：
    - **Line 1 — 当前可用 `stage0` 引导器**：`.zig-cache/verification-tmp/wave163-stage2/bin/zxc-bootstrap`（`__TEXT=14,559,028 B (__text=12,759,448 B, __const=1,400,240 B), __LINKEDIT=1,556,480 B`；**严禁在刷新出达标新 `stage2` 前删除**）。
    - **Line 2 — 不可变性能对比固定基线（仅作对照，不可作 `stage0`）**：`.zig-cache/verification-tmp/wave146-stage2/bin/zxc-bootstrap`（`9.27 MB`，`__TEXT=8,592,788 B (__text=7,913,940 B, __const=313,560 B), __LINKEDIT=999,424 B`）。
- **阶段判定**：当前仍处于 **Carbon 诊断整改期（[todos_diagnosis.md](../todos_diagnosis.md) Stage 0/1/2A/3 已 `[x]`，Stage 2B 仅余 P0 性能/内存/体积恢复；未全部 `[x]` 前严禁提前启动 [todos_self_hosted.md](../todos_self_hosted.md) 自举删 Zig 任务）**，收口门禁继续使用 `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`。

## 2. 本轮已实证数据与精确定位（可直接复用，勿重复踩坑）

### 2.1 三组已实测基线数据（`main.json`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）

1. **Pilot 5（仅 `Continuation` 6 变体 `TaggedUnion` + RSS 修复）**：
    - `bin=15.56 MB`、`wall=16.42s`、`max_rss=1,013 MB`、`__TEXT=14,595,468 B`（`__const=1,433,584 B`）。
2. **Facade 3 路收缩 `stage1`（在 Pilot 5 基础上拆小 `frontend_modules_facade` 28 组，并将 `compiler`/`genz` execution facade 改为 `is_direct` `TaggedUnion`）**：
    - `wall=15.93s (infer 5296ms, emit 8395ms, write 190ms)`、`max_rss=1,036 MB`、`bin=15.53 MB`。
    - `__TEXT=14,553,300 B`（`__text=12,891,584 B`、`__const=1,260,816 B`，`__const` 较 Pilot 5 净降 **-172.8 KB**）。
3. **Steps A–D 自编译 `stage2`（由 `p0-pilot-stage1` 零报错自编出 `stage2`，5,163 modules / 3,777 generated）**：
    - `wall=15.78s (infer 5198ms, emit 8354ms, write 198ms)`、**`max_rss=995 MB`**（稳过 `<= 1200 MB` 门禁，余量 205 MB）、`bin=15.77 MB`。
    - `size -m`：`__TEXT=14,775,920 B`（`__text=13,140,288 B`、`__const=1,239,432 B`、`__cstring=102,371 B`、`__eh_frame=242,896 B`）、`__DATA=713,240 B`、`__LINKEDIT=1,605,632 B`。

### 2.2 精确 X 光剖析：`bin` (`15.77 -> <=13.00 MB`) 与 `wall` (`15.78 -> <=12.00s`) 剩余差距来源

1. **体积分布（对比 `wave146-stage2`: `__text=7.91 MB, __const=313 KB, total bin=9.27 MB`）**：
    - **`zxc-bootstrap_zcu.o` 单体达 `9,454,392 B`（`__text=6,886,224 B`、`__const=919,200 B`）**：由 `execution`（生成 Zig 目录高达 **85 MB**，`types.zig` **3.7 MB**）+ `host`（**3.5 MB**）+ `collections`/`growth` + 编译器 Zig/Facade 共同构成。其中仅 `zcu` 的 `__const` 就达 **919 KB**（已超过 `wave146` 全包 `313 KB` 的近 3 倍）。
    - **`main` 分区目标 `zxc_partition_0..3.o`（生成 Zig 目录 **185 MB**）：`__text=6,357,616 B`（`2,889,688 + 1,834,764 + 1,608,768 + 24,396`）、`__const=410,284 B`。
2. **为什么 Steps A–D 使 `stage2` `__text` 反而增 `+248 KB`（`12.89 -> 13.14 MB`）**：
    - `packages/genz/src/analysis/invocation/execution/adapt_argument.zx:84` + `bind_address.zx` 在非透传 `*const` 调用点于 `main` 中生成了 **`20,042` 处 `const operand_N = val; (&operand_N)` 包装块**（`(&operand_`: 20,042）。
    - `packages/genz/src/analysis/value/call/boundary.zx:56` 设置 `clip: state_callee && active`，导致 `state_active` 调用方传入 `in`（`Reference(0)`）时，`borrow_plan.zx` 被迫判定 `already_pointer = false` 即使 `adapt_argument.zx` 未发生产出物字段转换（例如 `zxc_module_1d0d723c4dbff33b.zig:36` 生成 `const operand_90 = (in).*; callValue(..., (&operand_90))`），`main` 中仍残留 **`11,188` 次 `(in).*`** 与 `1,207` 次 `(&state_reference_N)`。
    - 另：`packages/core/src/facade.zig:153-161` 与 `packages/compiler/src/zx/analysis/semantic/merging/commit.zig:8`（`value_out = true`）以及 `packages/compiler/src/zx/ir/validate.zig:97,115,153`（`executeDirect`）仍将 `executeValue` 与 `executeIn` **双份同时保留在二进制中**（`strings zxc-bootstrap` 实测两者均存活），并在 `main` 生成了 `8,234` 个 `pub fn call/callValue` 导出包装。

### 2.3 下轮务必继承的正确性经验（已在 WIP 补丁中修好）

- **`body.zig` 按值结构体刷新**：`packages/genz/src/zx/functions/body.zig:135-141` 在 `value_scope.open` 后必须同步执行 `req.source = zx.facade.ref(@FieldType(Execution, "source"), &input);`，否则 `finish.rx` 会继续读入旧 `borrow_input=true`，与 `StateType` 的 `*const` 叠加产生 `*const *const T` 编译失败。
- **`allow_borrowed_pointer` 严防泄漏**：`packages/genz/src/zx/expressions/operand.zig:24-30` 与 `packages/genz/src/zx/expressions/evaluate.zig:163-170` 及 `objectValue`/`valueMode`/`Terms.term` 必须显式按当前 `allow_pointer` 赋 `true`/`false` 并在 `defer` 恢复，避免外层属性投影的 `allow_borrowed_pointer=true` 泄漏到内嵌 `.Call` 实参求值。
- **macOS Zig 0.17.1 构建红线**：始终传 `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`（传 `-Doptimize=ReleaseFast` 会在链接阶段触发 LLVM/LLD SEGV）。

## 3. 下一步单点最小试点方案（严禁一次性大改未测代码）

> [!CAUTION]
> **红线**：严禁使用 `--allow-perf-regression` 或调宽 `scripts/smoke_stage1.py` 默认阈值（`<=1200MB RSS / <=12s wall / <=13MB bin`）；每动 1 个最小隔离切片必须立即编 `stage1 -> stage2` 实测 `__text` / `__const` / `wall` / `max_rss` / `bin`。

1. **基线二选一起步（1 分钟）**：
    - 若主攻 `state/frozen.zx` 装箱 + `executeIn`/`executeValue` 去重：先仅打 `p0-rss-verified-20261206.patch`（`max_rss=1012 MB`）为清洁起点，再逐项叠加；若直接迭代透传借用：打 `p0-stage2b-facades-borrow-wip-20261206.patch`（`max_rss=995 MB`）。
2. **试点 A（单点突破 `execution` 85MB / `zcu` 9.45MB / `emit` 8.35s）— `state/frozen.zx` `pure_built` 装箱恢复试点**：
    - 检查 `packages/genz/src/analysis/state/frozen.zx`：对大体积非 `small`、非 `grown` 的 `pure_built` 多字段结构体（如 ~100 字段 `Ast`/`Context`）恢复指针装箱，单点实测 `stage2` 的 `execution` 目录大小、`zxc-bootstrap_zcu.o` 的 `__const`/`__text`、`emit` 耗时、`max_rss` 与 `bin`。
3. **试点 B（单独消减 `__TEXT` 双份执行路径）— `facade.zig` `executeIn` / `executeValue` 合一**：
    - 对照 `packages/core/src/facade.zig:153-161`、`packages/compiler/src/zx/analysis/semantic/merging/commit.zig:8`（`.{ .value_out = true }`）与 `packages/compiler/src/zx/ir/validate.zig`（`executeDirect`），先在本地最小改动使热路径统一走单一入口而不双份实例化 `executeValue` + `executeIn`，实测 `zxc-bootstrap_zcu.o` 与 `bin` 净降幅。
4. **试点 C（仅若选择继续沿用 `p0-stage2b-facades-borrow-wip-20261206.patch` 的 `*const` 传参）**：
    - 排查 `borrow_plan.zx` / `boundary.zx` 在无真实转换字段时的伪 `clip=true`（消除剩余 `11,188` 次 `(in).*` 拷贝）与 `bind_address.zx` 对已命名绑定直接取址而不生成 `const operand_N = x`。
5. **退出验收（仅当 `stage2` 无豁免通过 `smoke_stage1.py` `<=1200MB / <=12s / <=13MB` 后执行）**：
    - 依次通过 `python3 scripts/verify_tier1.py`（`TIER1_VERIFY=PASS`，零新增红灯；并核查 `PublicExports` 是否需适配 Wrapper）、`python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`（`AUDIT=PASS`）与 `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`（`REPO_RULES=PASS`）。
    - 执行 1 次清缓存 Tier 2 三阶段自编译（`stage1 == stage2 == stage3`、5 清单逐字节一致、3 轮冷 `main.json` 基准），刷新 `.zig-cache/.cleanup-keep` 第 1 行后再删 `wave163-stage2`，勾选 `docs/todos_diagnosis.md` Stage 2B `[x]`，清理临时补丁后全量提交推送并交棒。

## 4. 协作与构建测试红线

1. **Swarm 配置**：`CODEX_DELEGATION=off`，使用 2–3 个 `hydrogen high` worker（`workspace="inherit"`，严格互斥 `--owns`）；worker 严禁运行 `zig build` / `zxc build` / `zxc-bootstrap`；主控统一经 `python3 scripts/run_bounded.py` 串行构建并设置 `export ZXC_RESIDENT_GENERATOR=0`；worker 完成即 `swarm(action="kill")`。
2. **节奏上限**：目标 45–60 分钟，硬上限 120 分钟 / 4 次压缩 / 1200 步；触及上限未达标严禁超时空转或带病提交 `packages/`，须按本模板归档并止损。
