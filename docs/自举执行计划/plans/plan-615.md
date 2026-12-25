# Plan 615: `CZ-4` 分片直出 `typ_*` 路由与零分配入口 `Arena` 裁剪 + `CZ-5` 无碰撞短名压缩与双密度打印通路

- 对应任务：`docs/todos_self_hosted.md` 中的 `CZ-4`（分片 `types/shared/decide.zx` 在 `val_aliases_abi`/`view_aliases_abi` 成立时直接路由 `zx_abi.typ_YYYY` 消除跨分片 `val_*`/`viw_*` 转发、非分配入口直传 `arena.allocator()` 并保守裁剪无堆分配程序 `zx.Arena`）与 `CZ-5`（`operand_N -> oN` 碰撞安全短名压缩与 `Compact`/`Readable` 双密度打印传参通路）。
- 基准守线：Pinned `stage0` = `.zig-cache/verification-tmp/w614-stage3/bin/zxc-bootstrap`（`17,631,872 B` / `16.82 MB`, SHA-256 `52f109a92d13db5bca529e1272634476a3d200aab7645142502c6b018a0f900c`）；3× 空载 `smoke_stage1.py` `w614` `avg = 10.43s` / `268.7 MB` RSS（`w613` `10.39s` / `266.3 MB`）；`main/part_{0..3}/functions.zig` `427,463 L` / `27,572,366 B`（`operand_N = 249,171`、`block_N: = 17,997`、`discard_as = 22`、`borrow_discard = 0`）；`read.zx` `abi.zig = 18,075 B`；`blake3_16mb` `abi.zig = 21,467 B`；`alloc_churn_mixed` `abi.zig = 47,422 B`。

## 并发轨道与 `--owns` 分工

### Track 615-A（`CZ-4` 分片直出 `typ_*` 路由）

- `--owns`：`packages/genz/src/analysis/types/state`、`packages/genz/src/analysis/types/shared`、`packages/genz/src/analysis/facts`、`packages/genz/src/ast/builder/types`、`packages/genz/src/analysis/lower_state/driver.zx`、`packages/genz/src/analysis/module/workflow/execute/driver/init_emit.zx`、`packages/genz/src/analysis/module/workflow/execute/signature`、`packages/genz/src/analysis/module/workflow/execute/signatures.rx`、`packages/genz/src/analysis/module/workflow/execute/native_function`、`packages/genz/src/analysis/module/workflow/execute/type_only`、`packages/genz/src/zx/state_value/root.zig`、`packages/genz/src/zx/function_analysis/generated.zig`、`packages/genz/src/zx/function_analysis.zig`、`packages/genz/src/zx/lower.zig`、`packages/genz/src/zx/modules.zig`
- [x] 从 `analysis/types/state/plan.zx` 抽取 `analysis/types/state/aliases.zx`（并在 `index.zx` 导出、`plan.zx` 复用，单一事实源），计算 `{ changed, val_aliases_abi, view_aliases_abi }`
- [x] 在 `analysis/facts/collect_core.rx` 单次计算并在 `facts/{model,retain,retain_summary}`、`zx/{state_value/root,function_analysis,lower,modules}.zig`、`lower_state/driver.zx`、`driver/init_emit.zx`、`signature/`、`signatures.rx`、`native_function/`、`type_only/`、`ast/builder/types/` 与 `types/shared/model.zx` 全链贯通 `val_aliases_abi` 与 `view_aliases_abi`
- [x] 更新 `analysis/types/shared/decide.zx`：当 `val_alias` / `alias_view` 成立时直接落盘 `Action.Alias` 指向 `Mode.Abi`（输出 `zx_abi.typ_YYYY`），同时保持未分片 `selected.zx` 继续输出 `pub const val_* = typ_*;` / `viw_* = typ_*;` 兼容性以便分片摇树自然清零未引用别名

### Track 615-B（`CZ-4` 非分配入口直传与保守 `program_needs_arena` 裁剪）

