# Plan 720 — `KIT-7`（`Tape` 随机属性差分对拍、时间旅行与节点池零泄漏验证、四方基准回执固化及 `SKILL.md` 全景索引收口 `KIT-1..7`）

## 1. 目标与边界

对照 `docs/todos_self_hosted.md` 与 `docs/zx_kit_data_structures_plan.md` §`KIT-7`（前置 `KIT-6` `[x]` 已于 `a4bdf2486` 收口），完成 `packages/kit` 全量 6 大领域 37 类数据结构的随机属性差分对拍、时间旅行不变量与分配器级零泄漏验证、四方基准回执固化及 `SKILL.md` 索引闭环（严禁触碰 `packages/website/`，不改动编译器/`genz`）：

1. **轨 A（37 类 `Tape` 随机属性差分对拍 + 时间旅行节点池零泄漏 + `SCRUB+GUARD` / `CountingAllocator` / `FailingAllocator` OOM 零泄漏）**：
    - 基于 `packages/test/src/verify/`（`BT-7` 纯 ZX `Tape`、`DiffReport`、`ReachTracker`、`MutationReport`、`ShortLex` 缩减与 `bt1_` 重放令牌）在 `packages/test/tests/kit/property/suite/` 构建纯 ZX 模块化属性对拍套件（单文件严格 `<= 360` 行、零注释、全通过 `zxc format --check` 与 `zxc lint --no-comments`），覆盖全部 37 类结构：
        - **域 I（10 类）**：`LinkedList`、`Deque`、`CircularBuffer`、`LruCache`（条数+字节双限不变量）、`LinkedHashMap`、`MinHeap`/`MaxHeap`/`IndexedHeap`（`updatePriority`/`remove` 单调性）、`TopK`、`MultiMap`、`MultiSet`（多重交并差恒等式）、`BiMap`（冲突双表原子覆写双射不变量）。
        - **域 II + III（11 类）**：`OrderedMap`、`OrderedSet`、`SkipList`（与 `OrderedMap` 同 `Tape` 双向对拍）、`FenwickTree`/`FenwickTreeF64`、`SegmentTree`（区间加/区间赋值/单点改 vs 朴素数组对拍）、`Matrix`/`IntMatrix`（转置幂等、乘法结合律/分配律、迹与行列式）、`DisjointSet`、`SparseSet`、`SparseMap`、`BitVector`（`rank1`/`rank0`/`select1` 逆恒等式）、`BloomFilter`（零假阴性与 `clear` 归零）。
        - **域 IV + V（10 类）**：`Trie`、`TrieMap`、`SuffixArray`（单文档/多文档朴素子串扫描对拍）、`InvertedIndex`（`AND`/`OR`/`AND_NOT` 朴素文档过滤对拍）、`SymSpell`（`damerauDistance <= max_edit` 暴力词典扫描对拍）、`FuzzyMap`（`myersDistance` Top-K 对拍）、`IntervalTree`（`stabIndices`/`overlapIndices` 暴力区间扫描对拍）、`KdTree2d`/`KdTree`、`BkTree`/`BkTreeU64`、`VpTree`（L2/L1 暴力度量扫描对拍）。
        - **域 VIa 图论（`Graph` + `CsrGraph` 核心算法簇）**：随机带权有向/无向图与 DAG 上 `dijkstra`/`dijkstraPath` vs `bellmanFord` vs 零启发 `aStar` vs Floyd-Warshall 全源最短路差分对拍、无权图 `bfs` vs `bidirBfs` 对拍、`tarjanScc` 强连通分量与双向可达闭包等价性（`comp[u] == comp[v] <=> reach[u][v] && reach[v][u]`）、DAG `topoSort` 拓扑序不变量、`weakComponents` vs `DisjointSet`、`isBipartite`、`kCore`、`pageRank` 概率和与 `louvain`。
        - **域 VIb 持久化与时间旅行（`PersistentMap`、`PersistentSet`、`PersistentVec`、`PersistentStack`、`History`）**：随机混合单步更新、`beginBatch`..`*Mut`..`commitBatch` `owner_tx` 原地批量事务、`undo`、`redo`、`jumpTo` 任意步跳转及回退后分叉覆写（即时释放 `commit`/`clearHistory` 返回的淘汰快照），每步与影子真值快照逐项比对，收尾释放全部快照后断言 `live_nodes == 0` / `live_branches == 0 && live_leaves == 0`。
    - 在 `packages/test/tests/kit/property/property_test.ts` 中串联：（1）`main.rx` 全量 37 标签 `ReachTracker`、故障注入变异捕获、`--replay bt1_...` 重放及 `ZXC_RT_SCRUB=1 ZXC_RT_GUARD=1` 执行；（2）`core.rx` 纯值入口经 `zig test` 驱动在正常与 `ZXC_RT_SCRUB=1 ZXC_RT_GUARD=1` 两种模式下校验 `CountingAllocator`（`live_bytes == 0`）与 `std.testing.FailingAllocator` 逐分配点 OOM 注入（`fail_index = 0..N` 直至成功，全程零内存泄漏）；在 `packages/test/build.zig` 注册 `test-kit-property` 并挂入 `test_step`。
