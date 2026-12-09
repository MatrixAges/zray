# Wave 215：推理帧栈/遍历栈单次解耦 + `watch_update` 清理 + 分析器 `enter` 标量传参收敛

> 基线：`5595cd256` · 固定 `stage0`：**保持 `.zig-cache/.cleanup-keep` 第 1 行 `w213-stage2`**（Tier 1 快验波，未触发 Tier 2 重编/晋升）· `PROD_ZIG: +0 -0 NET=+0`、`SEED_NET=+0`、`EFF_RX_ZX=+32`（`new_files=1`、`unref=0`、`micro_wrap=0`）、零新增四类越界、`packages/core/` 与 `packages/genz/src/analysis/uniqueness/atomic/` 零改动、零 `[PROBE]`/`worktree`/`--serve`/`zig` 残留。

## 1. 根因定位、试点教训与实际改动

1. **`HistAlloc` 探针与 RX `.omit(...)` 别名泄漏教训（已完整归因并干净清理）**：
    - 在 `constraints.zig` 对 `RxExecuteInference` 做尺寸与调用点直方图采样：`03d_solver_done` 全部 `+247 MB`（`843,324` 次分配）集中于 `RxExecuteInference`，其中 **`~140 MB`** 来自 `120 B` `expr/Frame` 栈切片重复克隆（`98,622 x 960 B`、`4,110 x 1440 B` 等 `120 B` 倍数），**`~18.9 MB`** 来自 `104 B` `flow/traversal/Frame` 克隆（`18,483 x 832..14040 B`）。
    - **Pilot 1 首版教训（已立即隔离回退）**：在 `expr/step.rx` 中直接写 `loop: { ...$in.omit(["stack"]), stack: [] }` 同时将 `$in.stack` 传给 `stack/pop_top`，触发 RX 重建多份引用并结合 `eval_comp.rx` 尾路径造成 `main.json` `03_infer` 暴涨至 `9.3–12.6 GB`（被 `OOM_GUARD` / `smoke_stage1.py` 当即拦截）。二分定位确认 `pop_top.zx`、`mod_step.rx`、`apply_pre.zx` 独立无害；随即改用**单 ZX 函数一次性消费 `$in` 完成所有者剥离（Single-ZX Detach）**。

2. **Wave 215 实际合入改动（16 个文件，两条正交轨道）**：
    - **Track 1（`03d_solver_done` 与 `main.json` 帧栈/遍历栈/监听更新唯一性修复）**：
        - [packages/compiler/src/rx/analysis/inference/expr/stack/pop_top.zx](../../../packages/compiler/src/rx/analysis/inference/expr/stack/pop_top.zx) 与 [packages/compiler/src/rx/analysis/inference/expr/step.rx](../../../packages/compiler/src/rx/analysis/inference/expr/step.rx)：由 `pop_top.zx` 唯一消费 `LoopState`，经 `in.stack.pop()` 原位弹栈并用空 `Frame[]` 替换 `loop.stack`，返回 `{ loop, rest, frame }` 直接透传给 `eval_node` / `eval_comp`。
        - [packages/compiler/src/rx/analysis/project/constraints/infer/flow/prepare_step.zx](../../../packages/compiler/src/rx/analysis/project/constraints/infer/flow/prepare_step.zx) 与 [packages/compiler/src/rx/analysis/project/constraints/infer/mod_step.rx](../../../packages/compiler/src/rx/analysis/project/constraints/infer/mod_step.rx)：由 `flow/prepare_step.zx` 唯一消费 `{ flow, mod }`，将 `flow.walk` 转移至 `traversal` 并以空 `Frame[]` 重置 `flow.walk`，再分别传递给 `flow/traversal/run` 与 `flow_effect`。
        - [packages/compiler/src/rx/analysis/inference/solve/apply_pre.zx](../../../packages/compiler/src/rx/analysis/inference/solve/apply_pre.zx)：在消费 `outcome.watch_update` 后返回 `watch_update: null`，解除与 `next_state.watch` 的数组别名。
    - **Track 2（消除分析器热点 `block`/`scope` 入口 40 数组 `Local` 结构体传参）**：
        - [packages/compiler/src/zx/analysis/analyzer/statements/blocks/enter.zx](../../../packages/compiler/src/zx/analysis/analyzer/statements/blocks/enter.zx) 与 [packages/compiler/src/zx/analysis/analyzer/statements/scopes/enter.zx](../../../packages/compiler/src/zx/analysis/analyzer/statements/scopes/enter.zx)：将输入参数 `local: Local` 替换为实际读取的两个标量 `active_mark: u64` 与 `facts_mark: Mark`，并同步更新 `statements/traversal/{branch,initial,selection/{next,resume}}.zx` 与 `expressions/traversal/scopes/{branch,enter,enter_value,selection/{next,resume}}.zx` 共 9 个调用文件（11 处调用）。

