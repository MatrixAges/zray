# Plan 631 — `MVS-6b`: Benchmark `mut` Migration & Isolated Perf Verification

> 严格遵守 `AR-31`（本波仅改 `skills/blood-as-teacher/zray_bench/rows/` 与计划/文档，不改动编译器、`genz` 或生产 Zig，`PROD_ZIG: +0 -0`）；全部子代理均 `Model="Gemini Hydrogen (High)"`、`Workspace="inherit"`、`--owns` 严格互斥、严禁子代理跑 `zig build`、完成后立即清理。

## 并发执行轨道（严格互斥 `--owns`）

- [x] **轨道 A (`--owns skills/blood-as-teacher/zray_bench/rows/{nested_map_vec_mut,map_count_words,interner_100k}.zx`) — Map `mut` 写法迁移**：
    - [x] 按 `.zig-cache/verification-tmp/mvs6b_bench.patch` 迁移 `nested_map_vec_mut.zx`（`mut bucket = s.m.get(k) ?? []`、`bucket[0] = ...`、二轮 `mut v = s.m.get(key) ?? []` + `bucketSig(v)`）、`map_count_words.zx`（`mut count = s.m.get(w) ?? 0; count += 1`）与 `interner_100k.zx`（`mut id = st.m.get(key) ?? next_id; st.s += id`），保持精确校验和。
    - [x] 对自管文件运行 `./zig-out/bin/zxc format --write`、`./zig-out/bin/zxc lint` 与 `git diff --check`。

- [x] **轨道 B (`--owns skills/blood-as-teacher/zray_bench/rows/forest_lru.zx`) — `forest_lru` 节点 `mut` 投影 + `copy(in.backing.slice(...))`**：
    - [x] 按 `.zig-cache/verification-tmp/mvs6b_bench.patch` 将双向链表与节点投影迁为自然 `mut`（`mut ev`, `mut prev_node`, `mut next_node`, `mut cur`, `mut p`, `mut n`, `mut relink`, `mut oh`, `mut hit`）。
    - [x] 将 miss 路径 10 行逐字节复制循环替换为 `const payload = copy(in.backing.slice(entry.off, entry.off + plen))`（驱逐处继续保持 `payload: []` 与精确校验和）。
    - [x] 对自管文件运行 `./zig-out/bin/zxc format --write`、`./zig-out/bin/zxc lint` 与 `git diff --check`。

- [x] **轨道 C (`--owns skills/blood-as-teacher/zray_bench/rows/{build_ast,build_ast_node}.zx`) — AST `mut` 递归构树**：
    - [x] 按 `.zig-cache/verification-tmp/build_ast_node.zx` 与 `mvs6b_bench.patch` 新建 `build_ast_node.zx`（`export default function buildAstNode(mut nodes: AstNode[], mut rng: u64, budget: u64): u32`，省略内层 `mut` 递归转发）并在 `build_ast.zx` 改为直接调用 `buildAstNode(mut s.nodes, mut s.rng, in.tree_size)`，删除手写 `Frame[]` 状态机（注：非 `mut` 自递归函数 `eval_ast.zx` 按 `SKILL.md` 规范保持 `(in: Input): Output` 签名）。
    - [x] 对自管文件运行 `./zig-out/bin/zxc format --write`、`./zig-out/bin/zxc lint` 与 `git diff --check`。

## 串行验收与收口（主控执行）

- [x] 3 轨完成后立即 `kill` 清理全部子代理（`manage_subagents(Action="list")` 归零）；检查 `zxc format --check` 与 `zxc lint` 对 6 个变更文件全部 0 报错。
- [x] 清空 `tmp/blood-as-teacher-lab/zray_src`，生成 Zig 并核实 `forest_lru` 含 `zx.drop(` 且 `nested_map_vec_mut`/`map_count_words`/`interner_100k` 含 `getOrPutDefaultPtr`/`getOrPutDefaultEntry`。
- [x] 在独立空载环境下运行 `run_bench.py --zxc /Users/xwd/Documents/MatrixAges/zxc/zig-out/bin/zxc --only nested_map_vec_mut,alloc_churn_mixed,map_insert_u64,str_push,forest_lru_64x64,interner_100k,map_count_words,ast_enum_fold`，确认 `failures=0`、`checksum_mismatches=0`、`golden_mismatches=0`，并记录 8 项耗时、峰值 RSS 与二进制大小/符号数对比 Blood 数据。
- [x] 删除已应用的 `.zig-cache/verification-tmp/{mvs6b_bench.patch,build_ast_node.zx}` 并从 `.cleanup-keep` 移除对应两行；运行 `test_repo_rules.py`、`check_repo_rules.py`、`git diff --check`，勾选 `plan-631.md`，编写 `wave-631.md`，更新 `HANDOFF.md`，通过 `audit_wave.py --base HEAD --diagnosis-gate --check-serve`（`AUDIT=PASS`，`PROD_ZIG: +0 -0`），全量提交并推送 `origin master`。
