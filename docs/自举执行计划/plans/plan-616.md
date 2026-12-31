# Plan 616: `CZ-5` 全量短名与 `--zig-format` 闭环、`CZ-3` `view().len` / `fromSlice` 结构化简与 `CZ-4` 残余分片别名清零

- 对应任务：`docs/todos_self_hosted.md` 中的 `CZ-5`（`--zig-format compact|readable` 端到端参数与缓存隔离、`oN`/`vN`/`sN`/`dN`/`kN`/`lN` 全家族碰撞安全短名收官）、`CZ-3`（`view().len` 内联与 `T.fromSlice(s, 0).view().len -> s.len` 结构化简及 `fromSlice`/`empty` 类型直合收起单步 `block_N:`）与 `CZ-4`（消除分片 `main/types/abi_*.zig` 剩余 `350` 处 `pub const val_* = typ_*;` 别名）。
- 基准守线：Pinned `stage0` = `.zig-cache/verification-tmp/w615-stage3/bin/zxc-bootstrap`（`17,631,920 B` / `16.82 MB`）；3× 空载 `smoke_stage1.py` `avg = 10.43s` / `267.0 MB` RSS；`main/part_{0..3}/functions.zig` `25.21 MB`；`main/types/abi_*.zig` `2.34 MB`（`val_aliases = 350`）。

## 并发轨道与 `--owns` 分工

### Track 616-A（`CZ-5` CLI `--zig-format compact|readable`、后端缓存隔离与打印参数全链路贯通）

- `--owns`：`packages/cli/src/arguments`、`packages/cli/src/cli/compilation/emit.zig`、`packages/cli/src/cli/rx/compile.zig`、`packages/compiler/src/verified_compile.zig`、`packages/compiler/src/backends/zig/modules.zig`、`packages/compiler/src/backends/zig/library.zig`、`packages/genz/src/render.zig`、`packages/genz/src/zx/render.zig`、`packages/genz/src/zx/modules.zig`、`packages/genz/src/zx/lower.zig`
- [x] 在 `packages/cli/src/arguments/{spec/compile_commands.zx,decode_options.zx,options.zx}` 为 `zxc` 根命令与 `build` 子命令新增 `--zig-format compact|readable`（默认 `compact`），并向 `compilation/emit.zig` 与 `rx/compile.zig` 传递 `.compact = options.zig_format == .compact`
- [x] 在 `packages/compiler/src/verified_compile.zig`、`packages/genz/src/render.zig` 与 `packages/genz/src/zx/{lower,modules,render}.zig` 补齐向后兼容的 `*With(..., compact: bool)` API，默认转发 `true`
- [x] 在 `packages/compiler/src/backends/zig/{modules,library}.zig` 为 `Batch`、`Options`、`Backend.emitBundleWith` 与 `publishEntries` 逐入口 `Batch` 全链路透传 `compact`，并在 `Batch.identify` / `identifyWithScratch` 当 `!self.compact` 时扰动首字节缓存键（`key[0] ^= 0x52`）隔离 Compact/Readable 缓存，同时替换 `library.zig` 中的 `extractRawSource` 为 `extractRawSourceWith(..., options.compact)`

### Track 616-B（`CZ-3` `view().len` / `fromSlice` 结构化简 + `CZ-5` 安全全家族短名）

- `--owns`：`packages/genz/src/printer`、`packages/genz/src/analysis/binding/emit.zx`、`packages/genz/src/analysis/statements/destructure/projection.zx`
- [x] 在 `packages/genz/src/printer/model/statements.zx` 新增 `constant_local: u8 = 3`（可短名为 `v<k>` 但绝不被 `block_plan.zx` 内联），在 `analysis/binding/emit.zx` 与 `statements/destructure/projection.zx` 对编译器编号 `value_<digits>` 标注 `constant_local`（保留 `constant_user = 0` 与 `native_result = 2` 不变）
- [x] 在 `packages/genz/src/printer/simplify/{scan_function,short_names,expand_chunks}.zx` 等将 `CZ-5` 碰撞安全短名扩展至 `o<k>`/`v<k>`/`s<k>`/`d<k>`/`k<k>`/`l<k>`（限制非 Zig 原生类型首字母并避让 `bindings`/`jumps`/`label_defs`/`fixed_labels`，`state_N` 精确数字校验保护 `state_reference_*`/`state_changed_*`）
- [x] 落地三项结构化 AST 化简：`expression_traits.zx` 放行 `x.view().<field>`；`block_plan.zx` `matchesType` 识别 `fromSlice` / `empty`；`chunks/{push_expr,unwrap_from_slice_view}.zx` 在 `Compact` 下将 `T.fromSlice(slice_arg, 0).view().len` 直折为 `slice_arg.len`（全部 `.zx` 文件 `<= 354` 行、零注释）

