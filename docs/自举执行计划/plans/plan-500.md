# 独立待办计划：Writable Local Buffers, Internal Trusted UTF-8 Slice, Stage 1 Scanner Pilot & Tier 2 `stage0` Promotion (`SJ-3`)

> **对应定位**：`SJ-3`（在 `genz/zx/uniqueness` 独占所有权保护下新增 `Array.withCapacity` / `Array.filled` 与零重分配原地写入 `buf[i] = v` / `appendAssumeCapacity` / `appendSliceAssumeCapacity` / `assumeCapacitySlice`，新增 `std:` 内部受控可信 UTF-8 切片转换 `encoding.trustValidatedUtf8Slice` 与编译器/Lint 越权拦截，新增 `simd.boolMaskBulk64`，落地纯 ZX 64B JSON Stage 1 扫描试点 `>= 11.0 GB/s`，并执行 Tier 2 三阶段不动点晋升新 `stage0` `<= 13.00 MB`；依 `AGENTS.md` 与 `docs/zx_simd_json_plan.md` §2.3 走 `--diagnosis-gate`，禁 `RawCode`、禁模板、禁 JSON 专用编译器特判）。
> **当前引导器**：`.zig-cache/verification-tmp/w497-stage3/bin/zxc-bootstrap`（`12.05 MB`）；注意 `packages/{core,compiler,genz,lint}` 由 `stage0` 编译，内部严禁使用 `SJ-1`、`SJ-2` 与 `SJ-3` 新语法。
> **执行原则**：先做计划再实施；执行中如遇阻塞或实测反馈，先更新本计划再调整执行，严禁先写代码后补计划；所有 worker 严禁运行 `zig build`/`zig test` 或使用 worktree。

---

## 模块清单与并发轨道

### Round 1（4 条互不重叠 `--owns` 并发轨道）

- [x] **Track A（`w500_core`）：`expression_table`、`error_effects` 与描述符扩展**
    - `--owns packages/core/src/expression_table --owns packages/core/src/error_effects/expression/intrinsic.zx --owns packages/core/interfaces/memory/function_descriptors.d.zx`
    - 新增 `UnaryOperator.ArrayWithCapacity` (`41`)、`BinaryOperator.ArrayFilled` (`29`) 与 `CollectionKind.{AppendAssumeCapacity, AppendSliceAssumeCapacity, AssumeCapacitySlice}` (`15..17`) 的编解码、上界校验与描述符签名；`error_effects/expression/intrinsic.zx` 中 `ArrayWithCapacity`/`ArrayFilled` 映射 `bit_out_of_memory`，三种 `*AssumeCapacity*` 操作零错误位返回（无 OOM / Overflow / IndexOutOfBounds）。

- [x] **Track B（`w500_analyzer`）：前端分析 `Array.*` / `*AssumeCapacity*`、Canonical IR 校验与 `trustValidatedUtf8Slice` 边界拦截**
    - `--owns packages/compiler/src/zx/analysis/analyzer --owns packages/compiler/src/zx/ir/canonical --owns packages/compiler/src/zx/ownership --owns packages/compiler/src/backends/hardware`
    - 支持静态构造 `Array.withCapacity(cap)` 与 `Array.filled(len, value)`（禁止含 capability 元素）；支持列表容量写入方法 `appendAssumeCapacity` / `appendSliceAssumeCapacity`（允许对 `u8[]` 追加 `string`） / `assumeCapacitySlice`（均直接返回 `T[]`）；补齐 Canonical IR `unary_builtin` / `operators` / `operation` 校验、`ownership` 与 `backends/hardware` 枚举完备性；在 `analyzer` 导入解析路径拦截非 `std/src/`、`packages/std/src/` 模块调用 `encoding.trustValidatedUtf8Slice`。

