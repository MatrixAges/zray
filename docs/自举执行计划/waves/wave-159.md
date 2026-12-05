# Wave 159 验收档案

> 基线提交：`c4ed2975a` · 阶段属性：**纯 Carbon 诊断整改波（`todos_diagnosis.md` 优先收口，零提前自举删 Zig）** · 验收档位：**Tier 1（增量 `stage1` + 冒烟 + `compiler` / `pkgs` / `cli` 单测与构建 + `test-frontend` 6,693/6,693 + 增量/Watch/Target/Package/Parallel 套件 + CLI 端到端冒烟）**
> 固定 `stage0` 引导器继续钉选 Wave 156 Tier 2 里程碑产物 `.zig-cache/verification-tmp/wave156-stage2/bin/zxc-bootstrap`（SHA-256 `6d250b2e443c5ca302f67b3344f0a36f986e7082f46f487223bc60ccd4ff4c77`）；`pkgs`/`cli`/`test` 目标因 `--standard-abi` 已含 `timeout_ms`/`max_redirects` 字段，统一以本波新编 `packages/compiler/zig-out/bin/zxc-bootstrap`（`stage1`）作为 `-Dstage0`。

## 一、本波变更与三轨 + 集成修复收口

1. **Track 1（`Stage 4B / S4-B2` — `<Parallel>` 并发 I/O、无锁只读 `<Store>` 放行与 Chase-Lev 工作窃取池，`packages/core/src/parallel.zig`, `packages/compiler/src/rx/analysis/flow_compile.zig`, `packages/compiler/src/zx/{frontend.zig,ir/**}`, `packages/genz/src/{analysis/{parallel,statements},zx/statements/traversal}/**`, `packages/test/tests/rx/inference/parallel/{capability,task}_test.zig`）**：
    - `core/src/parallel.zig`：全局单互斥锁任务队列升级为每线程私有 Chase-Lev 环形双端无锁队列（本地 LIFO `pushBottom`/`popBottom`，窃取者 FIFO `stealTop` + Vyukov 注入队列），提取 `makeJob` 消除重复 `@ptrCast` 并补齐 `spread()` 局部环形队列满额时本地内联执行兜底。
    - `compiler/src/rx/analysis/flow_compile.zig`、`zx/ir/canonical/{program_pure_check.rx,program_purity.zx,stores/readonly.zx,functions/{analyze,calls,conditional},scopes/prepare.rx}`、`zx/ir/validate.zig`：`programParallelSafe` 与 `scopes/prepare.rx` 对 `<Parallel>` 及其嵌套 `<Task>` 放行 `external.concurrent == true` 纯值 I/O 与无写锁只读 `<Store>` 读取（传递 `readonly_stores: true`），同时严格拒绝 `<Parallel>` 内含 `setter={[$store.*]}`。
    - `genz/analysis/{parallel,statements}/**`：生成 `<Parallel>` 分支 `io` 与只读 `store_context` 透传、共享工作上下文字段及并发返回合并；更新 `packages/compiler/tests/ir/validate_test.zig` 与 `packages/test/tests/rx/inference/parallel/{capability,task}_test.zig` 校验期望与只读 Store / setter 拒绝用例。
2. **Track 2（`Stage 4D / S4-D1` — CLI 增量构建、`--watch` 事件驱动与 `fmt`/`lint` 单次解析并发化，`packages/cli/**`, `packages/lint/src/layout/**`, `packages/compiler/src/{root.zig,zx/frontend/{module_result.zig,syntax/program/order/**}}`）**：
    - `cli/build/native.zig` & `cli/build/lru.zig`：移除 `json(bundle.modules)` 全量序列化，改为流式 Blake3 模块树指纹；新增 `.zxc/build/lru_manifest.bin` 16 项 LRU 缓存淘汰管理；`cli/rx/load.zig` 为 `check-rx` 增加跨条目共享 `WorkspaceSnapshot`。
    - `cli/watch/{events.zig,driver/**}`：新增 `kqueue`（macOS）与 `inotify`（Linux）原生文件监听 + 30ms 去抖批量定向失效（`allocator.dupeSentinel` 零多余强制转型），`storage.zig` 持久化 `SemanticCache` 与 `GenerationCache`。
    - `compiler`（`root.zig` `checkAndFormatSource`、`module_result.zig` `checkStyle`/`checkFiltered`、`order/{document,document_layout,document_spacing}.rx`、`remap_{offset,spacing,spans}.zx`）、`cli/lint/{source*,batch.zig}`、`lint/src/layout/**`（$O(T)$ `partners` 匹配边界与 `flat_width_suffix` 后缀宽表）：将原三次重解析合并为单次前端解析+间距重映射，并通过 `batch.zig` 开启多路径/目录并发 `fmt`/`lint`。
3. **Track 3（`Stage 4D / S4-D3` — `packages/test` 测试二进制合流与单进程 Node 批量运行器，`packages/test/{build.zig,build/**,scripts/**,tests/incremental/generation_runtime/fixture.ts}`）**：
    - `packages/test/build/{consolidate,runtime,source_inputs,loan_report}.zig` 与 `build.zig`：按子系统合流零碎测试可执行体（~767 -> ~19 个，同时完整保留 309 个原有 `zig build test-*` 步骤名），`runtime.zig` 经 `scripts/batch_compile_suites.mjs` 批编译 537 套测例为 6 组产物，并以 `.ok` 印记文件 + `source_inputs.zig` 消除全部 52 处 `has_side_effects = true`；修复 Zig 0.17.1 `@typeInfo`/`b.root`/相对路径。
    - `packages/test/scripts/batch_node_runner.mjs`：落地 `--check`、`vm.compileFunction` `--syntax-check` 与 `node:worker_threads` `--suites`（移除 Worker 不支持的 `--expose-gc` 显式透传，继承父进程 V8 标尺）；更新 `tests/incremental/generation_runtime/fixture.ts` 生成超过 `small_inline_budget` 的分模块 `helper.zx` 以稳定验证 3 文件切分增量缓存。
