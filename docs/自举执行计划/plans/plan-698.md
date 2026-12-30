# Plan 698 — `KIT-3`: 域 II 有序树、跳表、区间聚合与稠密矩阵（6 类 + 单测 + 四方基准）

> 对照 [todos_self_hosted.md](../../todos_self_hosted.md) `KIT-3`（前置：`KIT-2` `4c1e93375` `[x]`）。
> 设计决策：遵循 `LG-1..4` 铁律 3（泛型模板内裸类型参数禁 `<`/`>`/`==`，且 `KIT-3` 零新编译器语法），`OrderedMap<V>`、`OrderedSet`、`SkipList<V>` 采用 `i64` 有序键 + 泛型载荷 `<V>`；B-Tree（`B = 8`，`max_keys = 15`，`min_keys = 7`，`max_children = 16`）与 SkipList（`max_level = 16`）统一使用扁平 stride 数组（禁止在 `List` 元素内嵌套原地改写 `FixedArray`）。
> 红线：`packages/kit` **100% 纯 `.zx`**（零 `.zig`/`.d.zx`/`zig:*`/`memory.*`/注释/分号，单文件 `<= 360L`，建议 `<= 180L`，6 条 Barrel 规则）；**严禁触碰 `packages/website/`** 与 `packages/compiler`/`packages/genz`；遇真实编译器 bug 停下交回规划。

## 并发执行轨道（3 轨严格互斥，`Gemini Helium (XHigh)`，`Workspace="inherit"`）

- **轨道 3A（`KIT-3 Ordered Trees Author`）**
    - `--owns`: `packages/kit/src/{ordered_map,ordered_set,skip_list}/`
    - [x] `OrderedMap<V>`（扁平池 `B = 8` 名次 B-Tree，含 `empty`/`get`/`put`/`deleteKey`/`lowerBound`/`upperBound`/`selectByRank`/`rankOf`/`range`/`iter`）
    - [x] `OrderedSet`（扁平池 `B = 8` 名次 B-Tree 无值池，含 `empty`/`has`/`add`/`deleteKey`/`lowerBound`/`upperBound`/`selectByRank`/`rankOf`/`range`/`iter`/`unionWith`/`intersectWith`/`diffWith`）
    - [x] `SkipList<V>`（扁平池多层 `span` 计数 + splitmix64 `p = 1/4` 层高，含 `empty`/`get`/`put`/`deleteKey`/`lowerBound`/`upperBound`/`selectByRank`/`rankOf`/`range`/`iter`）

- **轨道 3B（`KIT-3 Range & Matrix Author`）**
    - `--owns`: `packages/kit/src/{fenwick_tree,segment_tree,matrix}/`
    - [x] `FenwickTree` & `FenwickTreeF64`（`O(N)` `fromValues`、`add`/`set`/`prefixSum`/`rangeSum`/倍增二分 `lowerBound`）
    - [x] `SegmentTree`（AtCoder 非递归扁平懒标记区间加/赋值 + 区间和/最值，`active_len` 护垫叶）
    - [x] `Matrix` & `IntMatrix`（连续行主序、`32x32` 分块转置、`i-k-j` 乘法、`trace`/部分主元 `determinant`/`rowSlice`/`colCopy`）

- **轨道 3C（`KIT-3 Tests & 4-Way Benchmarks Author`，复用会话分 Part 1 / Part 2）**
    - `--owns`: `benchmarks/kit_4way/`, `scripts/run_kit_bench.py`, `packages/test/tests/kit/ordered/`
    - [x] Part 1：6 个 `benchmarks/kit_4way/zray/rows/*.zx`（`ordered_map_btree`, `ordered_set_rank`, `skip_list_ordered`, `fenwick_prefix`, `segment_tree_lazy`, `matrix_ikj_mul`）+ `rows/index.zx` + `dispatch.zx` + `scripts/run_kit_bench.py`（共 21 项）+ `packages/test/tests/kit/ordered/ordered_test.ts`。
    - [x] Part 2（复用 Track 3C）：补齐 `benchmarks/kit_4way/blood/kit3.blood`、`zig/kit3.zig`、`rust/kit3.rs` 及各自 `main` 分发。

## 主控集成与验收

- [x] 更新 `packages/kit/pkg.yaml`（21 项 exports）与 `packages/test/build.zig`（`test-kit-ordered`）。
- [x] 跑通 `zxc format --write`（`packages/kit/src`、`benchmarks/kit_4way/zray`）、`pnpm run format:zray:check` 与 `zxc lint --no-comments`。
- [x] 跑通 `zig build test-kit-pilot test-kit-containers test-kit-ordered -Dzxc=...`。
- [x] 空闲独立跑通 `scripts/run_kit_bench.py`（21/21 项 0 校验和偏差）及 6 个新行 `--emit-zig`。
- [x] 跑通 `audit_wave.py --base HEAD --wave-gate --check-serve`、`check_repo_rules.py`、`git diff --check`，勾选 `[x] KIT-3`、写 `wave-698.md`、更新 `HANDOFF.md` 并全量提交推送。