- [x] **Track C（`w500_genz`）：结构化 `@memset`、唯一性/所有权硬防线与零重分配缓冲降级**
    - `--owns packages/genz/src`
    - 新增结构化 `@memset` AST 与 printer token（禁 `RawCode`/模板）；扩展 `uniqueness` 与 `state/list` 选择使 `Array.withCapacity`/`Array.filled`/`*AssumeCapacity*` 保留寄存器友好的 `Slice(T)` 表示并追踪 `frontier`/`in_place` 唯一性；在 `loop_copy` 为 `*AssumeCapacity*` 强制开启硬性 `error[ownership-conflict]` 守卫；结构化降级 `Array.withCapacity`/`Array.filled` 与零重分配 `@memcpy`/原地写路径。

- [x] **Track D（`w500_std_lint`）：`std:encoding` / `std:simd` 扩展与 Lint 边界检查**
    - `--owns packages/std/src/encoding.zig --owns packages/std/interfaces/encoding.d.zx --owns packages/std/src/simd.zig --owns packages/std/interfaces/simd.d.zx --owns packages/lint/src`
    - 在 `std:encoding` 新增零开销 `trustValidatedUtf8Slice(bytes)`，在 `std:simd` 新增 ARM64 NEON / x86_64 / `-fno-llvm` `boolMaskBulk64`；在 `packages/lint/src` 添加非 `std/src/`、`packages/std/src/` 调用 `trustValidatedUtf8Slice` 的语义 Lint 拦截并确保全部分支完备。

### Round 2（主控串行构建 + `w500_tests` 测试与 Stage 1 试点 + Tier 2 `stage0` 晋升）

- [x] **M1：主控串行构建 `w500-stage1`（`12.20 MB`、`STAGE1_SMOKE=PASS wall=11.62s max_rss=343MB`）、重编 CLI 与 `compiler` 单测（`386/386`）**
- [x] **Track E（`w500_tests`）：可写缓冲正反例、所有权冲突/越权拒绝、`-fno-llvm`、Stage 1 对等校验与吞吐基准**
    - `--owns packages/test/build.zig --owns packages/test/build/writable_buffers.zig --owns packages/test/tests/expressions/writable_buffers_test.zig --owns packages/test/tests/expressions/sj3_stage1_pilot`
    - 覆盖 `CountingAllocator` 单次分配验证、`checkAllAllocationFailures` 零泄漏、`std/src/json/...` 内部 `trustValidatedUtf8Slice` 零拷贝指针验证、非唯一写入 `ownership-conflict`、非 `std/src/` 调用 `trustValidatedUtf8Slice` 编译器与 Lint 双拒、纯 ZX 64B Stage 1 与 `zsimdjson/src/stage1.zig` 逐位/逐错误对齐测试、`-fno-llvm` 与 `x86_64_v3` 验证。
- [x] **M2：实测 Stage 1 试点 `>= 11.0 GB/s` 与 `otool -tV` 热循环零重分配、回归套件（`test-simd-vectors`/`test-bitwise-wrapping`/`test-expression-runtime`/`test-standard-json`）、Tier 2 三阶段不动点晋升新 `stage0`（`<= 13.00 MB`）、`format`/`lint`/`unref`、`--diagnosis-gate`、`REPO_RULES`、更新文档并全量提交推送**
    - 实测结果：`CANADA_PILOT_GB_S=12.071`（ref `12.102`，99.7%）、`GSOC_PILOT_GB_S=12.852`（ref `13.808`，93.1%）、`TWITTER_PILOT_GB_S=11.171`（ref `11.478`，97.3%，`>= 11.0 GB/s`）；ARM64 `otool -tV` 确认 `addp.16b`/`tbl.16b`/`pmull.1q`/`rbit`/`clz` 与热循环零重分配；Tier 2 `w500-stage2 == w500-stage3`（SHA-256 `a48057c2c10cbfbeec18bb8977d5b62a8605b27365b2acc18b9ef7e82f2a10fd`、`12.20 MB` / `12,788,336 B` <= `13.00 MB`）、`STAGE1_SMOKE=PASS wall=11.69s max_rss=341MB`；`boot_cold=99.50s / 1,175.3 MiB`、`calc cold=7.11s / 312.2 MiB`（`167,304 B`，输出 `42`）；CLI `18,503,360 B`、`test:rules` `53/53 OK`、`REPO_RULES=PASS`、`AUDIT=PASS`。

