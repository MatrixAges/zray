# Wave 214：所有权唯一性原位容量保留 + 环路驱动器内联守卫 + 256 KiB 临时 Arena 上限（`execution` `03e` 瞬态尖峰消除）

> 基线：`67b15ccf9` · 固定 `stage0`：**保持 `.zig-cache/.cleanup-keep` 第 1 行 `w213-stage2`**（Tier 1 快验波，未触发 Tier 2 重编/晋升）· `PROD_ZIG: +2 -2 NET=+0`、`SEED_NET=+0`、`EFF_RX_ZX=+51`（`unref=0`、`micro_wrap=0`）、零新增四类越界、`packages/core/` 与 `packages/genz/src/analysis/uniqueness/atomic/` 零改动、零 `[PROBE]`/`worktree`/`--serve`/`zig` 残留。

## 1. 问题根因与试点教训

1. **Pilot 1 / Pilot 2A 教训**：
    - `snapshots/drop.zx`（`zxc_module_32875695f0f4ad75.zig`）在 `splice(0)` 路径丢弃 `.cap`（退化为 `cap = 0`）并触发 `O(N^3)` RSS 泄漏；初版仅修 `removed.zx` 时因 `packages/compiler/.zig-cache/bootstrap-functions/` 复用旧函数缓存未触发重生成，清除了 `bootstrap-functions/`（保留 `o/`、`z/`、`h/`、`c/`）后方验证新代码生成。
    - Pilot 2A 曾试探放大 `slot_held.zx`（`2048 -> 16384`），导致 `main.json` emit 增加 `+1.0s`（`6.2s -> 7.3s`）且未解封 `drop.zx`，当即回退至 `2048` 并定位真正根因：`genz` 的 `inline/plan.zx` 以 `0` 表示“不可内联”，导致 `ownership/runtime/execute.zx` 等环路驱动分发器因调用不透明节点 `step(current)` 计费为 `0`（总成本 `~90 <= single_use_inline_budget=192`）而被内联进 RX 包装器，打断了 6 个核心所有权函数的唯一性链条。