### Track 616-C（`CZ-4` 分片残余 `val_alias` 清零 + 测试断言增强与端到端新增用例）

- `--owns`：`packages/genz/src/analysis/types/state/construct`、`packages/test/tests/midend/cz1_compact_codegen_test.zig`、`packages/test/tests/ownership/zc2_borrowing_test.zig`、`packages/test/tests/language/pipeline_test.zig`
- [x] 在 `packages/genz/src/analysis/types/state/construct/{step,selected}.zx` 使父类型在 `val_alias`/`view_alias` 成立时直接消费 `source.abi_types[index]`，将分片 `types/abi_*.zig` 中残余 `350` 条 `val_*` 与 `2` 条 `viw_*` 别名摇树清零至 `0`
- [x] 同步强化（绝不放宽或删减）`zc2_borrowing_test.zig:36`、`pipeline_test.zig:167` 与 `cz1_compact_codegen_test.zig` 中临时变量/标签正则断言以同时识别 `value_`/`v<N>`、`state_`/`s<N>`、`block_`/`l<N>`、`loop_seed_`/`d<N>`
- [x] 在 `cz1_compact_codegen_test.zig` 新增 3 组端到端回归测试：`emitBundleWith(true/false)` 切换与双态执行等价性、`T.fromSlice(s, 0).view().len` 折叠与循环内 `view().len` 内联、以及用户局部 `v0/s0/o0/d0/k0/l0` 零碰撞测试（37/37 全绿）

## 主控验证与收口清单

- [x] 回收 3 路 Codex 子代理并清理子会话，核查 `git status` 不越界与 `.zig` 格式化
- [x] 根据 `w616-stage1` `test-cz1` 实测反馈调整：在 `packages/genz/src/ast/statements/{binding,builder/binding}.zx` 与 `packages/genz/src/analysis/binding/execute/mutation.zx` 补齐默认 `constantOrigin(...)` 判定，并在 `packages/genz/src/printer/simplify/candidate_kind.zx` 对 `constant_temp` 分支同步识别 `numberedName(name, "value_") => 'v'`
- [x] 串行构建 `w616-stage1` 并实测 `main` 生成产物总计 `25.76 MB`（较 `28.64 MB` `-2.88 MB`）：`part_0..3/functions.zig` `428,221 L / 22.32 MB`（`-2.89 MB`，`state_N=0`、`block_N:=8`、`operand_N=268`、`value_N=602`、`loop_seed_N=527`）、`types/abi_*.zig` `val_aliases=0`、`viw_aliases=0`
- [x] 分小批跑通全部 Tier 1 测试与 CLI E2E（`test-cz1` 37/37、`test-pipeline`、`test-zc-zero-copy`、`test-bt16`、`test-bt17`、`test-ownership-contracts` 207/207、`test-state`、`test-map-set`..`test-std-bundle` 60/60 + 7/7、`test-standard-resources` 50+70、`compiler test`、`Debug -p0`、`pkgs`、`cli test`、`zxc` 根构建与 `--zig-format compact|readable` 缓存隔离验证）
- [x] `w616-stage2 == w616-stage3` 逐字节收敛（`17,665,024 B` / `16.85 MB`，SHA-256 `b9cb744c8d67df5c5a654e8976d024097e37f74594ea3dcd3e6fbe8ea8002f48`）、3× 空载 `smoke_stage1.py` `wall=10.50s / 10.50s / 10.50s`、`max_rss=264 / 273 / 264 MB`（avg `267.0 MB`）、`format:check`/`format:zray:check`/`test:rules`（58/58）/`--unreferenced-bin`（0 违例）/`audit_wave.py --wave-gate` 全绿（后续清理另见已登记 `DX-57`）
