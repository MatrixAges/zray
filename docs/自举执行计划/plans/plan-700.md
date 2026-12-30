# Plan 700 — `KIT-5`: Domain VI Graph Suite, Persistent HAMT/Vector Trie/Stack & Time-Travel History

> Corresponds to `KIT-5` in `docs/todos_self_hosted.md` and §4.6 / §6 of `docs/zx_kit_data_structures_plan.md`.
> Scope boundary: **zero** edits to `packages/website/`, `packages/compiler/`, or `packages/genz/`. `packages/kit` remains **100% pure `.zx`** (zero `.zig`, `.d.zx`, `zig:*`, `memory.*`, comments, semicolons; every `.zx` file `<= 360L`, prefer `<= 180L`; one `export default function` per `.zx` file; private helpers after it; 6 Barrel rules).
> Parallelism: 3 strictly disjoint `--owns` tracks executed via `invoke_subagent` (`Model="Gemini Helium (XHigh)"`, `Workspace="inherit"`), Part 1 -> Part 2 via `send_message` reuse. Subagents MUST NOT run `zig build`, global `zxc format --write`, or repo-root `blood`.

## Shared Acceptance Criteria

- [x] `packages/kit` has **37** subpath exports + `packages/kit/src/index.zx` root summary + updated `packages/kit/pkg.yaml`.
- [x] Zero forbidden files/imports/comments/lint errors; `format:zray:check`, `format.mjs --check`, `git diff --check`, and `audit_wave.py --base HEAD --wave-gate --check-serve` PASS (`PROD_ZIG=+0`, `SEED_NET=+0`).
- [x] All **7/7** kit test suites (`pilot`, `containers`, `ordered`, `text`, `spatial`, `graph`, `persistent`) PASS.
- [x] All **37/37** isolated benchmark workloads in `scripts/run_kit_bench.py` produce bit-identical checksums across `zray_fast`, `zray_safe`, `blood`, `zig` (`rust` skipped if `rustc` absent); `--emit-zig` succeeds for all 6 new rows.

## Track 5A — `graph` (`--owns: packages/kit/src/graph/`)

### Part 1 — Graph Container, CSR Builder & First 6 Zero-Recursion Algorithms

- [x] `model.zx` (`GraphMode`, `none_id`, `EdgeRecord`, `Graph<K, N, E>`, `CsrGraph`, `PathResult`, `TopoResult`, `SccResult`, `BipartiteResult`, `ComponentsResult`, `DijkstraResult`, `BellmanFordResult`, `LouvainResult`).
- [x] `create_directed.zx`, `create_undirected.zx`, `create_mixed.zx`, `insert_edge_core.zx`.
- [x] `add_node.zx`, `has_node.zx`, `node_id.zx`, `get_node_attr.zx`, `remove_node.zx`.
- [x] `add_edge.zx`, `add_directed_edge.zx`, `add_undirected_edge.zx`, `has_edge.zx`, `remove_edge.zx`, `out_neighbors.zx` (`Seq<u32>`).
- [x] `to_csr.zx`, `csr_from_edges.zx`.
- [x] `bfs.zx`, `dfs.zx`, `topo_sort.zx`, `weak_components.zx` (reuses `../disjoint_set`), `tarjan_scc.zx` (iterative explicit stack), `is_bipartite.zx`.

### Part 2 — Remaining 7 Algorithms & Barrel

- [x] `k_core.zx`, `bidir_bfs.zx`, `dijkstra.zx` (reuses `../heap`), `dijkstra_path.zx`, `a_star.zx` (reuses `../heap`), `bellman_ford.zx` (`1e300` sentinel), `page_rank.zx`, `louvain.zx`.
- [x] `index.zx` barrel exporting all public functions, `GraphMode`, `none_id`, and all public types.

## Track 5B — Persistent Structures & History (`--owns: packages/kit/src/{persistent_map,persistent_set,persistent_vec,persistent_stack,history}/`)

