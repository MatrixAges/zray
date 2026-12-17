# 独立待办计划：Formal Language-Level `Vec<T, N>` SIMD Type, `std:simd`, Dual LLVM/`-fno-llvm` Lowering & Pure-ZX 64B Lookup4 UTF-8 Pilot (`SJ-2`)

> **对应定位**：`SJ-2`（zray 正式语言级 SIMD 向量类型 `Vec<T, N>`、`std:simd` 硬件原语、LLVM/`-fno-llvm` 双模式降级与纯 ZX 64B lookup4 UTF-8 校验试点；依 `AGENTS.md`、`packages/simd/README.md` 与 `docs/zx_simd_json_plan.md` §2.2 走 `--diagnosis-gate`，禁 `RawCode`、禁模板、禁 JSON 专用编译器特判）。
> **当前引导器**：`.zig-cache/verification-tmp/w497-stage3/bin/zxc-bootstrap`（`12.05 MB`）；注意 `packages/core`/`packages/compiler`/`packages/genz`/`packages/lint` 由 `w497-stage3`（`stage0`）编译，内部严禁使用 `SJ-1` 与 `SJ-2` 新语法；`std:bytes` 暂不新增 `Vec` 签名，所有向量访存与硬件操作置于 `std:simd`。
> **关键实证约束**：Zig 0.17.1 AArch64 `-fno-llvm` 不支持 `@Vector(N, T)`（报 `CallAbiIterator.param` / `bad add @Vector`）及 `u8 -| u8`（报 `too big sub_sat u8`）。因此 `Vec<T, N>` 仅当程序含 `Kind.Vector` 时在 `__zray` 中发射 `Vec(n, T)` 为 `if (builtin.zig_backend == .stage2_llvm) @Vector(n, T) else [n]T`，`std:simd` 同口径定义且向量算子/饱和减在非 LLVM 分支走显式标量循环。
> **计划调整记录**：
>
> - M1 实测发现两项遗漏并当场完成定点修复：（1）`packages/napi/src/declarations.zig` 枚举 `Rows.Kind` 补充 `.vector` 分支；（2）`packages/compiler/src/zx/modules/native_names/step.zx` 针对 `Vec<T, N>` 只压入第 1 个标量类型参数以对齐 `canonical/native/type_walk.zx`。`w499-stage1`（`12.18 MB`，`wall=11.03s`，`max_rss=339 MB`）、编译器单测 `386/386`、`packages/cli` 与 `simd.d.zx` 检查已全绿。
> - M2 实测发现三项尾项问题并调整方案如下：（1）`packages/genz/src/analysis/vector_runtime/get.zx` 在动态下标前用 `@as([vecLen(@TypeOf(value))]vecChild(@TypeOf(value)), value)` 转为定长数组，满足 LLVM 禁止 `@Vector` 运行时动态下标的约束；（2）`packages/test/tests/expressions/simd_vectors_test.zig` 将 `@setEvalBranchQuota` 提至 `100000` 并把待循环下标访问的向量字段显式转为 `[n]T` 数组；（3）Zig 0.17.1 `aarch64-macos` `-fno-llvm` 在 `scripts/probe_zig_self_hosted.py` 中本身报错 `UNLOCK_AARCH64_FNO_LLVM=no`（`main_exe` OOM / `signal BUS`），因此 `packages/test/build/simd_vectors.zig` 在 `x86_64` 宿主机保留原生 `-fno-llvm` 编译与执行，而在非 `x86_64` 宿主机改以受支持的 `x86_64-linux-gnu` 目标编译验证全套 `-fno-llvm` 测试产物（并叠加宿主机 `ops`/`pilot` `-fno-llvm` object 编译验证），同时在 `packages/test/tests/expressions/sj2_utf8_pilot/bench.zig` 的 `measure` 循环前加入 16 轮预热以消除首样冷启动抖动。
>   **执行原则**：执行过程中如遇阻塞或实测反馈，须先更新本计划再调整执行，严禁先写完代码后补计划；所有 worker 严禁运行 `zig build` 或使用 worktree。

---

## 模块清单与并发轨道

### Round 1（5 条互不重叠 `--owns` 并发轨道）

- [x] **Track A（`w499_core`）：Core `Kind.Vector`、向量一元/二元操作符与无 OOM 效应判定**
    - `--owns packages/core/src/type_table --owns packages/core/src/expression_table --owns packages/core/src/error_effects/expression/intrinsic.zx --owns packages/core/interfaces/memory/function_descriptors.d.zx`
    - 扩展 `Kind.Vector`（`kind_vector = 12`，`first` 为标量 `TypeId`，`second` 为 `{2,4,8,16,32,64}` 通道数）、`UnaryOperator.{VecSplat,VecReduceMax,VecReduceMin,VecReduceOr,VecReduceAnd,VecReduceAdd}` 与 `BinaryOperator.{VecEq,VecNe,VecLt,VecLe,VecGt,VecGe}`、`model.zig` 校验边界及 `error_effects` 零 OOM 判定。