- `--owns`：`packages/genz/src/analysis/entry/public/arena`、`packages/genz/src/analysis/module/workflow/execute/public_after_base.rx`、`packages/genz/src/analysis/arena_runtime/program_needs_arena.zx`、`packages/genz/src/analysis/types/definitions/arena.rx`
- [x] 经 `public_after_base.rx` 与 `entry/public/arena/{model,prepare_input,parameters}.zx` 传递 `uses_allocator`，仅当 `!uses_allocator` 时直接转发 `arena.allocator()` 至 `executeIn(...)` 而省略 `zx_exec_arena` 与 `zx.Arena.stdAllocator`
- [x] 在 `types/definitions/arena.rx` 与 `arena_runtime/program_needs_arena.zx` 加入保守白名单判定（严格放行纯标量/纯投影/纯分支/只读非外调表达式，凡含 `has_stores`、`needs_parallel_map`、`has_maps`、`has_growth_alloc`、`has_borrowed`、`Iteration`/`List`/`ListUpdate`/`Transform`/`Parallel`/`Task`/`Template`/`SystemOp`/`Mut*`/外部 `Call` 或特殊集合/视图类型一律保守返回 `true`）

### Track 615-C（`CZ-5` 无碰撞 `operand_N -> oN` 短名压缩 + 双密度打印传参 + 回归单测）

- `--owns`：`packages/genz/src/printer`、`packages/genz/src/render.zig`、`packages/compiler/src/backends/zig/output.zig`、`packages/test/tests/midend/cz1_compact_codegen_test.zig`
- [x] 为 `printer/{selection,range}` 与 `expand_chunks.zx`、`render.zig`、`backends/zig/output.zig`（`extractRawSourceWith`）补齐向后兼容的 `compact: bool` 双密度打印参数（默认 `true`）
- [x] 新增 `printer/simplify/short_names.zx` 并在 `scan_function.zx` / `model.zx` / `expand_chunks.zx` 实现碰撞安全的 `operand_<digits> -> o<k>` 短名替换（仅限 `in.compact` 且 `constant_temp` 单次绑定，跳过 `bindings`/`jumps` 中已占用 `o<k>`，仅作用于 `ExpressionIdentifier`/`StatementConstant`，绝不误改字段/函数/成员名或 `block_N`/`state_N`/`value_N`/`loop_seed_N`）
- [x] 在 `cz1_compact_codegen_test.zig` 追加 3 项回归测试（不删改/放宽任何既有断言）：纯值结构体直出 `zx_abi.typ_`、无分配 `read.zx` 省略 `pub const Arena` 与 `zx_exec_arena`、`Compact`（`oN` + 避让 `o0`）vs `Readable`（保留 `operand_` + 缩进）双模式与碰撞实测

## 主控验证与收口清单

- [x] 回收 3 路 Codex 子代理并清理子会话，核查 `git status` 严格不越界
- [x] 根据 `w615-stage1` 实测反馈补充 3 项精准修复：（1）经 `prelude/{model,finish,published}.zx` 与 `body/execute/resume.rx` 将 `prelude/safety.zx` 含 `scratch_active` 的权威 `uses_allocator` 回传至入口决策（修复 `zx_scratch`/`loop_scratch` 入口跳过 `zx_exec_arena`）；（2）将 `bt17_memory_model_test.zig` 首项 `zx.Arena` 单测的无关空壳夹具改为 `const xs: u64[] = [7]; return xs.length`（不改动任何断言）；（3）将 `pipeline_test.zig:867-879` 与既定 `CZ-2` 同宽整数去 `@as` 对齐（`"in * 2"` / `"v * 3"`，保留等价与顺序断言）
- [x] 串行重编 `w615-stage1` 并分批跑通全部 Tier 1 测试（含 `test-cz1`、`test-pipeline`、`test-bt17`、`test-ownership-contracts`、`test-state`、`test-standard-resources`、`compiler`、`pkgs`、`cli` 与根构建）
- [x] 仅 1 次 `w615-stage2 -> w615-stage3` 逐字节收敛，实测 `main/part_{0..3}/functions.zig`、`main/types/abi_*.zig`、`read.zx`/`blake3_16mb`/`alloc_churn_mixed` 与 3× 严格空载 `smoke_stage1.py`，固定 `w615-stage3`、过全仓规则与审计后全量提交推送
