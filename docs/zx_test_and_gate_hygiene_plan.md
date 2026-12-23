# 全仓无效测试与测试门控清理收口方案（`TG-1..5`）

> **定位**：系统梳理仓库中已核实的无效/假断言/静默跳过/死掉/重复测试，以及形同虚设、互相打架或存在盲区的测试门控与构建检查项，并给出逐项可执行解决方案与验收口径。
> **核心原则**：零新语言语法、免重编 `stage0`、不降低任何真实质量与安全防线；每批改动按严格互斥文件归属（`--owns`）并行推进、独立验证。
> **排期阶段**：`TG-1..5`（置顶优先，零新语法、免 `stage0`，可独立或与非删 Zig 工具链任务分轨推进）。

---

## 阶段总览

| 阶段       | 范围与目标                                     | 核心涉及文件                                                                                                                                                                                                                                                                                | 预期收益                                                                                               | 验收标准                                                                             |
| :--------- | :--------------------------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | :----------------------------------------------------------------------------------------------------- | :----------------------------------------------------------------------------------- |
| **`TG-1`** | 死测试、死构建脚本与过时残骸物理清零           | `packages/test/tests/plugins/`、`packages/cli/tests/runtime/sort_test.zig`、`packages/test/build/{wasm_protocol,napi_protocol,napi_bindings,simd_semantics}.zig`、15 个孤儿 `packages/test/src/generate_*.ts`、`batch_node_runner.mjs`、`scripts/format.mjs`、`driver_equivalence_test.zig` | 删除失效遗产与零引用死代码，消除构建与维护噪音                                                         | 对应目录/文件物理清除；受影响测试与构建步骤全绿                                      |
| **`TG-2`** | 假断言、自娱自乐测试与静默跳过修复             | `dx46_capacity_exhaustiveness_test.zig`、`request_hooks_test.zig`、`context_provider_test.zig`、`integer_widening_test.zig`、`prototype_test.ts`、`test_probe_zig_self_hosted.py`、`gateway/*_test.zig`、`standard/{json,utf}`、`simd/tests/hash_test.zig`                                  | 消灭永不失败断言与干净环境静默跳过，补实运行时校验                                                     | 相关测试真正校验预期失败/运行时语义，无隐式吞错或无数据静默放行                      |
| **`TG-3`** | 构建图去重、错绑二进制修复与高耗时重复测试瘦身 | 根 `build.zig`、`packages/cli/build.zig`、`packages/simd/build.zig`、`packages/test/build.zig`、`build/consolidate.zig`、`build/runtime.zig`、`library_test.ts`、`store_test.zig`、`cli_help_test.ts`、`skills/http-gateway-benchmark/`                                                     | 消除重复编译与 `rx-tests-check` 空耗，修复 `catalog_checks` 缓存失真与 5,435 次进程冷启动浪费          | `zig build test` 无重复执行、单步名称与实际运行一致、`test-dx123` 绑定图内最新 `zxc` |
| **`TG-4`** | 规则与验证脚本去重收口及脚手架测试瘦身         | `scripts/check_repo_rules.py`、`skills/codex-executor/scripts/audit_wave.py`、`scripts/verify_tier1.py`、`scripts/smoke_stage1.py`、`scripts/test_repo_rules.py`、`scripts/test_verify_scripts.py`                                                                                          | 消除不存在路径空转与双脚本规则漂移，修齐 `verify_tier1` 优化模式与超时矛盾，削减 800+ 行重复脚手架测试 | 规则检查单一事实源生效，`test:rules` 精简快速且不再静默跳过主体用例                  |
| **`TG-5`** | 文档防漂移测试补盲与 GitHub PR CI 门控闭环     | `doc_examples_drift_test.ts`、`.github/tsflows/build.ts`、`.github/workflows/build.generated.yml`、`.github/scripts/verify_standalone.ts`、`package.json`                                                                                                                                   | 让文档防漂移覆盖官网文档与 RX 引用模块，让 PR CI 真实执行单元测试、规则检查与格式校验                  | `doc_examples_drift_test.ts` 覆盖官网并校验正反例；CI 工作流校验与静态检查闭环       |

---

## 第一部分：仓库内无效 / 假动作 / 死掉 / 重复测试全量清单与解决方案

### 1.1 永远不会失败的假断言与自娱自乐测试