4. **集成顺手根治 3 项既有前置缺陷**：
    - `packages/compiler/src/zx/modules/project/execution/entry.zig`：在返回 `Analysis.Result` 前同步刷新 `result.arena = project.arena.*;`，消除 `Rule.executeIn`/`publishEntry` 跨 Arena 新页分配时丢弃头节点导致的 `10,728` 字节泄漏（使 `test-frontend` 5 项空 `return` 测例 0 泄漏通过）。
    - `packages/test/tests/language/expressions/match/scalar_types.jsonl`：将 `enum_missing_default` 期望阶段由过时的 `"parse"` 更新为 `"analyze"`（对齐提交 `1fd58b851` 将穷举/默认分支检查迁入分析器 `subject.zx` 的现有契约）。
    - `packages/genz/src/analysis/{simd/execute/{from_consumer.zx,run.rx},store/{epoch/types,epoch/reader,storage/shared}.zx}`：修复 `simd` 空 `placement` 时误发 `zx_scratch_allocator` 与 3 纪元 `<Store>` `u64` 原子字段在 `wasm32` 下超位宽失败的回归。

## 二、门禁审计与统计

- `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`：`AUDIT=PASS POW=EXEMPT(diagnosis) GATE=diagnosis BASE=HEAD FILES_ZIG=21`
    - **总 Zig 净变化（本波为诊断期 Chase-Lev / 事件 Watch / 测试合流扩展）**：`+1,288`（`+1,442 / -154`）
    - **单文件最大 Zig 净增**：`+315`（`packages/cli/src/cli/watch/events.zig`，诊断期 `--diagnosis-gate` 豁免自举 `+50` 上限）
    - **seed Zig 净变**：`+0`
    - **有效 RX/ZX 净变化**：`+532`（有效 `+742 / -210`，原始 `+1,022 / -263` 净 `+759`，新增 `7` 文件，`unref=0`，`micro_wrap=0`）
    - **防退化边界**：`ptrCast=+0(+1/-1)`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=+0(+0/-0)`、`entries=+0`、`prot_empty=True`、`diff_check=ok`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`
- `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`：`REPO_RULES=PASS`
- `.zx`/`.rx` 校验：本波涉及 `packages/{core,lint/src/layout,cli/src/cli/lint/source,compiler/src/zx/{frontend/syntax/program/order,ir/canonical},genz/src/analysis/{parallel,simd,store,statements}}` 的全部 `.rx`/`.zx` 文件通过 `./packages/cli/zig-out/bin/zxc fmt --check`，`packages/cli/src/cli/lint/source` 与 `packages/lint/src/layout` 通过 `zxc lint`。

## 三、构建与回归验收

- **最终源码修改后的全量通过项**：
    - `packages/compiler` `bootstrap-stage`（from `wave156-stage2`，`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）：`24/24` 步 PASS；`scripts/smoke_stage1.py --timeout 30`：`STAGE1_SMOKE=PASS`（`elapsed=10.2s`，`5013 modules analyzed, 3735 generated`）。
    - `packages/compiler` `zig build test -Doptimize=ReleaseSafe -Dgenerated-partitions=4`：`28/28` 步、`378/378` 测试 PASS（含 `validate_test` 与 `format_test` single-pass 新增单测）。
    - `packages/pkgs` `zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=4`：`7/7` 步 PASS。
    - `packages/cli` `zig build test`（`99/99` 步、`35/35` 测试 PASS）& `zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=4`（`69/69` 步 PASS）。
    - `packages/test` `test-frontend`（`-j2`）：`26/26` 步、`6693/6693` 测试零泄漏 PASS。
    - `packages/test` 批量 A（`test-generation-runtime`, `test-watch-recovery`, `test-watch-headers`, `test-contracts`, `test-type-validation`, `test-rx-parallel-inference`）：`99/99` 步、`106/106` 测试 PASS（含 11 条新诊断文案、只读 `<Store>` 并发放行及 `setter` 拒绝用例）。
    - `packages/test` 批量 B（`test-persistent-cache`, `test-watch-library`, `test-package-http`, `test-package-archive`, `test-package-manifest`, `test-simd-semantics`, `test-napi-bindings`, `test-napi-protocol`, `test-wasm-protocol`）：`82/82` 步 PASS（验证 `targets_js_wasm_napi_small.ok` 单进程 Worker 执行与 `.ok` 印记）。
    - **真实 CLI 端到端冒烟**（`./packages/cli/zig-out/bin/zxc`）：对混合项目执行 `fmt --write`、`lint`、`check-rx` 与 `build`（实测生成 76 字节 `.zxc/build/lru_manifest.bin`），并运行生成二进制同时读取 `$store.cache.snapshot.base` 与 `<Parallel>` 内 `std:time.monotonicNs()`，准确输出 `42`。
- **最近一次源码微调前（仅差 `entry.zig` 返回 `arena` 头刷新 2 行）已全量通过的关联套件**：
    - `test-arena`（`ReleaseSafe`）：`30/30` 步 PASS；`test-gateway`、`test-rx-state-app`、`test-rx-parallel`、`test-rx-parallel-floating`、`test-rx-parallel-inference`：`1043/1043` 步 PASS（含 90 项 Gateway 协议/并发测试及多组 452 项浮点并行扫描）。
    - （备注：冷构建下整组 `test-runtime` / `test-rx-store-runtime` / `test-rx-parallel-floating` 单批超出 `-j2` 180s–360s 子命令超时盒，留待下波拆组或 Tier 2 独立复验。）