### M2 实测反馈与计划调整（先改计划再执行）

- **根因定位（`test-writable-buffers` 首次失败）**：
    1. `executeIn`（`public_entries.rx` 中 `aggregate: false`）与标量输入/输出但局部使用可写缓冲的函数（`function_layout.enter == false`）默认以 `state_active = false` 编译，导致 `Slice(T)` 未选中、`.cap` 丢失并在 `assume_capacity.zx` 触发 `error[ownership-conflict]: expected unique list storage`。
    2. 解决轨道（仅改 `packages/genz/src` 通用路径，保持 `w497-stage3` 语法兼容）：新增 `uses_capacity` 扫描（识别 `ArrayWithCapacity` / `ArrayFilled` / `AppendAssumeCapacity` / `AppendSliceAssumeCapacity` / `AssumeCapacitySlice`），对 `aggregate` 路径传入 `force_state`，对非 `aggregate` 路径启用 `abi_state`（函数体内部以 `state_active = true` / `Slice(T)` 运行，仅在函数入口参数通过 `StateValueMode.ValueLayout`、函数返回通过 `StateValueMode.Layout` 与 `AbiType` 衔接）；同步补齐 `packages/core/src/ir.zig` 中缺失的 `SJ-1..3` `Operator` / `ListOperation` / `unary.operator` 枚举成员，并在 `packages/core/src/expression_table/row.zig` 增加编译期数量与映射一致校验防漏。
    3. 性能实测与调优步骤：修通 `genz` + `ir.zig` 后已跑通 `writable-buffers`、`test-writable-buffers-no-llvm`、`check-sj3-x86_64-v3`；纯 ZX 单遍融合首轮提速后实测为 `CANADA_PILOT_GB_S=5.421`（ref `12.134`）、`GSOC_PILOT_GB_S=9.751`（ref `13.818`）、`TWITTER_PILOT_GB_S=8.233`（ref `11.561`），距离 `11.0 GB/s` 仍有差距；且 `compiler_test.zig` 内联源码缺少空行触发 `.spacing`。结合反汇编进一步调整：
        - `packages/std/src/simd.zig` 为 `prefixXor64` 补齐 ARM64 NEON `pmull` 快速路径；
        - `scan.zx` 将 64B 主循环（`pos <= limit`）与 `< 64B` 尾部完全拆分，消除循环内条件分支、栈结构体拷贝与 `loadVec16` 逐块边界检查，并将 `pending` 位排空改为 4 路投机展开 + `assumeCapacitySlice(target_len)`，同步修复 `compiler_test.zig` 用例空行以通过 `compileProjectVerified`。
    4. 收口前诊断纠偏与最终打磨（依 `docs/behavior_health_diagnosis.md` 2026-12-17 06:51）：
        - 还原误被无参 `zxc format --write` 格式化的 `packages/cli/tests/` 与 `packages/test/tests/`（885 个无关测试文件）并清理仓库根目录残留 `.gemini/` 与 `.codex_prompt_w500.txt`，恢复 `git diff --check` 洁净；
        - 对 `scan.zx` 进行 1 轮最终打磨：用 `match { bits.isZero => s.indexes, _ => loop(...) }` 保护 64B 循环内的位排空，将 `bits.onesCount` 移入非零分支避免空块执行 `cnt+addv` 并允许与位提取重叠执行，同时把每次循环位写入由 4 位扩为 8 位展开（预分配改为 `in.length + 72`），进一步提升高密度 `canada.json` 吞吐与 `twitter.json >= 11.0 GB/s` 裕度（如发生回退则回滚至已达标 4 位版本）；
        - 在 M2 Tier 2 `stage0` 晋升阶段同步补测 `calc.zx` 与 `zxc-bootstrap` 全冷端到端 `zray -> bin` 耗时与峰值 RSS，并确认 `smoke` 耗时稳妥 `< 12.00s`。
