# Wave 168 收口记录（Tier 1 · 纯诊断优化波 · `Stage 2C` `S2-C2a` 完结）

> 基线：`dabea909e`（`S2-C1`）· 固定 `stage0`：`stage2b-clean-stage2/bin/zxc-bootstrap`（`12.39 MB`）· 零 Zig 旁路、零 `worktree`、零 `mutable_opaque` 新增。

## 1. 本波完成内容（`Stage 2C` `S2-C2a`）

1. **`@branchHint(.cold)` 与 `.ptr[@intCast(...)]` 单检查生成（`genz/src/{node.zig,ast/rows/expressions.d.zx,printer/*,analysis/intrinsics/*}`）**
    - `genz/node.zig`、`expressions.d.zx`、`printer/model/token.zx`、`printer/text/token/names*`、`printer/expression/builtin.zx` 按序对齐 `HasField`/`HasDecl`/`BranchHint`。
    - `analysis/intrinsics/guard/failure.zx` 在越界失败分支首条语句前置 `@branchHint(.cold);`。
    - `analysis/intrinsics/index/value.zx` 通过 `.ptr` 投射下标 `values.ptr[@intCast(position)]`，消除守卫后重复切片边界检查。
2. **`core/src/error_effects/` `u64` 位图格推导与 `proven_bounds` 精准剔除**
    - `error_effects/{const,materialize,model,source,initial,walk,finish,side_effects,contracts}.zx` 与 `collect/*` / `functions/*` 使用 `u64` 内置错误位图（匹配 `std:integer` `orBits`/`andBits`）+ 自定义错误名集合，按 Tarjan SCC 合并、单次物化。
    - `expression/{intrinsic,visit}.zx` 在 `proven_bounds[index] == true` 时跳过 `bit_index_out_of_bounds`。
    - `core/src/root.zig` 对齐 `.proven_bounds = null`。
3. **支配区间与循环归纳变量 BCE（`genz/src/analysis/bounds/*`）与双路接线**
    - 新增 `bounds/{model,unsigned,same_key,remap_key,key,extract,check,push_expr,push_block,push_cond,push_facts,push_checkpoint,step_block,step_branch_expr,step_expr,prove}.zx`：显式栈支配序分析（`has_index` 零开销短路、无符号 `< len` / `<= len - 1` / `> 0` / Early-Exit 德摩根 `>= len` / 常量字面量、`Scope`/`Conditional`/`LogicalAnd`/`LogicalOr`/`Iteration` 支配压栈与检查点 `pop`）。
    - 优化 `bounds/prove.zx` 栈唯一性：以 `WalkState.delta` + `delta_pos` 与就地 `pop` 消除 `stepBlock`/`stepExpr`/`stepBranchExpr` 按值传入 `state` 引起的栈 COW 复制，彻底消除了 `05a_facts_done` 的 `+93 MB` 峰值抬升（`625 MB -> 532 MB`，`+0 MB` 额外 RSS）。
    - 同时接线至直接下标（`expressions/evaluate/*` & `expressions/read/*`）与字段嵌套投影下标（`access/projection/*` & `expressions/read/{raw_projection,path,member,emit_index}.zx`）。

## 2. 验证、指标与门禁结果

- **构建与自举验证（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `stage1` `smoke_stage1.py --timeout 30`：`STAGE1_SMOKE=PASS`（`wall = 8.69s`、`max_rss = 541 MB`、`bin = 12.49 MB`）。
    - clean 4 分区 `s2c2a-stage2` 全量 3,817 函数文件 / 3,841 生成文件零错误编译通过；`smoke_stage1.py --bin s2c2a-stage2/bin/zxc-bootstrap`：**`STAGE1_SMOKE=PASS`**，**`wall = 8.61s`**、**`max_rss = 533 MB`**（`-1 MB` vs `S2-C1` `534 MB`）、**`bin = 11.44 MB`**（较 `S2-C1` `11.63 MB` 再降 **`-0.19 MB`**，较固定 `stage0` `12.39 MB` 累计缩小 **`-0.95 MB`**，较 `S2-C3` `12.43 MB` 缩小 **`-0.99 MB / -8.0%`**）。
    - `s2c2a-stage2` 冷跑 `ZXC_PROFILE=1`（`main.json`）：总耗时 **`7,294 ms`**、`max_rss = 532 MB`（`03_infer = 2,991 ms`、`05a_facts = 354 ms / +0 MB RSS`、`05c_uniqueness = 2,136 ms`、`06b_funcs = 796 ms`、`emit = 3,451 ms`、`write = 326 ms`）。
- **测试矩阵**：
    - 新增 `packages/test/tests/ir/s2c2_bce_effects_test.zig` 接入 `packages/test/build.zig`（`midend-opt-bce`）：覆盖 `while` 归纳、合取守卫、early-exit、`> 0`、静态列表字面量、嵌套投影 `in.items[s.i].value`、3 类负例及 SIMD `@Vector`/`@splat`/`@reduce` 加乘。
    - `packages/compiler` `zig build test` PASS；`packages/test` Batch 1（`test-midend-opt` / `test-contracts` / `test-type-validation` / `test-persistent-cache` / `test-semantic-cache` / `test-library-link`）、Batch 2（`test-arena` / `test-verification`）、Batch 3（`test-rx-runtime`）全绿。
- **审计与规则门禁**：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`：`AUDIT=PASS POW=EXEMPT(diagnosis)`，`PROD_ZIG +6 -4 NET=+2`，`SEED_NET=+0`，`EFF_RX_ZX=+221`（`unref=0`, `micro_wrap=0`），`ptrCast=+0`, `bad_mem=0`, `zig_imp=0`, `std_opaque=0`, `commit_fn=+0`, `cg_store=+0`, `op_switch=+0`, `entries=+0`, `diff_check=ok`, `extra_wt=0`, `serve_procs=0`, `zig_procs=0`。
    - `check_repo_rules.py --files --base HEAD --check-serve`：`REPO_RULES=PASS`；`git diff --check` 无输出。
