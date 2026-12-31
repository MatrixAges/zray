# Plan 699 — `KIT-4`: 域 IV 文本/检索（6 类）与域 V 空间/度量树（4 类）+ 单测 + 四方基准

> 对照 [todos_self_hosted.md](../../todos_self_hosted.md) `KIT-4`（前置：`KIT-3` `883552ee4` `[x]`）。
> 红线：`packages/kit` **100% 纯 `.zx`**（零 `.zig`/`.d.zx`/`zig:*`/`memory.*`/注释/分号，单文件 `<= 360L`，建议 `<= 180L`，6 条 Barrel 规则）；**严禁触碰 `packages/website/`** 与 `packages/compiler`/`packages/genz`；**严禁在仓根运行 `blood`**（避免生成 `.blood/` 缓存，已加入 `.gitignore`）；遇真实编译器 bug 停下交回规划。

## 并发执行轨道（3 轨严格互斥，`Gemini Helium (XHigh)`，`Workspace="inherit"`，各分 Part 1 / Part 2 复用会话）

- **轨道 4A（`KIT-4 Text Index Author`）**
    - `--owns`: `packages/kit/src/{trie,trie_map,suffix_array,inverted_index}/`
    - [x] Part 1：`Trie`（扁平压缩 Radix Trie，字典序 `wordsWithPrefix: Seq<string>`）、`TrieMap<V>`（带 `values: V?[]` + `free_vals: u32[]`、`entriesWithPrefix: Seq<[string, V]>`）
    - [x] Part 2（复用）：`SuffixArray`（倍增双遍基数桶排 + Kasai LCP + 多文档 `0x00` 边界隔离）、`InvertedIndex<T>`（扁平去重有序 `postings: u32[]` + 稀有词优先跳跃求交）

- **轨道 4B（`KIT-4 Fuzzy & Spatial Trees Author`）**
    - `--owns`: `packages/kit/src/{symspell,fuzzy_map,interval_tree,kd_tree,bk_tree,vp_tree}/`
    - [x] Part 1：`SymSpell`（UTF-8 安全删字表 + OSA/Damerau-Levenshtein 3 行滚动校验）、`FuzzyMap<V>`（精确快路径 + 3-gram 倒排 + Myers 位并行编辑距离）、`IntervalTree<T>`（零递归平衡区间树 + `stab`/`overlap`）
    - [x] Part 2（复用）：`KdTree2d<T>` & `KdTree<T>`（迭代 Quickselect 中位数 + 零递归近邻/范围剪枝）、`BkTree<T>` & `BkTreeU64<T>`（编辑距离与单指令汉明距离）、`VpTree<T>`（L2/L1/Cosine 优势点树 + 三角不等式剪枝）

- **轨道 4C（`KIT-4 Tests & 4-Way Benchmarks Author`）**
    - `--owns`: `benchmarks/kit_4way/`, `scripts/run_kit_bench.py`, `packages/test/tests/kit/{text,spatial}/`
    - [x] Part 1：10 个 `benchmarks/kit_4way/zray/rows/*.zx`（`trie_radix_prefix`, `trie_map_lookup`, `suffix_array_lcp`, `inverted_index_gallop`, `symspell_lookup`, `fuzzy_map_myers`, `interval_tree_stab`, `kd_tree_knn`, `bk_tree_hamming`, `vp_tree_metric`）+ `rows/index.zx` + `dispatch.zx` + `scripts/run_kit_bench.py`（共 31 项）+ `text_test.ts` + `spatial_test.ts`
    - [x] Part 2（复用）：补齐 `benchmarks/kit_4way/blood/kit4.blood`、`zig/kit4.zig`、`rust/kit4.rs` 及各自 `main` 分发

## 主控集成与验收

- [x] 更新 `packages/kit/pkg.yaml`（31 项 exports）与 `packages/test/build.zig`（`test-kit-text`, `test-kit-spatial`）。
- [x] 跑通 `zxc format --write`、`pnpm run format:zray:check` 与 `zxc lint --no-comments`。
- [x] 跑通 `zig build test-kit-pilot test-kit-containers test-kit-ordered test-kit-text test-kit-spatial -Dzxc=...`。
- [x] 空闲独立跑通 `scripts/run_kit_bench.py`（31/31 项 0 校验和偏差）及 10 个新行 `--emit-zig`。
- [x] 跑通 `audit_wave.py --base HEAD --wave-gate --check-serve`、`check_repo_rules.py`、`git diff --check`，勾选 `[x] KIT-4`、写 `wave-699.md`、更新 `HANDOFF.md` 并全量提交推送。
