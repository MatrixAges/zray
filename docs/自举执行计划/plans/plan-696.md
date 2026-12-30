# Plan 696 — `KIT-1`: `packages/kit` 骨架、4 类核心泛型试点与四方同构基准实验室

> 对照 [todos_self_hosted.md](../../todos_self_hosted.md) `KIT-1`（前置：`LG-1..4` `[x]`，`w694-stage3` 已晋升）。
> 红线：`packages/kit` **100% 纯 `.zx`**（零 `.zig`/`.d.zx`/`zig:*`/`memory.*`/注释、单文件 `<= 360L`、严格遵守 6 条 Barrel 规则）；**严禁触碰 `packages/website/`**；遇真实编译器/单态化 bug 停下交回规划，不在 `kit` 写扭曲规避代码。

## 并发执行轨道（3 轨严格互斥，`Gemini Helium (XHigh)`，`Workspace="inherit"`）

- **轨道 A（`Kit LinkedList and Deque`）**
    - `--owns`: `packages/kit/pkg.yaml`, `packages/kit/src/linked_list/`, `packages/kit/src/deque/`
    - [x] `packages/kit/pkg.yaml`（`name: kit`，导出 `./linked_list`、`./deque`、`./lru`、`./heap`）。
    - [x] `LinkedList<T>`：8B 紧凑热列 SoA + `values: T?[]` + `free: u32[]`，含 `empty`/`withCapacity`/`pushBack`/`pushFront`/`insertAfter`/`remove`/`popFront`/`popBack`/`moveToFront`/`moveToBack`/`get`/Barrel `Seq<T>` `iterForward`/`iterBackward`。
    - [x] `Deque<T>`：2 幂掩码环形数组，含 `ensureCapacity` 内部辅助与 `empty`/`withCapacity`/`pushBack`/`pushFront`/`popFront`/`popBack`/`get`/`peekFront`/`peekBack`/`clear`/`iter`（`Seq<T>`）。

- **轨道 B（`Kit LRU and Indexed Heap`）**
    - `--owns`: `packages/kit/src/lru/`, `packages/kit/src/heap/`
    - [x] `LruCache<K, V>`：列式 `Map<K, u32>` + 双向链表 + `keys: K?[]`/`values: V?[]` + 条数/字节双限淘汰，含内部 `unlink`/`linkHead` 与公开 `create`/`get`/`peek`/`put`/`deleteKey`/`iterMru`（`Seq<[K, V]>`）。
    - [x] 4 叉索引 `MinHeap<T>`/`MaxHeap<T>`（`IndexedHeap<T>`）：16B `HeapEntry` 热列 + `pos_by_slot` + `values: T?[]` + `free: u32[]`，确定性 `(priority, slot)` 破平局，含内部 `siftUp`/`siftDown` 与公开 `emptyMin`/`emptyMax`/`push`/`pop`/`peek`/`updatePriority`/`remove`。

- **轨道 C（`Kit Pilot Tests and 4-Way Bench`）**
    - `--owns`: `benchmarks/kit_4way/`, `scripts/run_kit_bench.py`, `packages/test/tests/kit/pilot/`
    - [x] `benchmarks/kit_4way/{zray,blood,zig,rust}/`：4 类同算法同布局同 PRNG 确定性负载（`linked_list_churn`、`deque_window`、`lru_dual_bound`、`heap_d4_update`），输出 `ROW <name> <checksum> <median_ns> <min_ns>`。
    - [x] `scripts/run_kit_bench.py`：隔离构建至 `tmp/kit-bench-lab/`，顺序 `/usr/bin/time -l` 测量、校验和一致性比对、支持 `--emit-zig` 导出生成 `.zig`。
    - [x] `packages/test/tests/kit/pilot/pilot_test.ts`：校验 `packages/kit` 全部源码 `format --check` + `lint --no-comments`，并用临时消费者工程端到端运行标量 `u64` 与结构体 `Order` 正反例断言。

## 主控集成与验收

- [x] 回收 3 个子代理，接入 `packages/test/build.zig`（`test-kit-pilot`）与 `package.json`（`format:zray*` / `lint-staged`）。
- [x] 跑通 `zxc format --write` / `zxc lint --no-comments`、`npm run format:zray:check`、`pilot_test.ts` 与 `zig build test-kit-pilot`。
- [x] （试点发现并修复）`monomorphize/{compact,check_init}.zx`、`monomorphize/run.rx` 改为先拓扑裁剪后按 `callee <= caller` 自底向上全量刷新所有保留函数的 `ownership`，并在 `project/execution/entry.zig` 刷新根 `output_ownership`，消除泛型特化改变所有权后调用方残留旧标记引发的 `contract` IR 校验报错。
- [x] 空闲独立跑通 `scripts/run_kit_bench.py`（核对多方校验和 100% 一致）及 `--emit-zig` 生成 `.zig` 诊断产物。
- [x] 跑通 `audit_wave.py --base HEAD --diagnosis-gate --check-serve`、`check_repo_rules.py`、`git diff --check`，勾选 `[x] KIT-1`、写 `wave-696.md`、更新 `HANDOFF.md` 并提交推送。