### Part 1 — 32-Way Bitmap HAMT (`persistent_map`, `persistent_set`)

- [x] `persistent_map/`: `HamtPool<K, V>`, `MapSnap`, `MapBatch`, `key_to_id` interning + bijective `mix64(key_id)` hashing, 5 power-of-2 child-block pools (`c2`, `c4`, `c8`, `c16`, `c32`) with free lists, `owner_tx` batch mutation, non-atomic DAG `rc` reclamation via explicit stack, `live_nodes` accounting, barrel `index.zx`.
- [x] `persistent_set/`: `HamtSetPool<K>`, `SetSnap`, `SetBatch`, same HAMT mechanics without value pool, barrel `index.zx`.

### Part 2 — Vector Trie, Persistent Stack & Time-Travel History

- [x] `persistent_vec/`: `VecTriePool<T>`, `VecSnap`, `VecBatch`, 32-slot dense branch & leaf pools + Clojure tail buffer, `owner_tx` batch mutation, DAG `rc` reclamation, `live_branches`/`live_leaves`, barrel `index.zx`.
- [x] `persistent_stack/`: `StackPool<T>`, `StackSnap`, singly-linked flat pool + `rc` reclamation + `live_nodes`, barrel `index.zx`.
- [x] `history/`: `History<S>`, circular `past` buffer (`max_history`), `present`, `future`, `createHistory`, `commit` (returns evicted `S[]`), `undo`, `redo`, `jumpTo`, `clearHistory` (returns all `past`/`future` `S[]`), `canUndo`, `canRedo`, `timelineLength`, barrel `index.zx`.

## Track 5C — Benchmarks & Test Suites (`--owns: benchmarks/kit_4way/, scripts/run_kit_bench.py, packages/test/tests/kit/{graph,persistent}/`)

### Part 1 — 6 Zray Rows, Runner Update & Two Node Test Suites

- [x] Add `rows/{graph_csr_algos,persistent_map_hamt,persistent_set_hamt,persistent_vec_trie,persistent_stack_share,history_time_travel}.zx`.
- [x] Update `rows/index.zx`, `dispatch.zx`, and `scripts/run_kit_bench.py` (37 total rows).
- [x] Create `packages/test/tests/kit/graph/graph_test.ts` (all 13 algos + dynamic `Graph` ops).
- [x] Create `packages/test/tests/kit/persistent/persistent_test.ts` (all 4 persistent containers + `History`, including 500-step batch drag and 10,000-cycle zero-leak plateau asserting `live_nodes == 0`, `live_branches == 0`, `live_leaves == 0` after releasing all snaps).

### Part 2 — Blood / Zig / Rust 4-Way Parity Ports

- [x] `benchmarks/kit_4way/blood/kit5.blood` + wire into `main.blood`.
- [x] `benchmarks/kit_4way/zig/kit5.zig` + wire into `main.zig`.
- [x] `benchmarks/kit_4way/rust/kit5.rs` + wire into `main.rs`.

## Integration & Verification (Main Controller)

- [x] Kill all 3 subagents after Part 2 completes.
- [x] Create `packages/kit/src/index.zx` summarizing all 37 modules' distinct public types + `GraphMode` + `Metric`.
- [x] Update `packages/kit/pkg.yaml` (`'.': 'src/index.zx'` + all 37 subpath exports) and `packages/test/build.zig` (`test-kit-graph`, `test-kit-persistent`).
- [x] Format & lint `packages/kit/src` and `benchmarks/kit_4way/zray`.
- [x] Run all 7 kit test suites (14/14 tests) via `scripts/run_bounded.py`.
- [x] Run idle 37-workload `scripts/run_kit_bench.py` + `--emit-zig` on the 6 new rows.
- [x] Update `docs/todos_self_hosted.md` (`[x] KIT-5`), write `docs/自举执行计划/waves/wave-700.md`, update `HANDOFF.md` to `KIT-6`, audit, commit (ASCII-only), push `origin/master`.
