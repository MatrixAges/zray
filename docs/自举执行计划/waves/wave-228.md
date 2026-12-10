# Wave 228 归档：P0 Step A 试点 3b —— 结构化生成零原子单线程 `ZxArena`（`rewindRetainingCapacity`）与防爆泄露验证

- **基线提交**：`master@8c461c533`
- **轨道定位**：`docs/todos_self_hosted.md` P0 优先专项 **机制 3（Step A 试点 3b）** —— 通过 `genz` 结构化 AST 在 `zxc_abi` 按需生成单线程零原子 **`ZxArena`**（`Chunk`、`init`、`deinit`、`rewindRetainingCapacity`、`allocator`、`alloc`/`resize`/`remap`/`free`，最小块 `512 B`），替代 `std.heap.ArenaAllocator` + `.reset(.retain_capacity)`，根除多块合并重新分配导致向 bump 父 Arena 泄漏旧块与原子 RMW 开销，并按 [行为健康诊断](../../behavior_health_diagnosis.md) 将 `arena_runtime/` 全部模块重构拆分为 `<= 240` 行并通过 `zxc lint` 0 错误门禁。

## 1. 改动摘要

1. **结构化 `genz` AST `ZxArena` 运行时生成与分形 `<= 240` 行组织（`packages/genz/src/analysis/arena_runtime/`）**：
    - 在 [const.zx](../../../packages/genz/src/analysis/arena_runtime/const.zx)、[program_needs_arena.zx](../../../packages/genz/src/analysis/arena_runtime/program_needs_arena.zx)、[declarations/model.zx](../../../packages/genz/src/analysis/arena_runtime/declarations/model.zx)、[declarations/prepare.zx](../../../packages/genz/src/analysis/arena_runtime/declarations/prepare.zx)、[declarations/publish.zx](../../../packages/genz/src/analysis/arena_runtime/declarations/publish.zx)、[declarations/build.rx](../../../packages/genz/src/analysis/arena_runtime/declarations/build.rx)、`declarations/ast/*.zx`（`13` 个 AST 辅助模块）与 `declarations/methods/{header_const.zx, finish.zx, lifecycle/*, alloc/*, resize/*, free/*}` 完整构造 `ZxArena` AST，严守子句 span 先于父句 `stmtPos` 入表的不变量。
    - 全部 `.zx`/`.rx` 文件均拆分至 **`<= 240` 行**（`zxc fmt --write` 格式化 + `zxc lint packages/genz/src/analysis/arena_runtime` **`0` 错误**）。
2. **`zxc_abi` / 分区作用域与函数前序/循环帧接入**：
    - 新增 [arena_origin.zx](../../../packages/genz/src/analysis/types/definitions/arena_origin.zx) 与 [arena.rx](../../../packages/genz/src/analysis/types/definitions/arena.rx)，更新 [bundle_model.zx](../../../packages/genz/src/analysis/types/definitions/bundle_model.zx)、[build.rx](../../../packages/genz/src/analysis/types/definitions/build.rx)、[types.zig](../../../packages/genz/src/zx/types.zig) 及 [root_scope.zx](../../../packages/compiler/src/backends/zig/output/type_shards/root_scope.zx)（引入 `"ZxArena"` 导出作用域）。
    - 新增 [arena_type.zx](../../../packages/genz/src/analysis/allocator/arena_type.zx)，更新 [scratch_scope.zx](../../../packages/genz/src/analysis/allocator/scratch_scope.zx)、[prelude/model.zx](../../../packages/genz/src/analysis/functions/prelude/model.zx)、[prelude/scratch.zx](../../../packages/genz/src/analysis/functions/prelude/scratch.zx)、[prelude_request.zx](../../../packages/genz/src/analysis/functions/body/execute/prelude_request.zx)、[body.zig](../../../packages/genz/src/zx/functions/body.zig) 与 [iteration/frame/scratch.zx](../../../packages/genz/src/analysis/iteration/frame/scratch.zx)，非 Store 迭代局部 arena 统一初始化 `zx_abi.ZxArena.init(...)` 并在每轮迭代末尾调用 `(zx_iteration_arena).rewindRetainingCapacity();`。
3. **Zero-Copy 既有自别名 UB 修复与零泄漏单测（[driver.zig](../../../packages/genz/src/zx/uniqueness/program/driver.zig)、[returns_test.zig](../../../packages/test/tests/ownership/returns_test.zig)）**：
    - 修复 [driver.zig](../../../packages/genz/src/zx/uniqueness/program/driver.zig) 在 `ReleaseSafe` 下因 `cold_revise.zx` 零拷贝借用返回导致 `OpenRounds`/`BeginRound`/`RecoverVisit`/`Round.open` 触发 `@memcpy arguments alias` 崩溃的问题（增加 `dst.ptr != src.ptr` 守卫，零新增复制）。
    - 更新 [returns_test.zig](../../../packages/test/tests/ownership/returns_test.zig) 既有循环 arena 断言以验证 `ZxArena).init(` / `.rewindRetainingCapacity()`（零 `.reset(.retain_capacity)`），并新增 `non-store loop ZxArena does not leak chunks into bump parent arena`（外层 bump `std.heap.ArenaAllocator` 包裹 `CountingAllocator`，断言返回值 `45500` 且总分配 `<= 16 * 1024` 字节）。