- [x] **Track B（`w499_semantic`）：类型解析 `Vec<T, N>`、语义解析/归一化/校验与模块/所有权/RX 适配**
    - `--owns packages/compiler/src/zx/frontend/parser/types --owns packages/compiler/src/zx/analysis/semantic --owns packages/compiler/src/zx/modules --owns packages/compiler/src/zx/ownership/ir/reference_type.zx --owns packages/compiler/src/rx/analysis/inference/fields --owns packages/compiler/src/rx/analysis/project/mixed --owns packages/compiler/src/backends/hardware/construction/lower/binary.zx --owns packages/compiler/src/verification/scalar/family.zx`
    - `parser/types` 仅在 `TypeKind.Application` 内接受数字通道参数；`semantic/resolving` 校验 `Vec<T, N>` 双参数与 `T∈{bool,u8..f64}`、`N∈{2,4,8,16,32,64}`；全仓语义/模块/混合/RX/验证遍历严格区分“依赖与重映射只走 `first`、哈希与相等同时比 `first` 与 `second`”。

- [x] **Track C（`w499_analyzer`）：ZX 表达式分析与 Canonical IR 校验**
    - `--owns packages/compiler/src/zx/analysis/analyzer --owns packages/compiler/src/zx/ir/canonical`
    - 支持 `[e0, ...]` 向量字面量、`Vec.splat(v)`、`.eq`/`.ne`/`.lt`/`.lteq`/`.gt`/`.gteq`/`.select(yes, no)`、`.length`/`.reduceMax`/`.reduceMin`/`.reduceOr`/`.reduceAnd`/`.reduceAdd`、常量与动态下标 `v[i]`、按道一元/二元/移位（标量移位数自动 `VecSplat`）/全等及循环复合更新，并对齐 `canonical/expressions` 上界与校验规则。

- [x] **Track D（`w499_genz`）：Genz AST（`@reduce`/`@select`）、`vector_runtime`、类型与表达式结构化降级**
    - `--owns packages/genz/src`
    - 新增 `@reduce`/`@select` 节点与打印 token；按 `program_has_vectors` 按需发射 `zx.Vec` + `zx.vec` 结构化定义（双模式 `@Vector`/`[N]T`，非 LLVM `sat_sub` 用条件分支）；打通 ABI/本地类型降级、`Vec` 字面量、`splat`/归约/按道运算/`compare`/`eql`/`select`/`.length`/`v[k]`/`v[dyn_i]`（零模板、零 `RawCode`）。

- [x] **Track E（`w499_lint_std`）：Lint 语义规则与 `std:simd` 原语实现**
    - `--owns packages/lint/src --owns packages/std/modules.json --owns packages/std/src/root.zig --owns packages/std/src/simd.zig --owns packages/std/interfaces/simd.d.zx`
    - `semantic/widen` 安全跳过向量比较算子；落地纯值零拷贝 `std:simd`（`loadVec16`/`16Padded`/`32`/`32Padded`/`64`/`64Padded`、`tableLookup16`/`Or`、`pairAdd16`、`shufflePrev16`、`movemask16`/`boolMask16`/`movemaskBulk64`、`prefixXor64`），同时支持 ARM64 NEON、x86_64 SSSE3/AVX2/PCLMUL 与 `-fno-llvm` 标量回退。

### Round 2（主控串行构建 + `w499_tests` 测试与 UTF-8 试点 + 全套验收）

- [x] **M1：主控串行构建 `w499-stage1`、`smoke_stage1.py`、编译器单测（`>= 386/386`）与 CLI 重编**
- [x] **Track F（`w499_tests`）：正反例全套测试、`-fno-llvm` 标量对照与纯 ZX 64B Lookup4 UTF-8 试点**
    - `--owns packages/test/build.zig --owns packages/test/build/simd_vectors.zig --owns packages/test/tests/expressions/simd_vectors_test.zig --owns packages/test/tests/expressions/sj2_utf8_pilot`
    - 覆盖全 9 标量×6 通道 runtime/checks/formatter 测试、`-fno-llvm` 编译对照、对照 `std.unicode.utf8ValidateSlice` 与 `zsimdjson/src/utf8.zig` 逐例精度测试，及 `canada.json` / `gsoc-2018.json` / `twitter.json` ReleaseFast 吞吐基准。
- [x] **M2：全部实测通过并收口**：`w499-stage1` `12.18 MB`（`wall=10.99s` `max_rss=340MB`）、`compiler` 单测 `386/386`、`test-simd-vectors` + `test-simd-vectors-no-llvm` + `check-sj2-x86_64-v3` `36/36` 步骤 / `9/9` 测试集、`test-bitwise-wrapping` + `test-expression-runtime` `40/40` 步骤 / `17/17` 测试集全绿；`bench-sj2-utf8-pilot` 实测 `CANADA=131.619 GB/s`、`GSOC=129.815 GB/s`、`TWITTER=59.799 GB/s`；`otool -tV` 证实 `umaxv.16b` + `tbl.16b`、`180` `.zx`/`.rx` `zxc format --check`/`lint` 与 `--report-unreferenced` 全绿。
