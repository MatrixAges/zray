# Plan 719 — `KIT-6Q`（元组 `recordResult` 与 `MutProject` 零分配循环内联、跨 `Scope` 借用指针透传消除大结构体值拷贝、`zx.Arena` 懒初始化/零写早退与 `64B` 缓存行最小容量对齐）

## 1. 背景与第一性原理根因

基于 `.zig-cache/verification-tmp/kit-bench-718/zray_src/.zxc/build/modules/` 对剩余 `KIT-6` 延迟离群项（`interval_tree_stab`、`ordered_set_rank`、`segment_tree_lazy`、`inverted_index_gallop`、`trie_radix_prefix`、`trie_map_lookup`、`fuzzy_map_myers`、`bk_tree_hamming`、`persistent_vec_trie`、`history_time_travel`）生成 `.zig` 的逐模块解剖，定位 3 类通用 `genz` 代码生成短板（严守 `AR-31`：零改动 `packages/kit/` 与 `packages/website/`，`EmitState`/`LowerState` 零膨胀，`PROD_ZIG=0`）：

1. **短板 1（`entry/{const,record_result,inlined}.zx` 元组返回拒收、`MutProject` 历史遗留硬拦截与 `maximum_inline_helper_calls = 3` 魔法数）**：
    - `record_result.zx` 仅放行 `Kind.Object` 而拒收全部 `Kind.Tuple` 小元组返回，导致 `inverted_index/gallop_find.zx`（`-> [bool, u64]`，65L 零分配）与 `trie/find_child.zx` / `trie_map/find_child.zx`（`-> [u32, u32]`，45L 零分配）在最内层循环每次跨模块外调。
    - `entry/inlined.zx:161` 仍保留早期防 `pushExclusive` 爆炸遗留的 `ExpressionKind.MutProject => false`，导致 `ordered_set_rank`/`ordered_map_btree`（17 个）、`segment_tree_lazy`（6 个）、`persistent_vec_trie`/`history_time_travel`（10 个，最小仅 7L）含下标切片字段投影的 100% 零分配 `mut` 叶子/小循环函数被一刀切禁止内联；同时移除 `entry/const.zx` 中 arbitrary 魔法数 `maximum_inline_helper_calls = 3`（延续 `DX-123` 统一由 `!scan.has_call_alloc && !scan.has_direct_alloc` 语义判据守卫，100% 保持含分配的 `MVS-6` `AstState` 构建器与 `cz1`/`MVS-5` 不强制内联）。
2. **短板 2（`scope/bindings` 与 `statements/emit` 未透传 `*const` 借用指针，触发 `const v3 = v0.*;` 大结构体整份值拷贝）**：
    - 在 `interval_tree_stab`（`mod_jgagv2uo`/`mod_04s8dhdy`）等内联查询链路中，外层已生成零拷贝指针借用 `const v0 = &in.@"0";`（`borrowed_symbols[v0] == true`），但内联子函数 `Scope` 绑定 `v3 = v0`（`is_ref == true`、`has_borrow == false`、`sym_in_state == true`）在 `alias_candidate.zx:180` 落入 `_ => !sym_in_state && !src_in_state` 被拒，退化为每次查询整份解引用拷贝 160B 大结构体 `const v3 = v0.*;`（7,000 次查询累计拷贝 >1.1 MB）；顶层 `const b = a`（`field_borrow_plan.zx` `fields.is_empty`）亦有同样断链。
3. **短板 3（`zx.Arena` `large_cache` 栈清零、未触碰 `deinit` / 内联缓冲 `rewindRetainingCapacity` 冗余写与 `u32[]` 半缓存行初始容量）**：
    - `Arena.init` 每次在栈上清零 88B `large_cache`（如 `fuzzy_map_myers` `myersDistance` `len <= 64` 快路径数万次调用从不使用 `zx_scratch_arena`），`Arena.deinit` 对完全未触碰的 Arena 仍读原子标志并循环扫 11 槽 `clearLargeCache`，`rewindRetainingCapacity` 在 `self.first == null`（占 `interval_tree_stab`/`bk_tree_hamming`/`fuzzy_map_myers` 等 `<= 1024B` `inline_buf` 查询循环的 100%）时每轮冗余清零 64B `free_heads` + `current`/`end`。
    - `growth/declarations/reserve_capacity.zx` 对 `2B` `u16` 元素仅给 `min_cap = 8`（`16B`，仅占 `zx.Arena` `sizeClass 0 = 32B` 最小槽位一半）；对 `4B` `u32` 元素保持 `min_cap = 8`（`32B`，精确贴合 `sizeClass 0` 且避免 `ordered_map_btree`/`ordered_set_rank` 短期 `u32[]` 路径槽位翻倍越过 `1.50x` RSS 线），对 `< 4B` 非单字节元素按 `32B` `sizeClass 0` 槽位下界（`elem_size == 1 ? 64 : (elem_size != 0 && elem_size < 4 ? 32 / elem_size : 8)`）对齐。

