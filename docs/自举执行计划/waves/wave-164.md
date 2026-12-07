# Wave 164：Phase B2 唯一性热路径/准备期 RSS 降峰与类型声明直写收口

- **阶段**：Carbon 诊断整改期（Phase B2：降低 `03_infer_done` / `05c_uniqueness_done` / `06_types_done` 峰值 RSS 与 `Uniqueness` 耗时，不改变外部 ABI 与生成语义）
- **基线**：`master@0d3b498f7`（固定 `stage0` 保持 `.zig-cache/verification-tmp/stage2b-p0-recovered-stage2/bin/zxc-bootstrap`）

## 1. 核心交付

1. **`Uniqueness` 并发调度、工作队列顺序与热循环消爆**：
    - `packages/genz/src/zx/uniqueness/{ahead,work,root}.zig` + `program/{driver,visits}.zig`：`Dispatch.publish` 在环形队列满或空表时早退并改单唤醒（`futexWake(..., 1)`）；`Round.Revisions` 与 `cold_memo` 解耦恢复 `settled`/`demanded` 复用；`.Settle` 无重放追踪队列逆序为自顶向下遍历（`Settle` 访问次数 `83,911 -> 64,705`）；`Intake.run` 在后台分析运行/等待且表非空时先探查 memo 命中跳过阻塞；收紧 `keptBytes` 上限 `32 MiB -> 12 MiB`。
    - `packages/genz/src/analysis/uniqueness/function/`：以二分查找替换 `levels/growth/find.zx` 线性扫描并保证 `GrowthRows` 有序；以开放定址 `Pending` 哈希查找替换 `summary/`/`demand/` 线性回扫并将 `memory.loadAtomicCell` 收敛到 `updates/pending/load.zx`；将 `carried` 紧缩为 `{ owners, rows }`、`unknowns`/`init_deps`/`seen`/`outputs` 改 `bytes.repeat`，并打平 `settle.zx`/`complete_tracked.zx` 消除循环内 COW 克隆。
2. **`UniquenessFunctionPrepare`（`order/` 与 `sites/`）45–129 MB 瞬时峰值消除**：
    - 剖析发现 `UniquenessFunctionPrepare` 单大函数在 `prepare_scratch` 瞬时峰值高达 `45–129 MB`（8 worker 并发叠高至 `~714 MB`）。
    - `packages/genz/src/analysis/uniqueness/order/`：将 `stack` 改为本地化真实 LIFO `.pop()` + 光标描述符并本地直建 `definitions` 与 SoA 图表，消除未弹出栈帧 $O(P^2)$ 与 `Definition.Input` `.with()` 拷贝；删除废弃 `initial.zx`/`sequence.zx`/`walk/setter.zx`。
    - `packages/genz/src/analysis/uniqueness/sites/`：`classify.zx` 改按 `(root, slot)` 标量归约替代 `total_slots` 阵列循环内 `ListUpdate`；`borrow_uses/solve.zx` 紧缩至有序候选集消除 $E$ 维 `ends` 复制；`publish.zx`/`trace.zx` 改为局部 LIFO 栈与单调 `.push()`，删除 `observed.zx`/`push.zx`。
3. **`06_types_done`、`analyzed.arena` 生命周期与 `ParseCache` 分块释放**：
    - `packages/genz/src/zx/types.zig`、`packages/genz/src/node/blocks.zig`、`packages/genz/src/zx/modules.zig`、`packages/genz/src/render.zig` 及 `packages/compiler/src/backends/zig/{library,output}.zig`、`output/type_shards/`：当 `file_imports == true` 时跳过未用的 `2.82 MB` `type_ast.text` 渲染并将 `AbiDefinitions` 隔离至 `abi_scratch`、将 `node_block_collect` 临时区移至 `scratch_backing`；跳过 `render_decls.zx`、`components` 与 `buckets`，改为在 Zig 侧用 64 KB 可重置 `zx.Arena` 分片输出声明文本。
    - `packages/compiler/src/zx/modules/link/source.zig`、`packages/compiler/src/rx/analysis/module_compile.zig`、`packages/compiler/src/library/root.zig`、`packages/compiler/build/shared_generation.zig`：在进入 `emit()` 前完成 `Result.compact()` 将 `analyzed.arena` 从 `165 MB` 释放压紧至 `35 MB` 独立 `page_allocator` Arena。
    - `packages/compiler/src/zx/modules/parse_cache.zig`、`packages/compiler/src/rx/analysis/project.zig`、`packages/compiler/src/rx/analysis/project/mixed/{ahead,zx}.zig`：引入 12 模块一组引用计数的 `SyntaxChunk`（`page_allocator`）及 `Zx.link`/未达 `.zx` 后即时释放，同时保留主干全核并行与 `state.scratch`/worker arena 复用避免页映射系统调用抖动。

## 2. 实测指标与门禁结果（`main.json`，`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）

| 指标                                   | 基线（`stage2b-p0-recovered-stage2`）     | 本波实测（`stage1`，零探针）           | 变化幅度                            | 门禁                |
| -------------------------------------- | ----------------------------------------- | -------------------------------------- | ----------------------------------- | ------------------- |
| `smoke_stage1.py` 峰值 RSS (`max_rss`) | `805 MB`                                  | **`651 MB`**                           | **`-154 MB`**（`-19.1%`）           | `<= 1,200 MB` PASS  |
| `03_infer_done` 峰值 / 耗时            | `535 MB` / `3,022 ms`                     | **`485 MB`** / `3,110 ms`              | **`-50 MB`**                        | `<= 12.00s` total   |
| `05c_uniqueness_done` 峰值 / 耗时      | `663 MB`（波动 `574–728 MB`）/ `4,586 ms` | **`532 MB`** / **`3,880 ms`**          | **`-131 MB`** / **`-706 ms`**       | —                   |
| `06_types_done` 峰值 / 耗时            | `804 MB` / `118 ms`                       | **`632 MB`** / **`91 ms`**             | **`-172 MB`** / `-27 ms`            | —                   |
| `emit` / `wall` / `bin`                | `6,017 ms` / `10.30s` / `12.35 MB`        | **`5,301 ms`** / `10.61s` / `12.38 MB` | **`-716 ms` emit** / `+0.03 MB` bin | `STAGE1_SMOKE=PASS` |

- **回归与规则门禁**：
    - `smoke_stage1.py --timeout 30`: `STAGE1_SMOKE=PASS`（`wall=10.61s max_rss=651MB bin=12.38MB`）。
    - `packages/compiler` `zig build test`: PASS；`packages/pkgs` build: PASS；`packages/cli` build & `-j4 test`: PASS。
    - 基于新编 `stage1`（`-Dstage0=../../packages/compiler/zig-out/bin/zxc-bootstrap`）：`test-type-validation`、`test-verification`（74 + 8 + 31 scenarios）、`test-arena`（`ReleaseSafe`）、`test-library-link` 均通过。
    - 基于固定 `stage0` 缓存：`test-rx-runtime -j4`（注：无 `-j` 并发编链 12 个重型测试目标超过 `run_bounded.py` 12 GB 进程组上限，`-j4` 串控全绿）、`store_paths_test`（16/16）、`watch_test`（1/1）均通过。
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`: `AUDIT=PASS POW=EXEMPT(diagnosis)`（`FILES_ZIG=19`, `PROD_ZIG: +804 -151 NET=+653`, `SEED_NET=+0`, `EFF_RX_ZX=+778`, `unref=0`, `bad_mem=0`, `zig_imp=0`, `std_opaque=0`）。
    - `check_repo_rules.py --files --base HEAD --check-serve`: `REPO_RULES=PASS`。
