# Wave 169 收口记录（Tier 2 · 纯诊断里程碑波 · `Stage 2C` `S2-C2b` 与 `Stage 2` 总体完结）

> 基线：`7c0f018eb`（`S2-C2a`）· 新固定 `stage0`：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（`11.47 MB`，SHA-256 `9427e23ce8009d69f54d175f1d101308ff4a2afafd5bd36db42f80eececd5df4`）· 零 Zig 旁路、零 `worktree`、零 `mutable_opaque` 新增。

## 1. 本波完成内容（`Stage 2C` `S2-C2b` + `Stage 2` Tier 2 封关）

1. **唯一性追踪扩展（`packages/genz/src/analysis/uniqueness/`）**
    - `function/prepare/operations.zx` 与 `order/expression/control.zx` 将 `TransformKind.Filter` 与同类型 `TransformKind.Map`（`types[source] == types[result]`）纳入消耗性原地操作选择与 `Role.use` 追踪（栈序仍确保回调体在源表达式之后求值，任何回调捕获源列表仍保守降级为非独占）。
    - `function/plan/update_flags.zx` 将 `CollectionKind.Splice` 独占规划统一设为 `in_place_flag`。
2. **独占 `.splice` 原地平移（`packages/genz/src/analysis/collections/`）**
    - `workflow/emit.rx`、`splice/{model,ranges,wrap,result,removed,build}.zx/.rx` 接线并新增 `splice/{in_place_prepare,preserve_removed,shift_tail,in_place}.zx`：先检查 `selected ? (cap != 0 && cap >= total) : (total <= len)`，命中快路径时先按 `removed != 0` 通过 `allocator.dupe` 保存被删片段再原位 `std.mem.copyForwards`/`copyBackwards` + `@memcpy` 并保留原 `cap`；未命中时安全回落至独立块 `allocate/copies/result`。
3. **独占 `.filter` 原地紧缩与同尺寸 `.map`（标量 + SIMD）原地覆写**
    - `zx/transform/execution.zig` 将 `plan.get(context.id).in_place` 透传至 `transform/execute/`（`in_place_eligible.zx`、`bind_source.zx`、`scalar_resume.rx`、`scalar_finish.rx`、`collect_input.zx`、`collect.rx`、`finish_collect.rx`），单次绑定 `raw_source` 并仅在 `!in_place || raw_source != null` 时申报 `allocator` 需求。
    - `transform/collect/{in_place_map,filter_in_place,compact}.zx` 与 `prepare.rx` / `publish.rx` 实现标量 `.map` 原地覆写与 `.filter` 零分配双指针原地紧缩（`buf[write_idx] = elem; write_idx += 1;` -> `buf[0..write_idx]`）。
    - `simd/execute/{model,from_consumer,resume,literal_operands}.zx/.rx` 与 `simd/emit/{model,initialize,prepare/source,prepare/alloc_slice,prepare/allocation,finish}.zx` 实现非归约 SIMD `.map` 原地覆写与运行时 `cap == 0` 借用回落。
    - 经核查 `core/expression_table/decode/binary_operator.zx`，ZX 语法不含中缀按位运算符（按位运算统一走 `std:integer` 原生调用），`simd/` 已覆盖全部整数（`u8..u64`/`i32`/`i64`）与浮点算术向量、`@splat` 外层不可变标量广播与纯 `+`/`*` `.reduce`。

## 2. 验证、三阶段不动点、性能基准与门禁结果

- **Tier 1 测试矩阵（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - 新增 `packages/test/tests/ir/s2c2b_inplace_test.zig` 接入 `packages/test/build.zig`（`midend-opt-inplace`），覆盖独占 `.filter`（无 `ArrayListUnmanaged`）、别名/捕获 `.filter`、标量与 SIMD `.map` 原地覆写及跨类型/别名回落、独占 `.splice` `copyForwards`/备份及自别名回落。
    - `packages/compiler` `zig build test` PASS；`packages/test` Batch 1（`test-midend-opt`、`test-simd-semantics`、`test-contracts`、`test-type-validation`、`test-persistent-cache`、`test-semantic-cache`、`test-library-link`）、Batch 2（`test-arena`、`test-verification`）、Batch 3（`test-rx-runtime`）全绿。
- **Stage 2 Tier 2 清缓存三阶段自编译不动点 & 5 清单逐字节对照**：
    - `.zig-cache/verification-tmp/stage2c-clean-stage{1,2,3}` 清 `bootstrap-functions` 3 阶段自编译：**`stage2 == stage3` 逐比特一致**（SHA-256 `9427e23ce8009d69f54d175f1d101308ff4a2afafd5bd36db42f80eececd5df4`，二进制体积 **`11.47 MB`**，较旧固定引导器 `12.39 MB` 缩小 **`-0.92 MB / -7.4%`**）。
    - 5 清单生成代码 `gen` 树逐字节对照：`main`（3,907 文件）、`execution`（3,992 文件）、`growth`（132 文件）、`collections`（77 文件）、`host`（222 文件），共 **`8,330` 个生成 `.zig` 文件零差异**（仅每清单 1 个 `fn/input-snapshots/` 按 CLI 输出路径不同产生路径记录差异）。
- **三轮冷 `main.json` 基准（`stage2c-clean-stage2/bin/zxc-bootstrap`）**：
    - Cold Run 1：`wall = 7.56s`、`max_rss = 533 MB`、`bin = 11.47 MB`（`infer 3188ms / emit 3444ms / write 338ms`）— `STAGE1_SMOKE=PASS`
    - Cold Run 2：`wall = 7.60s`、`max_rss = 547 MB`、`bin = 11.47 MB`（`infer 3194ms / emit 3469ms / write 344ms`）— `STAGE1_SMOKE=PASS`
    - Cold Run 3：`wall = 7.50s`、`max_rss = 530 MB`、`bin = 11.47 MB`（`infer 3183ms / emit 3444ms / write 304ms`）— `STAGE1_SMOKE=PASS`
    - 冷 `ZXC_PROFILE=1`（`main.json`）：总耗时 **`7,232 ms`**（`7.23s`）、`max_rss = 534 MB`（`03_infer = 2,979 ms`、`05a_facts = 359 ms / +0 MB`、`05c_uniqueness = 2,143 ms`、`06b_funcs = 751 ms`、`emit = 3,418 ms`、`write = 319 ms`、`09_after_persist = 0 ms`）。
- **固定引导器刷新与治理审计**：
    - `.zig-cache/.cleanup-keep` 第 1 行已刷新至 `.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`，旧 `stage2b-clean-stage2` 及临时 `stage1`/`stage3` 已清理。
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`：`AUDIT=PASS POW=EXEMPT(diagnosis)`，`PROD_ZIG +1 -0 NET=+1`（单文件最大 `packages/genz/src/zx/transform/execution.zig +1`），`SEED_NET=+0`，`EFF_RX_ZX=+866`（`+941/-75`，`new_files=9`，`unref=0`，`micro_wrap=0`），`ptrCast=+0`, `bad_mem=0`, `zig_imp=0`, `std_opaque=0`, `commit_fn=+0`, `cg_store=+0`, `op_switch=+0`, `entries=+0`, `diff_check=ok`, `extra_wt=0`, `serve_procs=0`, `zig_procs=0`。
    - `check_repo_rules.py --files --base HEAD --check-serve`：`REPO_RULES=PASS`；`git diff --check` 无输出。
