# Wave 161：Stage 2B Phase 2B-2b + 2B-3（`CanonicalStruct` 值优先 ABI 原子切换与 Tier 2 全量验收）

> **类型**：Tier 2 纯诊断里程碑波（不计自举删行门槛）｜ **基线**：`master@6e15974bf` ｜ **固定引导器**：`.zig-cache/verification-tmp/wave161-stage2/bin/zxc-bootstrap`（SHA-256: `07a41c52385724077fbb1513ab30eb3c6cbce52b87f1ceb7f6389f6043c52a7f`）

## 1. 本波完成范围

1. **原子切换单一值优先 `CanonicalStruct` ABI（[todos_diagnosis.md](../../todos_diagnosis.md#L190) `[x]`）**：
    - 将 `.d.zx` 原生边界、`zxc_abi.native.<mod>`、`zxc_abi.layouts.<mod>` 与 `entry`/`public` 门面 `Input`/`Output`/`executeIn` 统一切换为单一值优先 `CanonicalStruct`（消除多余指针/装箱跳转与冗余 `@ptrCast`，`GOV ptrCast=-193 (+31/-224)`），解除 `element_storage.zx` `!visible_row` 与 `frozen.zx` `!built` 残留保护，并保留最小 `comptime` `stage0` 兼容（`packages/std/src/abi.zig`、`core`/`std`/`genz/src/zx`/`compiler`）供下一波（`Phase 2B-3 收尾`）基于新引导器一次性退役。
    - 直切 `packages/cli`、`packages/lint`、`packages/pkgs`、`packages/compiler/src/backends/hardware/root.zig` 及 `packages/test` 消费方与生成测试适配。
2. **关键根因修复**：
    - **`packages/compiler/src/zx/modules/native/prepare.rx`**：在 `normalizing/normalize` 后通过 `analysis/semantic/resolving/publication/index_names` 重建 `cache_index` 并重置 `delta_index: null`，修复 `native-mixed` `IndexOutOfBounds`；保留 [resolved.zx](../../../packages/compiler/src/zx/analysis/semantic/resolving/publication/resolved.zx) 原边界不绕过，并在 [project_test.zig](../../../packages/compiler/tests/modules/project_test.zig) 新增单测。
    - **`packages/compiler/src/library/root.zig`**：`module()` 复制 entry 时同步 `entry.functions = self.program.functions`，修复 `test-store-ownership-proof` 伪造摘要校验。
    - **Store / Sparse / NAPI 值优先适配**：
        - `packages/genz/src/analysis/{statements/emit/sparse_setup.zx,store/claim/slot_parameters.zx,store/adapter/resolve_slot.zx,store/request/execute/resolve_slot.zx}` 直接传值调用 `zxResolveStoreSlot(slot, candidate)` 并以 `std.meta.eql` 比对；
        - [sparse_publish.zx](../../../packages/genz/src/analysis/store/transaction/sparse_publish.zx) 将 `allocator.create(@TypeOf(in.old.*))` 堆分配替换为可变局部绑定 `var zx_sparse_object = in.old`；
        - [plan/child.zx](../../../packages/genz/src/analysis/host/node/napi/plan/child.zx) 对非可选值字段使用 `@typeInfo(parent)` 条件解指针提取子类型；
        - 同步更新 `packages/test/src/emit_store_tests.ts` 及 `packages/test/tests/{incremental/native_runtime/mixed/runtime_test.zig,library_publish/fixtures/store/consumer/{initial_test,host_test}.zig,ownership/cached/runtime/isolation.zig,collections/{modular_loop/model.zig,value_return/*},stores/loop/batch_test.zig}` 断言与消费边界。
3. **规则与配置同步提交**：
    - 将用户直接更新的 5 份规则/配置/日志一并纳入本波全量提交：`AGENTS.md`、[代码规范.md](../../../rules/代码规范.md)、[swarm-orchestrator/SKILL.md](../../../skills/swarm-orchestrator/SKILL.md)、[relay_goal_session.py](../../../skills/codex-executor/scripts/relay_goal_session.py)、[user_request.log](../../user_request.log)。

## 2. Tier 2 三阶段自编译与全清单逐字节一致性

- **`wave161-stage1`**（由 `wave156-stage2` 编译）：SHA-256 `aeb0cb17fb97a7c8fa3421601760cbc4b80d592e107535de9eabc561d1cd2863`；单清单冒烟 `STAGE1_SMOKE=PASS (10.6s)`。
- **`wave161-stage2` == `wave161-stage3`（严格不动点）**：SHA-256 `07a41c52385724077fbb1513ab30eb3c6cbce52b87f1ceb7f6389f6043c52a7f`。
- **5 清单 + `standard_abi` 逐字节校验（`PARITY_SUMMARY total_files=12342 exact=True`）**：
    - `collections`: `75/75` (`sha256=380f8da53ff29c36eae03f65602ded38b36de44ddbf2da59ee916063c5250bf6`)
    - `execution`: `3955/3955` (`sha256=9aa2d06ec55646153437b6e2e78f6e10edd12ae3d9cde234ab779dcd738d64a4`)
    - `growth`: `131/131` (`sha256=af458294a06776a69e386837a7ff05ad24be5dd2bac181c04666832a284fec6b`)
    - `host`: `219/219` (`sha256=7ee9ff15c4fb7ca3a09bc90c53e6d1fa251488ae3a91b4f4b7b4d2cb379e3942`)
    - `main`: `7962/7962` (`sha256=f41285c6ff25f0cb3ead6174c40561f9215400106609188c967287fe8ce14b56`)
    - `standard_abi`: `s1==s2==s3=True` (`sha256=e9b1e275562bcd8b47d9bcb4785be69ae02b484834c9dc10f64f4dfaade0359f`)

## 3. 3 轮冷构建基准（`main.json`，7962 文件）

| 工具链阶段                        | 中位 Wall (`real`) | User / Sys CPU               | Max RSS                       | 分阶段摘要 (`infer / emit / write`) |
| :-------------------------------- | :----------------- | :--------------------------- | :---------------------------- | :---------------------------------- |
| `wave146-stage2`（固定基线）      | `8.19s`            | `19.79s / 3.05s` (`22.81s`)  | `900,317,184 B` (~859 MiB)    | `3581ms / 3770ms / 310ms`           |
| `wave156-stage2`（Stage 2A 参考） | `9.69s`            | `25.41s / 3.47s`             | `3,919,265,792 B` (~3.65 GiB) | `3997ms / 4797ms / —`               |
| `wave161-stage2`（本波定版）      | `22.11s`           | `82.11s / 10.33s` (`92.43s`) | `5,510,938,624 B` (~5.13 GiB) | `7045ms / 13688ms / 328ms`          |

> [!NOTE]
> `wave161-stage2` 在实现 `CanonicalStruct` 值优先统一切换并保留 `stage0` 双兼容层期间，`infer` 与 `emit` 开销及峰值 RSS 显著升高；依据 [AGENTS.md](../../../AGENTS.md) “先实现、再优化”与 `Stage 2B` 合一原则，本波先锁定三阶段正确性与引导器基线，将 `Phase 2B-3 收尾` 退役兼容包装与 `Stage 2C` / 性能剖析归因留作下一波首优先项。

## 4. 最终提交前回归验收（均基于定版 `wave161-stage2` 运行）

- **全通过包与规范检查**：
    - `packages/core` (`-Doptimize=ReleaseSmall`)、`packages/dsl` (`example`)、`packages/pkgs`、`packages/compiler` (`test -Doptimize=ReleaseSafe`)、`packages/cli` (`install test test-native-runtime test-stores test-runtime example`)
    - `zxc fmt --check` & `zxc lint`（`sparse_publish.zx`）、`zig ast-check`（`library/root.zig`、`modules/native.zig`、`project_test.zig`）
    - `packages/test`：`test-arena` (`ReleaseSafe`)、`test-native-runtime`、`test-library-publish`、`test-rx-store-loop`（`sparse_request_test.zig` 1/1、`request_test.zig` 7/7、`batch_test.zig` 5/5、`run_test.ts` 1/1）、`test-store-ownership-proof`、`test-stores`、`test-napi-bindings`、`test-napi-protocol`、`test-wasm-protocol`、`test-simd-semantics`（该批共 `103/103 steps; 314/314 tests`）、`test-cached-ownership`、`test-immutable-list`、`test-tagged-union`、`test-deep-state-updates`、`test-nested-buffer`、`test-iterate-calls`、`test-module-generation`、`test-value-return`、`test-verification`、`test-public-verification`、`test-enum-verification` (74/74)、`test-verification-resources`、`test-store-alias-lifetime` (16/16)、`test-gateway`、`test-rx-watch`、`test-watch-recovery`、`test-semantic-lint`、`test-rx-formatting`、`test-package-manifest`、`test-standard-runtime`、`test-cache-codec`、`test-semantic-cache`、`test-persistent-cache`、`test-process-entry` (46/46)、`store_paths_test.ts` (16/16)
    - `test-store-reclamation` 中的 `readonly.zig` (2/2) 与 `batch_test.zig` (5/5) 通过
- **基线既有失败（`master@6e15974bf` 原已存在，非本波引入）**：
    - `test-store-reclamation`：`owned.zig` (4/13、12/13、13/13)、`borrowed.zig` (2/4)、`failure.zig` (3/4、4/4) 存在既有的 `tryEvacuate` `SwallowedOutOfMemoryError` / `TestUnexpectedResult`（已复验仍与基线一致）；
    - 未在最终编辑后重跑的基线既有失败套件（见前序基线记录）：`test-compiled-packages`、`test-native-value-boundary`、`test-function-analysis`、`test-list-range`、`test-modular-loop`、`test-loop-call-origins`。

## 5. 诊断门禁与指标摘要

- `audit_wave.py --base HEAD --diagnosis-gate --check-serve`：`AUDIT=PASS POW=EXEMPT(diagnosis)`，`FILES_ZIG=202`，`PROD_ZIG: +6594 -4417 NET=+2177`（含 `Phase 2B-3` 临时 `stage0` 兼容包装与 `packages/std/src/abi.zig`），`MAX_SINGLE: +114 (packages/core/src/columns.zig)`，`SEED_NET: +0`，`EFF_RX_ZX: -391 (unref=0)`，`GOV: ptrCast=-193 bad_mem=0 zig_imp=0 std_opaque=0 commit_fn=+0 cg_store=+0 op_switch=+0 entries=+0`。
- `.zig-cache/.cleanup-keep` 已更新并仅保留 `wave161-stage2` 与 `wave146-stage2`，已清理 173+ GiB 临时构建缓存。