1. **对着生成 Zig 源码搜索不可能出现的诊断字眼 + 名不副实测试**
    - **定位**：
        - [packages/test/tests/ergonomics/dx46_capacity_exhaustiveness_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/ergonomics/dx46_capacity_exhaustiveness_test.zig#L109-L168)（及 L265–L266）
    - **问题**：
        - 第 113–140 行号称测试空数组字面量在 push 循环中不触发 `perf-loop-copy` 警告，却只调用 `compileVerified` 并检查生成 Zig `result.source` 中不含 `"perf-loop-copy"` 与 `"ownership-conflict"`。但 `compileVerified` 根本不执行 `compiler.loop_copy` 检查，且所有权冲突会直接返回 `.diagnostic` 而非写入 `.source`（L110、L265–L266 同理），因此即使存在性能拷贝警告也会永远通过。
        - 第 142–168 行测试标题写着 `in structs and loops`，代码里没有任何循环且仅检查 `result == .source`，其覆盖内容已被真实编译执行的 [fs2b_system_memory_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/ergonomics/fs2b_system_memory_test.zig) 完全包含。
    - **解决方案**：
        - 直接调用 `compiler.loop_copy` 检查正例零警告，并补充配对反例确认确实报出 `perf-loop-copy` 诊断；移除被 `fs2b_system_memory_test.zig` 完全覆盖的空壳 `DX-6(1)` 测试或改写为真实循环与运行时校验。

2. **恒真断言 `X or true`、零断言编译测试与丢弃产物的正向测试**
    - **定位**：
        - [packages/test/tests/state/request_hooks_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/state/request_hooks_test.zig#L147)（L147、L365–L372、L548）
        - [packages/test/tests/state/context_provider_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/state/context_provider_test.zig#L234-L531)
    - **问题**：
        - `request_hooks_test.zig:548` 断言 `std.mem.indexOf(u8, entry, "fn main") != null or entry.len > 0`，但前置 `compileRxOk`（L147）已断言 `entry.len > 0`，逻辑退化为恒真式；且未检查 `"MOCK_GET"`、`"/mocked"` 等 `<Provider>` 替身是否真正单态化落地。
        - `request_hooks_test.zig:365-372` 编译后直接 `allocator.free(entry)`，零断言。
        - `context_provider_test.zig:234-531` 的 5 个正向测试编译出 `bundle` 后直接释放，既不检查生成的调用目标也不编译运行。
    - **解决方案**：
        - 删去 `or entry.len > 0`，明确断言单态化后的 Provider 目标函数及模拟常量进入生成产物；为 `request_hooks_test.zig` 并行分支与 `context_provider_test.zig` 至少各补一条端到端编译执行测试。

3. **100% Mock 测自己、从未触碰真实命令的 Python 单测**
    - **定位**：
        - [scripts/test_probe_zig_self_hosted.py](file:///Users/xwd/Documents/MatrixAges/zxc/scripts/test_probe_zig_self_hosted.py#L20-L118)
    - **问题**：
        - `setUp` 全局 mock `probe.subprocess.run`，4 个测试仅核对拼出的命令行参数和环境变量是否与测试内部写死的预期列表一致，既不执行 `zig` 也不验证 `run_bounded.py` 协同行为。
    - **解决方案**：
        - 保留纯参数解析与目标三元组判定精简测试；删除或用受控交叉目标（`-target x86_64-linux` `zig build-obj -fno-llvm`）真实冒烟替换纯 mock 自我验证。

4. **脱离编译器的纯 TypeScript 原型模型互测挂入正式测试集**
    - **定位**：
        - [packages/test/tests/ownership/lifetimes/prototype/prototype_test.ts](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/ownership/lifetimes/prototype/prototype_test.ts#L1-L107)（接入点：[packages/test/build/ownership_lifetimes.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/build/ownership_lifetimes.zig#L35-L43)）
    - **问题**：
        - 挂在正式 `zig build test` 中执行 1 万余次枚举，但从不调用 `compiler` 或 `zxc`，仅将自身目录内的 `plan.ts` 与 `execute.ts` 原型互相对比（同步骤下的 `allocation_test.zig` 已覆盖真实 `zxc` 编译）。
    - **解决方案**：
        - 将 `prototype_test.ts` 从默认 `test_step` 剥离（仅保留 `allocation_test.zig` 在默认测试路径，原型测试保留为按需手动步骤或归档）。

5. **仅靠 `indexOf` 匹配字面字段名的脆弱源码正则/字符串测试**
    - **定位**：
        - [packages/test/tests/ergonomics/integer_widening_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/ergonomics/integer_widening_test.zig#L644-L773)
        - [packages/test/tests/ir/s2c1_midend_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/ir/s2c1_midend_test.zig)、[s2c2_bce_effects_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/ir/s2c2_bce_effects_test.zig)、[s2c2b_inplace_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/ir/s2c2b_inplace_test.zig)、[s4a2_slice_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/ir/s4a2_slice_test.zig)
        - [packages/test/tests/ownership/zc1_projection_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/ownership/zc1_projection_test.zig)、[zc2_borrowing_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/ownership/zc2_borrowing_test.zig)、[zc3_call_thread_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/ownership/zc3_call_thread_test.zig)、[zc4_dx25_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/ownership/zc4_dx25_test.zig)
    - **问题**：
        - `integer_widening_test.zig:644-773` 不编译也不执行生成 Zig，仅校验输出里存在 `@as(i64,` / `@as(u64,` 与输入自带的字段名（`"signed_sum"`、`"zero_ext_sum"` 等），无法验证符号扩展与零扩展运行时结果；中端与零拷贝部分单测高度依赖精确 Zig 语法片段匹配，重构输出格式即误报。
    - **解决方案**：
        - 为 `integer_widening_test.zig` 补齐真实 Zig 编译与运行时符号/零扩展数值断言；将纯字符串匹配的 `ir/` / `ownership/` 用例逐步升级为“运行时结果等价 + 结构化关键不变量（如无意外 `duplicate`/堆分配）”校验。

---

### 1.2 彻底死掉 / 从未运行的孤儿测试与旧残骸

1. **已退役动态插件目录**
    - **定位**：[packages/test/tests/plugins/](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/plugins/run_test.ts#L11)（`bridge_test.ts`、`protocol_test.zig`、`wire_test.zig`、`run_test.ts`、`fixtures/plugin.zig`）
    - **问题**：无任何 `build.zig` 引用，[packages/test/README.md](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/README.md#L116) 已说明静态链接改造后移除，`run_test.ts:11` 引用已不存在的 `packages/compiler/src/runtime/root.zig`。
    - **解决方案**：物理删除 `packages/test/tests/plugins/` 整目录并精简 `packages/test/README.md:116` 注释。

2. **CLI 孤儿单测文件**
    - **定位**：[packages/cli/tests/runtime/sort_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/cli/tests/runtime/sort_test.zig#L1-L51)
    - **问题**：未在 [packages/cli/build.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/cli/build.zig) 或 [generated_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/cli/tests/runtime/generated_test.zig#L191-L195) 导入，且 `@import("runtime")` 已失效；排序能力已由 `packages/test` 覆盖。
    - **解决方案**：物理删除 `packages/cli/tests/runtime/sort_test.zig`。

3. **4 个已废弃的 `packages/test/build/*.zig` 文件**
    - **定位**：[wasm_protocol.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/build/wasm_protocol.zig)、[napi_protocol.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/build/napi_protocol.zig)、[napi_bindings.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/build/napi_bindings.zig)、[simd_semantics.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/build/simd_semantics.zig)
    - **问题**：已被整合进 [packages/test/build.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/build.zig#L89-L170) 的 `targets_runner`，4 个独立文件零引用。
    - **解决方案**：物理删除上述 4 个无用构建文件（保留被 `type_query.zig` 导入的 `query_facade_adapter.zig`）。

4. **15 个孤儿 `packages/test/src/generate_*.ts` 脚本**
    - **定位**：`packages/test/src/` 下共 15 个零引用脚本：
        - `generate_arrow_returns.ts`、`generate_boolean_null.ts`、`generate_callback_arguments.ts`、`generate_concatenation_remaining.ts`、`generate_every_observers.ts`、`generate_for_each_reviews.ts`、`generate_for_updates.ts`、`generate_list_predicates.ts`、`generate_predicate_reviews.ts`、`generate_reduce_fold.ts`、`generate_reduce_observers.ts`、`generate_reduce_trace.ts`、`generate_reduce_without_initial.ts`、`generate_rounding_steps.ts`、`generate_void_originals.ts`
    - **问题**：既未列入 `catalog_check_scripts`，也未被其他脚本引用。
    - **解决方案**：逐一核对其产物是否仍被 `suites.json` 使用——若已被其他生成器合并或产物已移除则物理删除脚本；若仍为有效生成来源则纳入目录核查清单。

5. **无调用方的死脚本模式与不存在路径匹配**
    - **定位**：
        - [packages/test/scripts/batch_node_runner.mjs](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/scripts/batch_node_runner.mjs#L49-L50)（`--syntax-check` 模式 L129–L172、L256）
        - [scripts/format.mjs](file:///Users/xwd/Documents/MatrixAges/zxc/scripts/format.mjs#L17-L20)（扫描不存在的 `legacy/` 目录）
    - **解决方案**：移除 `--syntax-check` 死代码分支与 `legacy/` 匹配模式。

6. **400 余行无引用的废弃 `$store` 常量与旧用例名**
    - **定位**：[packages/test/tests/state/driver_equivalence_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/state/driver_equivalence_test.zig#L137-L545)
    - **问题**：文件仅对现代 `<State>` + `useState` 夹具校验 `store_handles`/`store_get_count` 并测试 `.store.rx` 拒绝，但中间堆放约 400 行零引用的 `legacy_*` `$store` 源码字符串；另外 [packages/test/src/generate_store.ts](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/src/generate_store.ts#L5-L38) 仍生成已下线的 `$store_a.value` 源码经内部 `Context.stores` 测试。
    - **解决方案**：清理 `driver_equivalence_test.zig` 中全部死 `legacy_*` 常量并重命名澄清其只测现代 State 降级；明确保留内部 `Context.stores` 槽位测试边界、清理无关旧命名。

7. **已存在但未接入总测试入口的活跃测试**
    - **定位**：
        - [packages/simd/build.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/simd/build.zig#L16-L35)（5 个单测未接入根目录 [build.zig](file:///Users/xwd/Documents/MatrixAges/zxc/build.zig#L47-L60)）
        - [packages/test/build.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/build.zig#L1397-L1402)（`test-hardware-evaluation` 未挂 `test_step`）
        - [packages/test/build/simd_vectors.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/build/simd_vectors.zig#L8) 与 [writable_buffers.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/build/writable_buffers.zig#L8)（`*-no-llvm` 步骤未挂到主返回值）
    - **解决方案**：在根目录 `build.zig` `test_step` 中补挂 `packages/simd` 的 `test` 步骤；`test-hardware-evaluation` 按环境变量 `ZXC_TEST_YOSYS` 条件提示或保持显式独立步骤；将跨目标可编译的 `*-no-llvm` `build-obj`/Linux 用例接入对应主步骤。

---

### 1.3 依赖未入库 `tmp/` 或静默 `return;` 的伪通过 / 静默跳过测试

1. **依赖 `.gitignore` 忽略的 `tmp/` 外部语料导致干净环境自动跳过**
    - **定位**：
        - [packages/test/tests/standard/json/conformance_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/standard/json/conformance_test.zig#L66-L80)（[standard_json.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/build/standard_json.zig#L10-L12) L77 设 `has_side_effects = true`）
        - [packages/test/tests/standard/utf/execution_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/standard/utf/execution_test.zig#L212-L218)（[standard_utf.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/build/standard_utf.zig#L8-L9) L68 设 `has_side_effects = true`）
        - [packages/simd/tests/hash_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/simd/tests/hash_test.zig#L52-L102)
        - [skills/simd-json-benchmark/zsimdjson/tests/](file:///Users/xwd/Documents/MatrixAges/zxc/skills/simd-json-benchmark/zsimdjson/tests/conformance_test.zig#L135-L190) 与 [skills/simd-toolchain-benchmark/zsimd/tests/](file:///Users/xwd/Documents/MatrixAges/zxc/skills/simd-toolchain-benchmark/zsimd/tests/lexer_test.zig#L551-L553)（其中 `lexer_test.zig:552` 在默认 `zx_corpus_dir == ""` 时**必跳过**）
    - **问题**：无 `tmp/` 实验目录的干净克隆或 CI 环境下默认返回 `SkipZigTest`；且 `standard_json.zig:77` 与 `standard_utf.zig:68` 的 `has_side_effects = true` 让 Zig 每次都强制重跑再跳过，浪费缓存。
    - **解决方案**：
        - 在 `packages/test/` 仓库内沉淀轻量、有代表性的 JSON/UTF/RapidHash 黄金向量（零外部依赖、始终实跑、可缓存、移除 `has_side_effects = true`）；
        - 庞大的外部全量语料对拍单独收口为显式参数/独立步骤，显式请求时若缺少文件直接报错退出，不再静默 `SkipZigTest`。

2. **Windows 平台使用早退 `return;` 伪装通过**
    - **定位**：
        - [packages/test/tests/standard/gateway/tcp_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/standard/gateway/tcp_test.zig#L167-L169)（及 L197、L313）
        - [grpc_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/standard/gateway/grpc_test.zig#L270)、[mqtt_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/standard/gateway/mqtt_test.zig#L382)（及 L494）、[udp_kcp_quic_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/standard/gateway/udp_kcp_quic_test.zig#L175)（及 L205、L441）、[websocket_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/standard/gateway/websocket_test.zig#L345)
    - **问题**：`if (comptime is_windows) return;` 会让测试框架报告 PASS 而非 SKIP（同目录 `tls_pqc_test.zig:261` 与 `pqc_overlay_test.zig:431` 正确使用了 `error.SkipZigTest`）。
    - **解决方案**：统一改为 `return error.SkipZigTest;`，待 Windows IOCP 反应器闭环后再移除跳过。

---

### 1.4 严重重复执行与高耗时浪费测试

1. **`library_test.ts` 连续 5,435 次 `spawnSync` 起子进程重复跑 URL 用例**
    - **定位**：[packages/test/tests/standard/url/api/library_test.ts](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/standard/url/api/library_test.ts#L75-L92)
    - **问题**：5,435 条 URL 用例已在 `runtime-standard` 进程内全量验证过一次，也在 `native_test.ts` 编 15 个原生工程验证过一次，`library_test.ts` 还要为每条用例单独 `spawnSync` 一次外部二进制。
    - **解决方案**：全量 5,435 条语义保留在极快的进程内 `runtime-standard`；`library_test.ts` 改为每个发布导出函数抽取代表性正/反边界样本（或单次批量输入进程），聚焦验证发布库链接与 ABI 边界，大幅压低测试耗时。

2. **`test_repo_rules.py` 800 余行重复测 `zxc` 本体且无二进制即静默跳过**
    - **定位**：[scripts/test_repo_rules.py](file:///Users/xwd/Documents/MatrixAges/zxc/scripts/test_repo_rules.py#L173-L978)
    - **问题**：`ZxcBuiltInEnforcementProofTests` 等测试类耗费约 805 行调用外部 `zxc` 验证 `--no-comments`、`index.zx`、360 行上限、`.const.zx`、`shortcut`、`report-unreferenced` 等，与 [packages/test/tests/semantic_lint/](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/semantic_lint/policy_test.ts) 及 [shortcut_lint_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/ergonomics/shortcut_lint_test.zig) 高度重叠，且未预编 `packages/cli/zig-out/bin/zxc` 时整段静默跳过。
    - **解决方案**：删除 `test_repo_rules.py` 中与 `packages/test` 重复的编译器/Lint 行为证明用例，仅保留 Python 规则函数单元测试与 1–2 个最小 `check_zxc_lint` 代理调用验证。

3. **同目录 100% 重复的 RX Store 测试**
    - **定位**：[packages/compiler/tests/rx/store_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/tests/rx/store_test.zig#L1-L26)
    - **问题**：3 个用例分别与同目录 [root.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/tests/rx/root.zig#L21-L25)、`modules_test.zig:68-72`、`flow_test.zig:84-89` 完全重复。
    - **解决方案**：物理删除 `packages/compiler/tests/rx/store_test.zig` 并移除 `root.zig` 引用。

4. **基准目录复制粘贴的网关协议测试**
    - **定位**：[skills/http-gateway-benchmark/native_reactor/src/gateway_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/skills/http-gateway-benchmark/native_reactor/src/gateway_test.zig)（1,097 行）与 [packages/test/tests/standard/gateway/reactor_test.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/standard/gateway/reactor_test.zig)
    - **解决方案**：避免跨目录维护两份重复测试源码，改为共享底层测试模块或由工作流直接运行 `packages/test` 的 `test-gateway-reactor`。

5. **脆弱的文档字面量与命令数硬编码测试**
    - **定位**：[packages/test/tests/semantic_lint/cli_help_test.ts](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/semantic_lint/cli_help_test.ts#L112-L157)
    - **问题**：硬编码 `entries.length === 17`，并直接 grep `packages/std/README.md` 是否包含 `"FS-1"` 内部阶段代号，新增子命令或整理 README 即误报。
    - **解决方案**：改为以 `zxc --commands-json` 动态对齐 `--help` 与各 CLI 文档的命令路径清单，移除写死总数与内部阶段代号字符串匹配。

---

## 第二部分：无意义 / 走过场 / 存在漏洞的测试门控全量清单与解决方案

### 2.1 保护不存在目录与文件的空气卡点

- **定位**：
    - [scripts/check_repo_rules.py](file:///Users/xwd/Documents/MatrixAges/zxc/scripts/check_repo_rules.py#L28-L30)：`PROTECTED_PATHS = ("packages/genz/src/analysis/uniqueness/atomic",)`
    - [skills/codex-executor/scripts/audit_wave.py](file:///Users/xwd/Documents/MatrixAges/zxc/skills/codex-executor/scripts/audit_wave.py#L64-L77)（及 L265–L271）：同一不存在 `PROTECTED_PATHS`；`MONOLITH_FILES` 中 `analyzer.zig`/`parser.zig` 已不存在；仍在统计已删除的 `.store.rx`。
- **问题**：每次检查都在校验空气目录并报告 `prot_empty=True`，给人虚幻的安全感。
- **解决方案**：立即清理两脚本中已失效的 `PROTECTED_PATHS`、过期 `MONOLITH_FILES` 与退役 `.store.rx` 统计分支（若确有受保护关键源码目录，按当前真实路径重新确认或移除该空检查）。

### 2.2 形同虚设的 `POW=PASS`、可绕过拦截与双脚本规则漂移

- **定位**：
    - [skills/codex-executor/scripts/audit_wave.py](file:///Users/xwd/Documents/MatrixAges/zxc/skills/codex-executor/scripts/audit_wave.py#L210-L217)（L418–L456、L531–L539）
    - [scripts/check_repo_rules.py](file:///Users/xwd/Documents/MatrixAges/zxc/scripts/check_repo_rules.py#L59-L84)（L251–L481）
- **问题**：
    1. `audit_wave.py` 所有数值工作量阈值默认均为 `0`，只要工作区有修改过任意 `plans/*.md` 文件，空改或纯增 Zig 也能打出 `POW=PASS`。
    2. `--diagnosis-gate` 直接放行单文件 `+50` 行上限，且防混杂迁移条件要求“必须同时删 Zig >=50 或删文件 **且** 新增 `.rx/.zx` 文件或加满 150 行”，留有绕过空档。
    3. `audit_wave.py` 与 `check_repo_rules.py` 重复实现了 7 组相同检查（`commit_fn`、`op_switch`、`entries.zig`、`seed`、`git diff --check`、`extra_worktrees`、残留 `serve`/`zig` 进程、`report-unreferenced`），且均依赖单行 diff 正则，会在注释/字符串里误报、换行即可逃逸。
- **解决方案**：
    - 将共享约束收口为 `check_repo_rules.py` 单一实现，`audit_wave.py` 直接复用其函数不再双写；
    - 将虚假的 `POW=PASS` 改为客观输出代码净变化与计划存在性判定（如 `PLAN=OK` + diff 摘要），不再对空改输出虚假工作量证明；
    - 收紧 `--diagnosis-gate` 的 Zig 单文件膨胀上限与迁移检测边界，对多行 Zig/TS 扫描在规则函数内先剥离注释/字符串或做多行匹配；移除非必要 `--skip-zxc-lint` 逃生后门或仅限纯文档分支自动判断。

### 2.3 `packages/test` `catalog_checks` 缓存失真

- **定位**：
    - [packages/test/build.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/build.zig#L1911-L2216)
    - [packages/test/build/consolidate.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/build/consolidate.zig#L50-L78)
    - [packages/test/build/runtime.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/build/runtime.zig#L111-L131)
- **问题**：`catalog_check_inputs` 漏列了绝大部分被 `writeOutput` 比对的目标 `tests/**/*.{jsonl,zx}`、`suites.json`、`upstream/reviews/**` 及 ~31 个导入的模型/工具模块，导致手动修改了已提交 `.jsonl`/`suites.json` 时 Zig 仍复用旧 `.ok` 缓存直接放行；清缓存后又被迫串行导入 179 个 TS 脚本重做静态比对。
- **解决方案**：
    - 将目录一致性自检拆出常规 `zig build test`，提供独立且输入完整登记（通过清单/目录输入保证真实失效）的 `zig build check-catalogs` 步骤，同时补全 `runtime.zig` 3 处 `*_check` 缺失输入。

### 2.4 `build.zig` 重复测试、半成品编译检查、硬编码旧二进制与步骤名误导

- **定位**：
    - 根 [build.zig](file:///Users/xwd/Documents/MatrixAges/zxc/build.zig#L36-L56) vs [packages/compiler/build.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/compiler/build.zig#L211-L265)
    - [packages/test/build.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/build.zig#L437)（`dx123_options` 硬编码 `../cli/zig-out/bin/zxc`）
    - [packages/cli/build.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/cli/build.zig#L155-L166)（多余 `test-native-runtime`）
    - [packages/test/build.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/build.zig#L85-L170)（L1720–L1778）与 [build/runtime.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/build/runtime.zig#L41-L109)
- **问题**：
    - 根 `zig build test` 把 `compiler/tests/rx/root.zig` 编译并跑了两遍；默认 `zig build` 还多编译一个不链接 `zxc_generated_objects` 且从不运行的 `rx-tests-check`。
    - `test-dx123` 读取写死路径 `../cli/zig-out/bin/zxc`，容易测到过期的历史二进制而非当前构图产物。
    - 大量独立命名的 `test-*` 步骤指向同一个打包运行命令，单独触发一个就会拉起整组无关测试。
- **解决方案**：
    - 删去根 `build.zig` 中重复的 `rx_tests` 与半成品 `rx-tests-check`，只保留 `compiler` 自身的 `test` 步骤；
    - `test-dx123` 改用 `cli_dependency.namedLazyPath("zxc")`；
    - 删去冗余过滤步骤 `test-native-runtime`；
    - 将 `targets_runner` / `runtime_json_batch` 等按步骤名传入过滤或各自独立依赖，让单步命令名副其实。

### 2.5 `verify_tier1.py`、`smoke_stage1.py` 与 `doc_examples_drift_test.ts` 的自相矛盾

- **定位**：
    - [scripts/verify_tier1.py](file:///Users/xwd/Documents/MatrixAges/zxc/scripts/verify_tier1.py#L223-L325)（及 L369、L394）与 [scripts/test_verify_scripts.py](file:///Users/xwd/Documents/MatrixAges/zxc/scripts/test_verify_scripts.py#L106-L145)
    - [scripts/smoke_stage1.py](file:///Users/xwd/Documents/MatrixAges/zxc/scripts/smoke_stage1.py#L21-L38)（及 L197–L206）
    - [packages/test/tests/ergonomics/doc_examples_drift_test.ts](file:///Users/xwd/Documents/MatrixAges/zxc/packages/test/tests/ergonomics/doc_examples_drift_test.ts#L51-L57)（及 L179–L184）
- **问题**：
    1. `verify_tier1.py` 用 `ReleaseSafe` 编译 `cli` 后，却切换成 `ReleaseSmall` 跑 `cli test` 并传递对 `packages/test` 几乎无效的 `ZXC` 环境变量，白白重编一遍且未测试真正构建出的 `ReleaseSafe` 产物；同时给内部超时为 240s 的 `watch_test.ts` 设了 120s 外部超时。`test_verify_scripts.py` 只跑了 `--dry-run` 字符串检查，未测试 `smoke_stage1.py` 性能拦截逻辑。
    2. `smoke_stage1.py` 靠 `mtime` 扫 `.zig-cache/o/*/manifests/main.pkg.yaml`，在多模式混用缓存中可能选错清单；使用 `--allow-perf-regression` 时仍会输出 `STAGE1_SMOKE=PASS`。
    3. `doc_examples_drift_test.ts` 只扫 `rules/` 和 `docs/{zx,rx}_design_doc.md`，漏掉了真正的官网用户文档 `packages/website/content/`；且任何包含 `<Call>`/`<State>`/`<Provider>` 引用的 RX 代码块都会早退只跑 `zxc format`（连 `--check` 都未加），完全跳过类型检查、Lint 与反例验证。
- **解决方案**：
    - 统一 `verify_tier1.py` 中 `cli build` 与 `cli test` 的优化模式并直接测试产出二进制，移除无效 `ZXC` 注入（或让需要外置二进制的测试显式收参），将 `CLI watch_test` 超时升至 `300s`；在 `test_verify_scripts.py` 补全 `_parse_time_l_rss_mb` 与超限拦截测试。
    - `smoke_stage1.py` 在 `--allow-perf-regression` 分支输出 `STAGE1_SMOKE=WARN`（或非 `PASS` 标记）避免误报；优先按构建产出显式路径传参而非盲扫最新 `mtime`。
    - 扩展 `doc_examples_drift_test.ts` 纳入 `packages/website/content/` 面向用户文档，并为多文件依赖型 RX 块组装最小虚拟模块桩以真实运行 `zxc check`、`zxc lint` 与反例拦截检查。

### 2.6 GitHub CI 与本地 Git Hook 盲区

- **定位**：
    - [.github/tsflows/build.ts](file:///Users/xwd/Documents/MatrixAges/zxc/.github/tsflows/build.ts#L16-L59) 与 [.github/workflows/build.generated.yml](file:///Users/xwd/Documents/MatrixAges/zxc/.github/workflows/build.generated.yml#L14-L68)
    - [.github/scripts/verify_standalone.ts](file:///Users/xwd/Documents/MatrixAges/zxc/.github/scripts/verify_standalone.ts#L32-L84)
    - [package.json](file:///Users/xwd/Documents/MatrixAges/zxc/package.json#L8-L25)
- **问题**：
    - 主 PR CI 只编译发行包并运行 3 个 `docs/2026-10-03/` 历史单文件例子，从未执行 `zig build test`、`packages/simd` 测试、`check_repo_rules.py`、`test_repo_rules.py` 或 `format:check`，也没有验证 `.rx`/`.state.zx` 多文件应用。
    - `package.json` 中的 `format:zray:check` 漏掉了 `packages/test/` 下的 `.zx`/`.rx` 测试夹具。
- **解决方案**：
    - 在 `.github/tsflows/build.ts` 中补齐核心单元测试、规则检查与格式校验 job 并重新生成 `build.generated.yml`；
    - 将 `verify_standalone.ts` 依赖的夹具迁出临时日期文档目录至稳定夹具目录，并增补 `.rx` + `.state.zx` 独立编译运行校验；
    - 将 `packages/test` 纳入 `format:zray:check`（排除刻意测试错误格式的反例目录）。

---

## 第三部分：分阶段执行路线（`TG-1..5`）

1. **`TG-1`（死测试、死构建脚本与过时残骸物理清零；零风险速赢，可立即并行）**
    - **归属文件**：`packages/test/tests/plugins/`、`packages/cli/tests/runtime/sort_test.zig`、`packages/test/build/{wasm_protocol,napi_protocol,napi_bindings,simd_semantics}.zig`、15 个孤儿 `packages/test/src/generate_*.ts`、`packages/test/scripts/batch_node_runner.mjs`、`scripts/format.mjs`、`packages/test/tests/state/driver_equivalence_test.zig`、`packages/test/README.md`。
    - **验证**：`python3 scripts/check_repo_rules.py --files --skip-zxc-lint`、`python3 -m unittest discover -s scripts -p 'test_*.py'`、受影响包 `zig build test`。

2. **`TG-2`（假断言、自娱自乐测试与静默跳过修复；2 轨并行）**
    - **轨 A（假断言补强）**：`dx46_capacity_exhaustiveness_test.zig`、`request_hooks_test.zig`、`context_provider_test.zig`、`integer_widening_test.zig`、`ownership_lifetimes.zig` / `prototype_test.ts`。
    - **轨 B（消除静默跳过与内置轻量语料）**：`gateway/*_test.zig`（Windows `SkipZigTest`）、`standard/{json,utf}`、`simd/tests/hash_test.zig`、`skills/simd-*/tests/`。
    - **验证**：定向执行 `test-dx46`、`test-state`、`test-integer-widening`、`test-loan-lifetime-prototype`、`test-gateway-reactor`、`test-standard-json`、`test-standard-utf` 与 `packages/simd` 测试全部真实跑过（0 伪跳过）。

3. **`TG-3`（构建图去重、错绑二进制修复与高耗时重复测试瘦身；2 轨并行）**
    - **归属文件**：根 `build.zig`、`packages/cli/build.zig`、`packages/compiler/tests/rx/`、`packages/simd/build.zig`、`packages/test/build.zig`、`packages/test/build/{consolidate,runtime}.zig`、`packages/test/tests/standard/url/api/library_test.ts`、`packages/test/tests/semantic_lint/cli_help_test.ts`。
    - **验证**：根 `zig build test`、`zig build check-catalogs`（完整缓存失效检验）、`test-dx123`、`test-url-api-library` 耗时与通过数对比、`test-semantic-lint`。

4. **`TG-4`（规则与验证脚本去重收口及脚手架测试瘦身；串行或单轨推进）**
    - **归属文件**：`scripts/check_repo_rules.py`、`skills/codex-executor/scripts/audit_wave.py`、`scripts/verify_tier1.py`、`scripts/smoke_stage1.py`、`scripts/probe_zig_self_hosted.py`、`scripts/test_*.py`。
    - **验证**：`pnpm run test:rules`、`python3 scripts/check_repo_rules.py --files`、`python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve` 与 `verify_tier1.py --dry-run` / 实测通过。

5. **`TG-5`（文档漂移测试补盲与 PR CI 门控闭环；最后收口）**
    - **归属文件**：`packages/test/tests/ergonomics/doc_examples_drift_test.ts`、`.github/tsflows/build.ts`、`.github/workflows/build.generated.yml`、`.github/scripts/verify_standalone.ts`、`package.json`。
    - **验证**：`zig build test-doc-examples`（覆盖官网文档与 RX 引用）、`bun run --cwd .github check`、`pnpm run format:check`。