2. **Wave 214 实际合入改动（7 个文件，两条正交轨道）**：
    - **Track 1（唯一性与 `splice(0)` 原位容量保留）**：
        - [packages/genz/src/analysis/collections/splice/removed.zx](../../../packages/genz/src/analysis/collections/splice/removed.zx)：当 `removed_only && in_place && selected && begin == 0` 时保留 `.cap`。
        - [packages/genz/src/analysis/inline/plan.zx](../../../packages/genz/src/analysis/inline/plan.zx)：在 `counted = loop(...)` 内追踪 `has_loop`（`ExpressionKind.Iteration`）与 `calls_opaque`（`ExpressionKind.Call` 且 `current.costs[child] == 0 && functions.externals[child] == null`），当 `items.has_loop && items.calls_opaque` 时置 `items.cost = items.limit + 1`，阻止环路驱动分发器内联入 RX 包装器，同时保留叶子循环与非循环包装的内联能力。
        - [packages/compiler/src/zx/ownership/runtime/initialize.zx](../../../packages/compiler/src/zx/ownership/runtime/initialize.zx)：将共享的 `const numbers: u64[] = []` 拆分为 `init_facts` / `init_memo` 及 `memory.forest.*`、`memo_history`、`trail`、`snapshots.*` 各自的独立空列表字面量。
        - [packages/compiler/src/zx/ownership/runtime/execute.zx](../../../packages/compiler/src/zx/ownership/runtime/execute.zx)：为 `loops.*`、`builders.*` 与 `values` 分别使用独立类型化空列表绑定。
        - [packages/compiler/src/zx/ownership/runtime/execute/statements.zx](../../../packages/compiler/src/zx/ownership/runtime/execute/statements.zx)：在 `WorkAction.Release` / `Action.ReleaseAllLoans` 分支（`apply.zx` 不读取 `in.stack`）传入空栈字面量 `{ facts: [], state_first: [], state_count: [], memo_first: [] }` 替代 `current.snapshots`。
    - **Track 2（临时 Scratch Arena 上限收敛）**：
        - [packages/compiler/src/rx/analysis/project/mixed/ahead.zig](../../../packages/compiler/src/rx/analysis/project/mixed/ahead.zig#L179) 与 [packages/compiler/src/rx/analysis/project/mixed.zig](../../../packages/compiler/src/rx/analysis/project/mixed.zig#L268)：将 `state.scratch.reset(.retain_capacity)` 收敛为 `state.scratch.reset(.{ .retain_with_limit = 256 << 10 })`。

## 2. 已验证代码生成、RSS 与耗时指标（对比 `w213-stage2` 基线）

1. **代码生成质量验证（`w214-stage1` 清 `bootstrap-functions` 缓存编译 `main.json`）**：
    - `zxc_module_32875695f0f4ad75.zig`（`snapshots/drop.zx`）已保留 `.cap`（`).cap else 0`）。
    - `main.json` 中保留 `splice(0)` `.cap` 的模块数由 **`2` 增至 `6`**（`zxc_module_2185eabfb3227351.zig`、`zxc_module_32875695f0f4ad75.zig`、`zxc_module_39be18ea20935017.zig`、`zxc_module_b2540904a3782877.zig`、`zxc_module_b25d3c0270e73f48.zig`、`zxc_module_ef15a973203291a0.zig`）。
    - `apply.zx`（`zxc_module_91ebece95b848033.zig`）中 `zxRenew` **`6 -> 0`**；`bind.zx`（`zxc_module_a5cd57d80c6aeff9.zig`）中 `zxRenew` **`2 -> 0`**。

2. **编译器二进制、`smoke_stage1.py` 与受控压测（`w214-stage2`）**：
    - `size -m w214-stage2`：`__TEXT = 11,349,073 B`（`11.02 MB`，较 `w213-stage2` `11,348,529 B` 仅 `+544 B`）。
    - `smoke_stage1.py`（红线 `<= 1200 MB / <= 12s / <= 13 MB`）：
        - `w214-stage1`：`7.51s / 270 MB`（首次 AMFI 扫描）、`6.15s / 267 MB`、`11.02 MB`，`STAGE1_SMOKE=PASS`。
        - `w214-stage2`（Track 2 后 2 轮）：`6.57s / 267 MB`、`6.66s / 267 MB`、`11.02 MB`，`STAGE1_SMOKE=PASS`（与 `w213-stage2` 基线 `6.22–6.27s / 266–267 MB` 持平）。
    - **合成用例 `Case D`（`30 else if`）**：
        - `3 arrs + 3 scalars`：**`61.2 MiB -> 35.3 MiB`**（`03e max_rss` `+61 MB -> +25 MB`）；
        - `0 arrs`：**`47.5 MiB -> 38.8 MiB`**（`03e max_rss` `+47 MB -> +24 MB`）。
    - **单模块隔离 `hw_expr`（`backends/hardware/construction/lower/expr.zx`）**：**`353.8 MiB (+337 MB 03e) -> 126.1 MiB (+126 MB 03e)`**（**`-227.7 MiB`，RSS 降低 `2.8x`**，`0.65s`）。
    - **完整 `manifests/execution.json`（`ZXC_PROFILE=1`）**：**`573 MiB (600.9 MB) -> 469.5 MiB`**（**`-103.5 MiB` / `-18%`**），`8.46s`；`03e_compile_done` 彻底停止高于 `03d_solver_done` 尖峰（`03d max_rss=+469 MB`、`03e cur_rss=+264 MB / max_rss=+469 MB`）。

3. **用户程序端到端 `zxc build calc.zx --mode app --optimize small`**：
    - 全冷（`--no-cache`，空缓存）：`4.53s real`（`1.90s user / 1.59s sys`） / `311.36 MiB`（`326,483,968 B`）max RSS / `77,349,344 B` footprint / `167,280 B` bin，输出 `42`。
    - 缓存填充：`0.69s real` / `168.69 MiB`（`176,881,664 B`）max RSS / `9,699,904 B` footprint，输出 `42`。
    - 暖缓存换 `--out` 重编：`0.70s real` / `168.31 MiB`（`176,488,448 B`）max RSS / `5,800,368 B` footprint，输出 `42`。

4. **回归测试与门禁（`-Dstage0=w214-stage2 -Dgenerated-partitions=4`）**：
    - `packages/compiler`：`zig build test -Doptimize=ReleaseSmall` PASS（`COMPILER_TEST=PASS`）。
    - `packages/test`：`test-arena -Doptimize=ReleaseSafe` PASS（`TEST_ARENA=PASS`），以及 13 项 `-Doptimize=ReleaseSmall` 套件（`test-ownership-contracts`、`test-loop-string-copy`、`test-midend-opt`、`test-filter-traces`、`test-map-traces`、`test-tagged-union`、`test-rx-runtime`、`test-expression-bindings`、`test-map-set`、`test-reduce-floating` 362/362、`test-verification` 74 Node + 31 CLI、`test-semantic-cache`、`test-module-generation`）全部 PASS（`PACKAGES_TEST_SUITE=PASS`）。
    - `packages/cli`：`zig build -Doptimize=ReleaseSmall` + `zig build test -Doptimize=ReleaseSmall` PASS（`CLI_BUILD_TEST=PASS`）。
    - 门禁：`REPO_RULES=PASS`、`AUDIT=PASS POW=EXEMPT(diagnosis)`。

## 3. 下一步主瓶颈（Wave 215）

- **`execution.json` `03d_solver_done` 剩余 `+254 MB` 瞬态尖峰**（`215 MB -> 469 MB`，耗时 `461 ms`，位于 `constraints.zig` -> `RxExecuteInference` / `inference/solve/`）：现为 `execution.json` 唯一峰值天花板（`03d` 后 `cur_rss` 立即回落至 `217 MB` 且 `03e` 全程 `<= 264 MB`）。打掉该尖峰后 `execution.json` 峰值有望压至 `~270 MiB`。
- 同时结合 `calc.zx`（`4.53s / 311 MiB`）与自举冷全量 `N=4`（`68.7s / 906 MiB`）的端到端 `zray -> bin` 耗时与 RSS，持续推进 100x 优化。
