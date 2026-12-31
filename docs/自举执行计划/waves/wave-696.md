# Wave 696 — `KIT-1`: `packages/kit` 4 类核心泛型试点、四方同构基准实验室与单态化所有权刷新修复

- **结论**：按 [plan-696.md](../plans/plan-696.md) 完成 `KIT-1`：交付 `packages/kit` 51 个纯 `.zx` 文件（零 `.zig`/`.d.zx`/`zig:*`/注释）覆盖 `LinkedList<T>`、`Deque<T>`、`LruCache<K, V>` 与 4 叉索引 `MinHeap<T>`/`MaxHeap<T>`，打通 `test-kit-pilot` 端到端标量/结构体单测与 `zray`/`Blood`/`Zig`/`Rust`（主机未装 `rustc` 跳过）四方基准实验室及 `--emit-zig`；并从第一性原理修复单态化后调用方与纯 `.zx` 根 `ownership` 未刷新的编译器 bug（零触碰 `packages/website/`）。
- **Metrics**：`pilot_test=2/2 PASS` | `compiler test + 5 suites=PASS (4m01s)` | `kit_4way: 0 checksum mismatches` (`linked_list_churn` 1.663ms `1.18x` Blood/`1.68x` Zig, `deque_window` 2.000ms `1.50x`/`1.63x`, `lru_dual_bound` 2.184ms `1.03x`/`0.87x`, `heap_d4_update` 1.795ms `0.92x`/`1.02x`; RSS `2.00–2.33 MiB`) | `AUDIT=PASS (EFF_RX_ZX=+708, PROD_ZIG=+9, SEED_NET=+0)` | `REPO_RULES=PASS`
- **核心改动**：
    - `packages/kit/pkg.yaml` 与 `packages/kit/src/{linked_list,deque,lru,heap}/`（51 `.zx`）：8B 热列 SoA `LinkedList<T>`（Barrel `Seq<T>`）、2 幂掩码 `Deque<T>`、条数+字节双限 `LruCache<K, V>`（Barrel `Seq<[K, V]>`）与 4 叉索引 `MinHeap<T>`/`MaxHeap<T>`（`deque/clear.zx` 直接在 `loop` 内清零 `dq.items`）。
    - `packages/compiler/src/zx/modules/monomorphize/{compact,check_init}.zx`、`run.rx` 与 `project/execution/entry.zig`：先拓扑裁剪再按 `callee <= caller` 自底向上全量刷新所有保留函数及纯 `.zx` 根的 `ownership`/`output_ownership`，根除泛型特化改变所有权引发的 `contract` IR 校验报错。
    - `benchmarks/kit_4way/{zray,blood,zig,rust}/`、`scripts/run_kit_bench.py` 与 `packages/test/tests/kit/pilot/pilot_test.ts`：对齐 4 类确定性负载（Zig LRU 采用 `AutoArrayHashMapUnmanaged` + `swapRemove` 消除墓碑退化），接入 `packages/test/build.zig`（`test-kit-pilot`）与 `package.json`。
    - `docs/todos_self_hosted.md`：勾选 `[x] KIT-1`，登记 `DX-108`（独立 `zxc lint --semantic packages/kit/src/lru/iter_mru.zx` 泛型 `Seq<[K, V]>` 模板 `IrValidation` 报错）。
- **Diff 摘要**：`packages/kit/`（52 文件）+ `benchmarks/kit_4way/` + `scripts/run_kit_bench.py` + `pilot_test.ts` + 4 个编译器文件；`packages/website/` 未改，下一步规划 `KIT-2`。