2. **轨 B（四方基准回执 `kit_4way_baseline.json`、`benchmarks/README.md` 同步、`packages/kit` 全包格式/语义 Lint 校验与 `SKILL.md` 全景索引）**：
    - 基于 `a4bdf2486` 空闲隔离实测的 `.zig-cache/verification-tmp/kit-bench-719/results.json` 生成符合 `scripts/bench_receipts.py` Schema v1 且通过 `--privacy-check` 的 `benchmarks/receipts/kit_4way_baseline.json`（覆盖全部 37 项 `zray_fast` / `blood` / `zig` 耗时、RSS 与一致校验和），在 `benchmarks/README.md` 增加 `kit_4way_baseline` 锚点并运行 `scripts/bench_receipts.py --render` 与 `--validate --privacy-check --check --check-stale`。
    - 对 `packages/kit` 全包确认 `zxc format --check`、`zxc lint --no-comments packages/kit` 与 `zxc lint --semantic --no-comments packages/kit/src/index.zx`（零注释、单文件 `<= 360` 行、6 条 Barrel 规则、`unref == 0`）。
    - 在根 `SKILL.md` §2.10 标准库章节后新增 `packages/kit` 6 大领域 37 类高级数据结构、图论与持久化时间旅行库全景索引（严禁触碰 `packages/website/`）。

## 2. 严格互斥并发轨道（2 轨 `Gemini Helium (XHigh)`，`Workspace="inherit"`）

- 两条轨道 `--owns` 路径 100% 物理互斥，严禁越界读写修改，严禁任何子代理运行 `zig build` 或无路径 `zxc format --write`。

### 轨道清单

- [x] **轨 A（`KIT-7` 37 类纯 ZX `Tape` 随机属性差分对拍、时间旅行零泄漏与 `SCRUB+GUARD`/`CountingAllocator`/`FailingAllocator` 验证）**
    - `--owns`:
        - `packages/test/tests/kit/property/`
        - `packages/test/build.zig`
- [x] **轨 B（`KIT-7` 四方基准回执 `kit_4way_baseline.json`、`benchmarks/README.md` 同步、`packages/kit` 静态校验与 `SKILL.md` 全景索引）**
    - `--owns`:
        - `benchmarks/receipts/kit_4way_baseline.json`
        - `benchmarks/README.md`
        - `SKILL.md`

## 3. 串行集成与验收步骤（主控执行）

- [x] 主控回收并清理 2 个子代理会话（`manage_subagents(Action="kill", ...)`）。
- [x] 主控串行运行 `test-kit-property`（覆盖正常模式、`ZXC_RT_SCRUB=1 ZXC_RT_GUARD=1`、`CountingAllocator` 与 `FailingAllocator` OOM 零泄漏）、既有 `7/7` `test-kit-*`、`python3 scripts/bench_receipts.py --validate --privacy-check --check --check-stale`、`python3 -m unittest scripts/test_bench_receipts.py`、`zxc format --check packages/kit` 与 `zxc lint --semantic --no-comments packages/kit/src/index.zx`。
- [x] 勾选 `docs/todos_self_hosted.md` 中 `[x] KIT-7` 与父项 `[x] KIT-1..7`，更新 `plan-720.md`、`wave-720.md` 与 `HANDOFF.md`，运行 `check_repo_rules.py` 与 `audit_wave.py --base HEAD --diagnosis-gate --check-serve`，全量提交并推送 `origin/master`。