## 2. 已验证指标对比（对比 Wave 214 与 `w213-stage2` 基线）

1. **编译器二进制与 `smoke_stage1.py`（`w215-stage2` 清 `bootstrap-functions` 后由 `w215-stage1` 编出）**：
    - `size -m w215-stage2`：`11,535,664 B`（`11.00 MB`），`__TEXT = 11,327,017 B`（较 Wave 214 `11,349,073 B` **`-22,056 B`**，较 `w213-stage2` `11,348,529 B` **`-21,512 B`**；`__DATA = 709,072 B`）。
    - `smoke_stage1.py`（红线 `<= 1200 MB / <= 12s / <= 13 MB`）：
        - `w215-stage1`：`wall=7.19s max_rss=253MB bin=11.00MB STAGE1_SMOKE=PASS`。
        - `w215-stage2`（2 轮）：**`6.57s / 253 MB / 11.00 MB`** 与 **`6.19s / 254 MB / 11.00 MB`**（较 `w214` / `w213` `266–267 MB` 再降 **`-13 MB`**，`STAGE1_SMOKE=PASS`）。

2. **完整 `manifests/execution.json`（`ZXC_PROFILE=1` + `/usr/bin/time -l`）**：
    - 峰值 RSS：**`447,528,960 B`（`426.8 MiB`，footprint `442,942,520 B`）**（较 Wave 214 `469.5 MiB` **`-42.7 MiB` / `-9.1%`**，较 Wave 213 `573 MiB` 累计 **`-146.2 MiB` / `-25.5%`**）。
    - 端到端耗时：**`7.58s real`**（`35.44s user / 3.26s sys`，较 Wave 214 `8.46s` **`-0.88s`**，`infer 2,865 ms / emit 4,156 ms / write 276 ms`）。
    - 关键分阶段：`03d_solver_done max_rss=+426 MB`（较 Wave 214 `+469 MB` **`-43 MB`**，`cur_rss=+216 MB`）；`03e_compile_done cur_rss=+263 MB max_rss=+426 MB`（无尖峰）。

3. **用户程序端到端 `zxc build calc.zx --mode app --optimize small`（`w215-stage2` 编出的 `packages/cli/zig-out/bin/zxc`）**：
    - 全冷（`--no-cache`，空 `ZXC_TOOLCHAIN_DIR` / `ZIG_GLOBAL_CACHE_DIR` / `ZXC_CACHE_DIR`）：`4.32s real`（`1.94s user / 1.51s sys`） / `325,550,080 B`（`310.47 MiB`）max RSS / `77,365,728 B` footprint / `167,280 B` bin，输入 `40` 输出 `42`。
    - 缓存填充（空 `zig` / `zxc` 缓存）：`4.47s real`（`1.98s user / 1.56s sys`） / `324,698,112 B`（`309.66 MiB`）max RSS / `81,101,448 B` footprint，输出 `42`。
    - 暖缓存换 `--out` 重编：`0.71s real`（`0.66s user / 0.10s sys`） / `176,406,528 B`（`168.23 MiB`）max RSS / `5,767,576 B` footprint，输出 `42`。

4. **全套回归测试与门禁（`-Dstage0=w215-stage2 -Dgenerated-partitions=4`）**：
    - `packages/compiler`：`zig build test -Doptimize=ReleaseSmall` PASS（`COMPILER_TEST=PASS`）。
    - `packages/cli`：`zig build -Doptimize=ReleaseSmall` + `zig build test -Doptimize=ReleaseSmall` PASS（`CLI_BUILD_TEST=PASS`）。
    - `packages/test`：`test-arena -Doptimize=ReleaseSafe` PASS（`TEST_ARENA=PASS`），以及 13 项 `-Doptimize=ReleaseSmall` 套件（`test-ownership-contracts`、`test-loop-string-copy`、`test-midend-opt`、`test-filter-traces`、`test-map-traces`、`test-tagged-union`、`test-rx-runtime`、`test-expression-bindings`、`test-map-set`、`test-reduce-floating` 381/381、`test-verification` 74 + 8 tests & 31 CLI、`test-semantic-cache`、`test-module-generation`）全部 PASS（`PACKAGES_TEST_SUITE=PASS`）。
    - 门禁：`REPO_RULES=PASS`、`AUDIT=PASS POW=EXEMPT(diagnosis)`。

## 3. 下一步重点（Wave 216）

- **`03d_solver_done` 剩余 `~210 MB` 瞬态差值**（`213 -> 426 MB`）与端到端 `zray -> bin` 全冷耗时（`bin/zxc-bootstrap` `68.7s` / `calc.zx` `4.32s`）及冷峰值 RSS 削减；待端到端冷自举出现大幅跃升时执行一次 Tier 2 按位不动点全验与 `stage0` 晋升。
