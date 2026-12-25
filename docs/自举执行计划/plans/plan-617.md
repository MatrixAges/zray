# Plan 617: 完成 `DX-57`（AST 结构化来源标记、统一 `Compact`/`Readable` 化简、贴顶文件拆分与 `emit` 耗时收回）

- 对应任务：`docs/todos_self_hosted.md` 中的 `DX-57`（同步消除行为健康诊断指出的 `constant_origin`/`candidate_kind`/`scan_function`/`expand_chunks` 名称前缀猜测与 `Compact`/`Readable` 打印 AST 分叉，顺带收回 `w616` `emit` `+60ms` 开销并拆分 `block_plan.zx`/`children.zx`/`scan_function.zx`）。
- 基准守线：Pinned `stage0` = `.zig-cache/verification-tmp/w616-stage3/bin/zxc-bootstrap`（`17,665,024 B` / `16.85 MB`）；`PROD_ZIG: +0 -0`（零生产 `.zig` 修改）；3× 空载 `smoke_stage1.py` 目标收回至 `wall <= 10.45s` / `max_rss <= 270 MB`。

## 并发轨道与 `--owns` 分工

### Phase 1 — Track 617-A（AST 列模式与构造原语底座）

- `--owns`：`packages/genz/src/printer/model`、`packages/genz/src/ast`
- [x] 在 `printer/model/statements.zx` 新增 `constant_temp_operand = 4` / `constant_temp_value = 5` / `constant_temp_seed = 6` / `constant_temp_aux = 7`、`variable_user = 0` / `variable_state = 1` / `variable_operand = 2` / `variable_seed = 3` / `variable_aux = 4` 及 `Statements.variable_synthetic: u8[]`（不动 `Declarations`）
- [x] 在 `printer/model/expressions.zx` 新增 `call_regular = 0` / `call_list_view = 1` / `call_list_from_slice = 2`、`Expressions.call_kind: u8[]` 及 `Expressions.block_synthetic: bool[]`
- [x] 物理删除 `printer/model/constant_origin.zx` 与 `printer/model/numbered_name.zx` 并清理 `printer/model/index.zx`
- [x] 全链路打通 `ast/rows/*.d.zx`、`ast/statements/**`、`ast/expressions/**`、`ast/context/**`、`ast/builder/**`、`ast/snapshot/**`、`ast/log/**` 与 `ast/{bind,finish,body/*}.zx`（`binding.zx` 不再从名称猜来源，默认 `constant_user` / `variable_user`）

### Phase 2 — Track 617-B / 617-C / 617-D（三轨完全并行，严格互斥 `--owns`）

- **Track 617-B**（`--owns`：`packages/genz/src/printer/simplify`、`packages/genz/src/printer/chunks`、`packages/genz/src/printer/expand_chunks.zx`、`packages/genz/src/printer/block.zx`、`packages/genz/src/printer/statement/value.zx`、`packages/genz/src/printer/model/ast.zx`）：
    - [x] 物理删除 `printer/simplify/candidate_kind.zx`；`scan_function.zx`（拆为 `scan_function.zx` + `scan_expr.zx`）完全按 `constant_synthetic`/`variable_synthetic`/`block_synthetic` 结构化枚举映射短名前缀，去除所有 `numberedName`/`"state_"`/`"ovsdkl"` 前缀判断
    - [x] `short_names.zx` 与 `simplify/model.zx` 对实际重命名集合统计 `{ min_len, first_mask }`，替换 `expand_chunks.zx` 中的硬编码 `"ovslzitrd"`/`'b'`/`< 6` 过滤
    - [x] 移除 `expression_traits.zx`、`elide_as.zx`、`push_expr.zx` 中的 `in.compact` 语义分叉；`unwrap_from_slice_view.zx`、`expression_traits.zx` 与 `block_plan.zx` `matchesType` 全面改用 `call_kind` 判定并删除 `"view"`/`"fromSlice"`/`"empty"` 字符串比较，在 `push_expr.zx` 加 `O(1)` `.len` 快路径守护收回 `emit` 耗时
    - [x] 拆分贴顶文件：`block_plan.zx` -> `block_plan.zx` + `type_safe.zx` + `trivial_binding.zx`；`children.zx` -> `children.zx` + `call_children.zx`；`scan_function.zx` -> `scan_function.zx` + `scan_expr.zx`（全部 `< 250 L`）
- **Track 617-C**（`--owns`：`packages/genz/src/analysis`）：
    - [x] 删除 `analysis/{binding/emit,binding/execute/mutation,statements/destructure/projection}.zx` 中的全部 `constantOrigin` 猜测，改为结构化写入 `constant_local` / `constant_user` / `constant_temp_*`
    - [x] 为 `analysis/` 内全部 `operand_prefix`/`value_`/`loop_seed_`/`state_`/`loop_fields_`/`z_upd_`/`tuple_`/`switch_`/`zx_map_res_`/`index_`/`renewed_`/`digits_`、`block_prefix` `E.Block`、以及列表 `view()`/`fromSlice()` 构造发射站点显式打标，并同步补全手工 `Statement`/`Expression` 列结构字段
- **Track 617-D**（`--owns`：`packages/test/tests/midend/cz1_compact_codegen_test.zig`）：
    - [x] 更新 `functionBundle` 对 `variable_synthetic`/`call_kind`/`block_synthetic` 的初始化，升级既有紧凑命名/折叠测试以结构化标记驱动
    - [x] 补充测试验证：用户 `const value_0`（`constant_user`）不被误改为 `v0`；非短名 `constant_temp` 不被短名化；用户同名 `.fromSlice()`/`.view()`/`.len`（`call_regular`）不被改写；`Compact` 与 `Readable` 输出相同化简后 AST、仅在空白排版与短名上存在差异

## 主控验证与收口清单

- [x] 回收各阶段 Codex worker 与子会话，确认 `PROD_ZIG: +0 -0`
- [x] 串行构建 `w617-stage1` 并实测 `main` 生成产物：总 `.zig` `26,899,647 B (25.65 MB)`、`part_0..3/functions.zig` `428,202 L / 22.20 MB`、`val_aliases=0` / `viw_aliases=0`、`loop_seed_N=0`、`operand_N=22`、`state_N=0`、`z_upd_N=0`、`renewed_N=0`、`fromSlice().view().len=0`，`packages/genz/src/printer/` 最长 `270 L`
- [x] 串行分批跑通 `test-cz1`（`39/39`）、`test-pipeline`、`test-zc-zero-copy`、`test-bt16`、`test-bt17`、`test-ownership-contracts`、`test-state`、`test-map-set`、`test-std-bundle`（`7/7`）、`test-integer-widening`、`test-literals-patterns`、`compiler test`、`Debug -Dgenerated-partitions=0`、`pkgs`、`cli test` 与根构建
- [x] 完成 `w617-stage2 == w617-stage3` 逐字节收敛（`ReleaseSmall` `17,714,576 B / 16.89 MB`，SHA-256 `b7418ad83e8d172f43e60036807551cbc59e3c64e5190224ae95f4e999052571`），3× 空载 `smoke_stage1.py` `wall=10.54s / 10.53s / 10.51s`（同台对比 `w616-stage3` `10.53s` vs `w617-stage3` `10.53s / 264 MB` 零回退）、`ast_check=PASS`
- [x] 运行 `format:check`、`format:zray:check`、`test:rules`（`58/58`）与 `audit_wave.py --diagnosis-gate --unreferenced-bin` 全部通过并收口提交推送
