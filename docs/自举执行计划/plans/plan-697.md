# Plan 697 — `KIT-2`: 域 I 其余 6 类容器与域 III 5 类紧凑结构（11 类 + 单测 + 四方基准）

> 对照 [todos_self_hosted.md](../../todos_self_hosted.md) `KIT-2`（前置：`KIT-1` `e149615b4` `[x]`）。
> 红线：`packages/kit` **100% 纯 `.zx`**（零 `.zig`/`.d.zx`/`zig:*`/`memory.*`/注释/分号，单文件 `<= 360L`，6 条 Barrel 规则）；**严禁触碰 `packages/website/`**；遇真实编译器 bug 停下交回规划。

## 并发执行轨道（3 轨严格互斥，`Gemini Helium (XHigh)`，`Workspace="inherit"`）

- **轨道 2A（`Kit Domain I Containers`）**
    - `--owns`: `packages/kit/src/{circular_buffer,linked_hash_map,top_k,multi_map,multi_set,bi_map}/`
    - [x] `CircularBuffer<T>`（定容零扩容覆写缓冲）
    - [x] `LinkedHashMap<K, V>`（严格保插入序 + 首尾弹出）
    - [x] `TopK<T>`（定容反向最小堆流式 Top-K）
    - [x] `MultiMap<K, V>`（扁平单链池）
    - [x] `MultiSet<K>`（频次多重集 + 交并差）
    - [x] `BiMap<A, B>`（双表原子一致性）

- **轨道 2B（`Kit Domain III Compact Structures`）**
    - `--owns`: `packages/kit/src/{disjoint_set,sparse_set,sparse_map,bit_vector,bloom_filter}/`
    - [x] `DisjointSet`（路径减半 + 按大小合并）
    - [x] `SparseSet`（`O(1)` 免清零 + 队列读游标）
    - [x] `SparseMap<V>`（稠密 `u32 -> V` 紧凑值列）
    - [x] `BitVector`（512-bit 块预索引 `O(1) rank`/`select`）
    - [x] `BloomFilter`（64B 单缓存行分块双哈希）

- **轨道 2C（`Kit2 Tests and 4-Way Benchmarks`，复用会话分 Part 1 / Part 2）**
    - `--owns`: `benchmarks/kit_4way/`, `scripts/run_kit_bench.py`, `packages/test/tests/kit/containers/`
    - [x] Part 1：11 个 `benchmarks/kit_4way/zray/rows/*.zx` + `rows/index.zx` + `dispatch.zx` + `scripts/run_kit_bench.py` 注册 + `packages/test/tests/kit/containers/containers_test.ts`。
    - [x] Part 2（复用 Track 2C）：补齐 `benchmarks/kit_4way/blood/kit2.blood`、`zig/kit2.zig`、`rust/kit2.rs` 及各自 `main` 分发。

## 主控集成与验收

- [x] 更新 `packages/kit/pkg.yaml`（15 项 exports）与 `packages/test/build.zig`（`test-kit-containers`）。
- [x] 跑通 `zxc lint --no-comments`、`npm run format:zray:check`、`containers_test.ts` 与 `zig build test-kit-pilot test-kit-containers`。
- [x] 空闲独立跑通 `scripts/run_kit_bench.py`（全部 15 项 0 校验和偏差）及 11 个新行 `--emit-zig`。
- [x] 跑通 `audit_wave.py --base HEAD --diagnosis-gate --check-serve`、`check_repo_rules.py`、`git diff --check`，勾选 `[x] KIT-2`、写 `wave-697.md`、更新 `HANDOFF.md` 并提交推送。
