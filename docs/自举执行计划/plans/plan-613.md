# Plan 613: `CZ-4` `zxArena*` 虚表外提 + `growth` IR 按需裁剪 + `CZ-3` 赋值拍平/同型变量内联/死捕获省略

- 对应任务：`docs/todos_self_hosted.md` 中的 `CZ-4`（`zxArena*` 虚表收口至 `zx.Arena.stdAllocator`、`growth/declarations` 四档按需裁剪及与 `zx.mem.copy` 联动）与 `CZ-3`（`S.Assignment` 块拍平、`var`/`const` 同型内联与纯死捕获元组 `_ = @as(..., .{ ... })` 消除）。
- 基准守线：Pinned `stage0` = `.zig-cache/verification-tmp/w612-stage3/bin/zxc-bootstrap`（3× 空载 `smoke_stage1.py` `avg = 10.47s` / `268.3 MB` RSS，`main/part_{0..3}/functions.zig` `441,459 L` / `26.57 MB`，`block_N: = 22,559`，`discard_as = 1,298`，`state_copy = 1,437`，`val_alias = 1,980`，`blake3_16mb.abi.zig = 42,018 B`，`alloc_churn_mixed.abi.zig = 53,900 B`）。

## 并发轨道与 `--owns` 分工

### Track 613-A（`CZ-4` `zxArena*` 虚表外提至 `zx.Arena.stdAllocator`）

- `--owns`：`packages/genz/src/analysis/arena_runtime/declarations`、`packages/genz/src/analysis/entry/public/arena`
- [x] 在 `packages/genz/src/analysis/arena_runtime/declarations/methods/lifecycle/std_allocator.zx`（并在 `build.rx` 于 `finish` 前接入）为 `Arena` 注入私有 `stdAlloc`/`stdResize`/`stdRemap`/`stdFree` 与静态 `std_vtable` 及公开 `pub inline fn stdAllocator(arena: *std.heap.ArenaAllocator) std.mem.Allocator`（保持 1024B 以上 64B 缓存行对齐提升行为）
- [x] 在 `packages/genz/src/analysis/entry/public/arena/` 移除每入口 4 个 `zxArena*` 转发器生成（删除 `forwarders.zx`/`add_forwarder.zx`，简化 `parameters.zx`/`build.rx`/`finish.zx`/`model.zx`），改为直接调用 `zx_abi.zx.Arena.stdAllocator(arena)`

### Track 613-B（`CZ-4` `growth/declarations` IR 按需裁剪 + `mem.copy` 联动）

- `--owns`：`packages/genz/src/analysis/growth/declarations`、`packages/genz/src/analysis/types/definitions/growth.rx`、`packages/genz/src/analysis/types/definitions/growth_origin.zx`、`packages/genz/src/analysis/types/definitions/mem.rx`、`packages/genz/src/analysis/types/definitions/build.rx`、`packages/genz/src/analysis/types/definitions/bundle_model.zx`、`packages/genz/src/ast/builder/model.zx`
- [x] 在 `packages/genz/src/analysis/growth/declarations/program_needs_growth.zx` 新增局部结构化 `GrowthScan` 扫描输出 `GrowthNeeds { mutate, convert, drop, copy }`（核对内生依赖 `convert`->`mutate` / `drop|copy`->`is_plain`，收口 `convert: convert || (mutate && copy)` 保障单模块小容器 `copy`+可变变更不遗漏 `convert`，扫描表达式与嵌套列表/`convert` 6 节点复合树条件）
- [x] 在 `packages/genz/src/analysis/growth/declarations/` 拆分 `emit_{mutate,convert,is_plain,drop,copy}.rx` 并改造 `build.rx`/`model.zx`/`publish.zx`（透传 `needs_mem_copy` 至 `GrowthChunk`）
- [x] 在 `packages/genz/src/analysis/types/definitions/{bundle_model.zx,build.rx,growth.rx,growth_origin.zx,mem.rx}` 透传 `has_stores` 并接入 `GrowthNeeds`，使 `mem.rx` 改按 `needs_mem_copy` 决定是否触发 `zx.mem.copy`

### Track 613-C（`CZ-3` 赋值拍平 + 同型 `var`/`const` 内联 + 死捕获元组省略 + 回归单测）

- `--owns`：`packages/genz/src/printer/simplify`、`packages/genz/src/printer/statement/value.zx`、`packages/test/tests/midend/cz1_compact_codegen_test.zig`
- [x] 在 `packages/genz/src/printer/simplify/flatten.zx` 与 `printer/statement/value.zx` 放行 `S.Assignment` 的块拍平与字段投影，消除循环 `state_1 = block_N: { ... }`
- [x] 在 `packages/genz/src/printer/simplify/block_plan.zx:typeSafe` 放行同类型注解 `S.Constant`/`S.Variable` 单次初始化内联，并在 `simplify/{model.zx,scan_function.zx,block_plan.zx}`（含 `dead_discard.zx`）省略仅引用纯字面量或块外已用标识的纯 `_ = @as(..., .{ ... })` 死捕获元组弃置语句
- [x] 在 `packages/test/tests/midend/cz1_compact_codegen_test.zig` 追加 `state_1 = block_` 消除、同型初始化内联、死捕获省略、`growth` 按需裁剪及 `Arena.stdAllocator` 回归测试（不删改/放宽任何既有断言）

## 主控验证与收口清单

- [x] `w613-stage1` 构建并核验 `main/part_{0..3}/functions.zig`（`block_N:`、`@as(` 下降）及 `blake3_16mb` / `alloc_churn_mixed` `abi.zig` 进一步瘦身
- [x] 分批跑通全部 Tier 1 测试（含 `test-state` 与 `test-standard-resources` 单跑及 `test-ownership-contracts` `test-cz1`）、根构建、`compiler -p0 & test`、`pkgs`、`cli test` 及 `--report-unreferenced-bin`（0 违例）
- [x] 仅 1 次 `w613-stage2 -> w613-stage3` 逐字节收敛、3× 严格空载 `smoke_stage1.py`（avg `10.39s` / `266.3 MB` 优于 `w612` `10.47s` / `268.3 MB`）、清理并固定 `w613-stage3`、`audit_wave.py --wave-gate` 通过并全量提交推送