4. **同步包含规则与诊断基线更新**：
    - 一并纳入已更新的 [AGENTS.md](../../../AGENTS.md) 与 [behavior_health_diagnosis.md](../../behavior_health_diagnosis.md)。

## 2. 量化结果与验证证据（`arena_runtime` 拆分后全量复验）

- **代码规范与缓存清理**：
    - `zxc lint packages/genz/src/analysis/arena_runtime`：**退出码 `0`（0 错误、0 警告）**，所有 `.zx`/`.rx` 文件均 `<= 240` 行（`MAX_CHECK_ERR=0`）。
    - `python3 scripts/clean_build_artifacts.py --apply`（保留 `.zig-cache/.cleanup-keep`）：总计清理过期测试/编译缓存条目数百万项（`packages/compiler/.zig-cache/z` **`1,796,063`**、`packages/test/.zig-cache/z` **`1,091,438`**、`packages/cli/.zig-cache/z` **`490,429`** 等），磁盘净释放 **`+191.43 GiB`**。
- **自举产物与不动点**：
    - `w228-stage2` **`11,437,168 B`（`10.91 MB`）**、`Segment __TEXT = 11,235,026 B`；`sha256(w228-stage2) == sha256(w228-stage3) == 42f7ac9688283b8fe7f0011bdd2cb64b22907c866809103ab5602fdcaeacbc0f`，已晋升 `.zig-cache/.cleanup-keep` 第 1 行。
- **编译器生成实证**：
    - `main.json`：**`116` 模块**启用 `zx_iteration_arena`、**`236` 处** `.rewindRetainingCapacity()`、`0` 处旧 `.reset(.retain_capacity)`、`1` 个 `pub const ZxArena = struct`；
    - `execution.json`：**`94` 模块**启用 `zx_iteration_arena`、**`194` 处** `.rewindRetainingCapacity()`、`0` 处旧 `.reset(.retain_capacity)`、`1` 个 `pub const ZxArena = struct`；
    - 合计 **`210` 模块 / `430` 处**单线程零原子循环级内存回收。
- **性能与 RSS（对照 `w227-stage2`）**：
    - `smoke_stage1.py`（`main.json`）：**`wall=6.46s / max_rss=241 MB / bin=10.91 MB`**（`infer 1861ms, emit 3786ms, write 260ms`，`STAGE1_SMOKE=PASS`，`max_rss` 较 `w227` `249 MB` 降 **`-8 MB`**）。
    - `/usr/bin/time -l` 全冷运行（`--partitions 4`，空 `fn_cache`）：
        - `main.json`：**`6.46s real`**（`32.94s user` / `3.17s sys`）、**`294.75 MiB`**（`309,067,776 B`，`infer 1857ms, emit 3818ms, write 534ms`）；
        - `execution.json`：**`7.72s real`**（`36.49s user` / `3.24s sys`）、**`334.28 MiB`**（`350,519,296 B`，`infer 2421ms, emit 4498ms, write 547ms`）。
    - 端到端 `zxc build calc.zx --mode app --optimize small`（`w228-stage2` 重编之 `packages/cli/zig-out/bin/zxc`，2 文件 `calc.zx` + `helper.zx`，输出 `'42'`、产物 `166,296 B`）：
        - 全空 `ZXC_CACHE_DIR` + 空 `ZIG_GLOBAL_CACHE_DIR`（`--no-cache`）：**`4.22s real / 309.4 MiB`**（`peak 72.4 MiB`）；
        - `B1`（`--no-cache`，暖工具链 + 空 `ZIG_GLOBAL_CACHE_DIR`）：**`1.53s real / 308.8 MiB`**；
        - 暖填充：**`0.66s real / 237.2 MiB`**；热无改复用：**`0.00s real / 9.9 MiB`**（`peak 3.6 MiB`）。
- **回归矩阵与门禁**：
    - **`test-ownership-contracts`**（`ReleaseSafe`）：**`All 101 tests passed.`**（`101/101` 全绿，含新增嵌套 bump parent arena 零 chunk 泄漏合约单测）；
    - **`test-loan-lifetime-prototype`**（`ReleaseSafe`）：Zig 与 Node **`6/6`**（`Concrete observation comparisons: 416710`）全绿；
    - **`check_repo_rules.py --files --base HEAD --check-serve`**：**`REPO_RULES=PASS`**；
    - **`audit_wave.py --base HEAD --diagnosis-gate --check-serve`**：**`AUDIT=PASS POW=EXEMPT(diagnosis)`**（`PROD_ZIG: +19 -9 NET=+10`，`SEED_NET=+0`，`unref=0`，`bad_mem=0`，`zig_imp=0`，`std_opaque=0`，`diff_check=ok`，`extra_wt=0`，`serve_procs=0`，`zig_procs=0`）。

## 3. 下步推进（Pilot 3c）

- 维持单原子小切片推进 **P0 Step A Pilot 3c**：识别并将在 `loop` / `<Loop>` 内未逃逸的内联降级 `.map`/`.filter`/`ListOperation.Push`（`zxReserveExclusive`）及 `Template`/字符串拼接临时堆分配路由至 `zx_iteration_allocator`，经小范围试点实测冷 `main`/`execution` 与 `calc.zx` RSS/wall 净收益后再转入 Step B（显式 `copy(expr)` 与禁止隐式 COW 中间态）。
