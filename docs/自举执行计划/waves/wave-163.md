# Wave 163：Stage 2B Phase 2B-3 P0 红线恢复、生成层瘦身与页级回收收口

- **阶段**：Carbon 诊断整改期（Stage 2B Phase 2B-3 P0 默认红线恢复与固定 `stage2` 引导器刷新完成）
- **基线**：`master@d49dd34f6`（固定 `stage0` 原为 `wave163-stage2`，本波完成三阶段闭环后已刷新为 `stage2b-p0-recovered-stage2`）

## 1. 核心交付

1. **内部 `*const` 借用扩展与 `access/reference.zx` 解引用修复**：
    - 完成 `borrows` 别名传播、只读受管大型聚合 `*const` 入参借用及 `state/frozen.zx` 全可选紧凑阈值恢复；修复 `packages/genz/src/analysis/access/reference.zx` 中 `deref_input` 借用分支在 `<Loop>` 内部错误跳过 `convertStateValue(..., StateValueMode.Value)` 导致 `cli build` 报 `value_*` / `*const value_*` 类型不匹配的缺陷。
2. **生成树瘦身 `-60.6%`（`153.37 MB -> 60.43 MB`）**：
    - `packages/compiler/src/backends/zig/function_units/plan.zx` 按需生成 `pub fn call`（`-32.3%`）。
    - `packages/compiler/src/backends/zig/output/` 收口 `original/` 仅保留 `comptime` 叶子闭包（`66.75 MB -> 0.12 MB`）并恢复 `signatures.zig` 根闭包与 `part_*_abi.zig` 分片。
    - `packages/genz/src/printer/declaration/function.zx` + `printer/{model,text}/token*` + `bridge.zig` 对 `statements.tags.length >= 120` 的导出 `call`/`callValue` 选择性生成 `pub noinline fn`（消除 `-OReleaseSmall` 跨模块膨胀与栈帧爆炸）。
3. **巨型按值 Facade 瘦身与无零填充重构**：
    - `packages/core/src/facade.zig` 以逐字段初始化替代 `std.mem.zeroInit` 全零常量模板；`packages/genz/src/analysis/` 迭代/遍历与 4 大 Facade（`execution_genz_facade`、`genz_analysis_facade`、`rx_analysis_facade`、`frontend_syntax_facade`）及 `rx/analysis/project/{workflow,prepare}` 全面收敛为直连 TaggedUnion，释放 `discard_local_symbols` + `unwind_tables = .none` + `omit_frame_pointer`。
4. **生命周期止漏与页级回收（Phase B1 + B2 Pilot 1–2）**：
    - 新增零开销（仅 `ZXC_PROFILE=1` 激活）`packages/core/src/profile.zig` 分阶段计时/RSS 探针。
    - 收紧 `Scope.read`、`RenderWorker.scratch`、`TypeScratch`、`expr_scratch`、one-shot 历史哈希与 `ParseCache` 语法缓冲生命周期，将主要批处理临时 Arena 切至 `std.heap.page_allocator` 按页归还 OS，并将 `Uniqueness` 并发工作池扩至 8 线程。

## 2. 验收、不动点与基准（`main.json`，`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）

| 指标                       | 上波基线 (`slice2a-stage2`)   | 本波实测 (`stage2b-p0-recovered-stage2`)                                        | 变化幅度                            | 门禁               |
| -------------------------- | ----------------------------- | ------------------------------------------------------------------------------- | ----------------------------------- | ------------------ |
| 二进制体积 (`bin`)         | `15.04 MB` (`W163: 15.53 MB`) | **`12.35 MB`**（`12,947,296 B`）                                                | **`-2.69 MB`** (`-3.18 MB` vs W163) | `<= 13.00 MB` PASS |
| 三轮冷墙钟 (`wall`)        | `14.98s`                      | **`10.37s / 10.45s / 10.47s`**（`infer 3.45s / emit 6.03s / write 0.14–0.18s`） | **`-30%`**                          | `<= 12.00s` PASS   |
| 峰值 RSS (`max_rss`)       | `1,010 MB`                    | **`803–804 MB`**                                                                | **`-206 MB`**                       | `<= 1,200 MB` PASS |
| `main` 生成树              | `153.37 MB` (`8,050` 文件)    | **`60.43 MB`**（`4,565` 文件）                                                  | **`-60.6%`**                        | —                  |
| 热态 populated `main.json` | —                             | **`48 ms` / `28 MB`** RSS                                                       | —                                   | —                  |

- **三阶段自编译不动点**：`wave163-stage2 -> stage1 -> stage2 == stage3`（SHA-256 `c8da5be8a0285cb4e7d02c581d3044af7b93cbd043885c0ba4f13a761c3d1da6`）；5 清单 `8,954 / 8,954` 文件逐字节一致。
- **全量回归与治理门禁**：
    - `verify_tier1.py`: `TIER1_VERIFY=PASS`（12 步全绿，含 `compiler`、`pkgs`、`cli build/test`、`test-arena`、`test-verification`、Batch A/B、`store_paths_test`、`watch_test`）；`test-type-validation`: 30/30 PASS；
    - `check_repo_rules.py --files --base HEAD --check-serve`: `REPO_RULES=PASS`；
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`: `AUDIT=PASS POW=EXEMPT(diagnosis)`，总 Zig 净删 `-843` 行不适用（诊断期：`+1234 / -391 NET=+843`、`MAX_SINGLE=+228 modules.zig`、`SEED_NET=+0`、`EFF_RX_ZX=+3549`、`unref=0`、`micro_wrap=0`、四类越界全零新增）。
- **固定引导器刷新**：`.zig-cache/.cleanup-keep` 第 1 行已更新为 `.zig-cache/verification-tmp/stage2b-p0-recovered-stage2/bin/zxc-bootstrap`（保留第 2 行 `wave146-stage2` 参考基线）。