## 2. 严格互斥并发轨道（3 轨 `Gemini Helium (XHigh)`，`Workspace="inherit"`）

- **跨轨共享辅助归属**：
    - `@/analysis/ir` `unwrapScopes`：既有只读共享模块（零修改），由轨 B 直接导入复用。
    - 三条轨道 `--owns` 文件集合 100% 物理互斥，严禁越界编辑，严禁任何子代理运行 `zig build` 或无路径 `zxc format --write`。

### 轨道清单

- [x] **轨 A（`KIT-6Q` ① `recordResult` 支持 `Kind.Tuple`、解除零分配 `MutProject` 硬阻断与移除 `maximum_inline_helper_calls` 魔法数）**
    - `--owns`:
        - `packages/genz/src/analysis/entry/const.zx`
        - `packages/genz/src/analysis/entry/record_result.zx`
        - `packages/genz/src/analysis/entry/inlined.zx`
        - `packages/test/tests/ownership/mut_lowering_test.zig`
- [x] **轨 B（`KIT-6Q` ② `Scope` 与顶层 `const` 引用绑定透传 `borrowed_symbols` `*const` 指针消除 `v0.*` 整份结构体拷贝 + 单切片规约边界一致性守卫）**
    - `--owns`:
        - `packages/genz/src/analysis/scope/bindings/alias_borrowed.zx`
        - `packages/genz/src/analysis/scope/bindings/alias_candidate.zx`
        - `packages/genz/src/analysis/statements/emit/field_borrow_plan.zx`
        - `packages/genz/src/analysis/statements/emit/field_borrow.zx`
        - `packages/genz/src/analysis/iteration/reduction/operation.zx`
        - `packages/genz/src/analysis/iteration/reduction/match_filter_count.zx`
        - `packages/test/tests/midend/cz1_compact_codegen_test.zig`
- [x] **轨 C（`KIT-6Q` ③ `zx.Arena` `large_cache` 懒初始化、未触碰 `deinit` / `first == null` `rewindRetainingCapacity` 零写早退、`64B` 缓存行 `min_cap` 下界与指纹 `v138`）**
    - `--owns`:
        - `packages/genz/src/analysis/arena_runtime/declarations/methods/finish.zx`
        - `packages/genz/src/analysis/arena_runtime/declarations/methods/slab_cache.zx`
        - `packages/genz/src/analysis/arena_runtime/declarations/methods/alloc/take_slab.zx`
        - `packages/genz/src/analysis/arena_runtime/declarations/methods/large_node/clear_large_cache.zx`
        - `packages/genz/src/analysis/arena_runtime/declarations/methods/lifecycle/deinit.zx`
        - `packages/genz/src/analysis/arena_runtime/declarations/methods/lifecycle/deinit_exprs.zx`
        - `packages/genz/src/analysis/arena_runtime/declarations/methods/lifecycle/rewind_allocator.zx`
        - `packages/genz/src/analysis/growth/declarations/const.zx`
        - `packages/genz/src/analysis/growth/declarations/reserve_capacity.zx`
        - `packages/compiler/src/backends/zig/fingerprint/const.zx`
        - `packages/test/tests/ownership/bt17_memory_model_test.zig`

## 3. 串行集成与验收步骤（主控执行）

- [x] 主控回收并清理全部 3 个子代理会话（`manage_subagents(Action="kill", ...)`），对改动 `.zx` 运行 `zxc format --check` 与 `zxc lint` 校验。
- [x] 串行构建 `ReleaseFast` `zig build`（固定 `-Dstage0=.../w703-stage3/bin/zxc-bootstrap`），跑通 11 组测试套件（含 `test-cz1`、`test-bt17`、`test-mut`、`test-ownership-contracts`、`test-bounds-proof` 及 `7/7` `test-kit-*`）。
- [x] 空闲隔离运行 37 项 `scripts/run_kit_bench.py` 与单分区 `ReleaseSmall` `smoke_stage1.py`（确认 `emit`、`bin`、`max_rss` 相对 `15w_norm_low` 无爬坡且 `STAGE1_SMOKE=PASS`）。
- [x] 更新 `plan-719.md`、`wave-719.md` 与 `HANDOFF.md`（若 `KIT-6` 达标一并评估勾选），清理过期构建缓存，通过 `check_repo_rules.py` 与 `audit_wave.py --base HEAD --diagnosis-gate --check-serve`，全量提交并推送 `origin/master`。
