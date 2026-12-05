# Wave 160 验收档案

> 基线提交：`539ec2769` · 阶段属性：**纯 Carbon 诊断整改波（`todos_diagnosis.md` Stage 1 全量收口，零提前自举删 Zig）** · 验收档位：**Tier 1（增量 `stage1` + 冒烟 + `compiler` / `pkgs` / `cli` 构建与单测 + `test-arena` 含新核心单测 + `packages/test` 链接/缓存/验证/RX/Store 分批矩阵 + CLI Node 集成测试）**
> 固定 `stage0` 引导器继续钉选 Wave 156 Tier 2 里程碑产物 `.zig-cache/verification-tmp/wave156-stage2/bin/zxc-bootstrap`（SHA-256 `6d250b2e443c5ca302f67b3344f0a36f986e7082f46f487223bc60ccd4ff4c77`）；`pkgs`/`cli`/`test` 目标统一以本波新编 `packages/compiler/zig-out/bin/zxc-bootstrap`（`stage1`）作为 `-Dstage0`。

## 一、本波变更与 Stage 1 全量收口

1. **Track 1（`Stage 1A / S1-A3` 第 2 项 — `ExternalTable` 共享冷侧表拆分，`packages/core`, `packages/compiler`, `packages/genz`, `packages/cli`, `packages/test`）**：
    - 新增 `packages/core/src/external_table/{model.zx,empty.zx,root.zig,storage.zig}` 并在 `packages/compiler/build/source_packages.zig`、`packages/cli/build/source.zig`、`packages/core/interfaces/memory/column_sets.d.zx`、`packages/core/src/{columns.zig,ir.zig,root.zig,facade/exports.zx}` 中导出注册。
    - 将 `FunctionTable`/`FunctionStorage`（`Complete`、`FunctionRow`、`NativeModuleTable.Functions`）与 `SignatureTable`/`SignatureStorage`（`SignatureRow`）的 11 个冷原生列（`inputs`、`modules`、`members`、`exports`、`allocators`、`io`、`process`、`tuples`、`fallible`、`errors`、`concurrent`）统一拆至紧凑冷侧表 `external: ExternalTable` + 索引列 `externals: u32?[]`（`[]const ?u32`），使纯 ZX 函数表零冷列分配、混合表按需密集存储，并同步删除冗余 `packages/core/src/function_table/publication/publish.zx`。
    - 贯通迁移 `packages/compiler/src/{backends,library,verification,rx,zx}`、`packages/genz/**` 与 `packages/test/**` 全部消费端与测试夹具；集成期定位并修复两处关键边界：
        - `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/imported/enter.zx`：为 `work.functions.externals[integers.widen(id)]` 补齐 `self_call` 守卫（避免自递归函数在 `self_function == externals.length` 时触发越界）。
        - `packages/compiler/src/zx/modules/link/source.zig`：`Initializers.publish` 改用 `ir.FunctionTable.bind` 同时绑定热表 `headers` 与冷表 `external` 视图，消除 `zx.columns.borrow` 对嵌套指针字段 `external` 的布局不兼容报错。
    - 新增 `packages/test/tests/core/external_table_test.zig` 并接入 `packages/test/build.zig` 的 `compiler-core-tests`，覆盖纯 ZX 空侧表、混合函数密集打包、`snapshot`/`validStructure` 越界拒绝、`FunctionStorage.pop`/`retainPrefix` 同步回退及 `SignatureStorage` 冷热一致性。
2. **Track 2（`Stage 1B / S1-B1` 第 1 项 — `StringInterner` 评估定案与单测覆盖，`packages/test/tests/core/string_interner_test.zig`, `packages/test/build.zig`）**：
    - 经实测与源码评估确认：`TypeTable.field_names` 与 `ZXCM` 语义缓存均直接零拷贝借用源码/缓存切片，且 `lex.zig` 仅产出 `{ kind, span }`，强行将 `field_names` 替换为 `u32` `StringId` 会引入额外字节池拷贝与二次查表开销；故保持 `field_names: string[]` 零拷贝布局并保留 `core.bytes.{StringId, StringInterner}` 供按需使用。
    - 新增 `packages/test/tests/core/string_interner_test.zig` 并接入 `compiler-core-tests`，系统覆盖去重稳定性、空串/多字节 UTF-8、哈希扩容重排与 OOM 分配失败安全性。
3. **Stage 1 全量完结**：`Stage 1A`（`S1-A1`/`A2`/`A3`）、`Stage 1B`（`S1-B1`/`B2`/`B3`）与 `Stage 1C` 全部 `[x]`，至此 `Stage 0`、`Stage 1`、`Stage 2A`、`Stage 3` 已 100% 完结。

## 二、门禁审计与统计

- `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve`：`AUDIT=PASS POW=EXEMPT(diagnosis) GATE=diagnosis BASE=HEAD FILES_ZIG=43`
    - **总 Zig 净变化（本波为诊断期 `ExternalTable` 跨包冷热重构）**：`+215`（`+452 / -237`）
    - **单文件最大 Zig 净增**：`+42`（`packages/core/src/function_table/root.zig`，满足 `<= 50`）
    - **seed Zig 净变**：`+0`
    - **有效 RX/ZX 净变化**：`+100`（有效 `+970 / -870`，原始 `+1,177 / -993` 净 `+184`，`new_files=0`，`unref=0`，`micro_wrap=0`）
    - **防退化边界**：`ptrCast=+0(+1/-1)`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=+0(+0/-0)`、`entries=+0`、`prot_empty=True`、`diff_check=ok`、`extra_wt=0`、`serve_procs=0`、`zig_procs=0`
- `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve`：`REPO_RULES=PASS`
- **格式 / Lint / AST 校验**：本波 158 个 `.zx`/`.rx` 文件全部通过 `./packages/cli/zig-out/bin/zxc fmt --check` 与 `zxc lint`，53 个 `.zig` 文件全部通过 `zig ast-check`，`git diff --check` 零问题（`FMT_LINT_AST=PASS`）。

## 三、构建与回归验收

- `packages/compiler` `stage1`（from `wave156-stage2`，`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）：构建通过；`python3 scripts/smoke_stage1.py --timeout 30`：`STAGE1_SMOKE=PASS`（`elapsed=9.7s`，`11 entries, 5014 modules analyzed, 3727 function files, 3738 generated`）。
- `packages/compiler` `zig build test -Doptimize=ReleaseSafe -Dstage0="$(pwd)/zig-out/bin/zxc-bootstrap" -Dgenerated-partitions=4`：exit 0 PASS。
- `packages/pkgs` `zig build -Doptimize=ReleaseSmall -Dstage0="$(pwd)/../compiler/zig-out/bin/zxc-bootstrap" -Dgenerated-partitions=4`：exit 0 PASS。
- `packages/cli` `zig build` 与 `zig build test test-native-runtime`（`-Doptimize=ReleaseSmall -Dstage0="$(pwd)/../compiler/zig-out/bin/zxc-bootstrap" -Dgenerated-partitions=4`）：exit 0 PASS。
- `packages/test` `test-arena`（`-Doptimize=ReleaseSafe -Dstage0=../compiler/zig-out/bin/zxc-bootstrap`）：exit 0 PASS（`compiler-core-tests` 含 `core-arena`、`core-string-interner`、`core-external-table`、`expression-bindings`、`contracts`、`type-validation`、`native-declarations`、`match-module-types`、`ownership-contracts`、`verification-resources`、`hardware-resources`）。
- `packages/test` Batch 1（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=../compiler/zig-out/bin/zxc-bootstrap`）：`test-type-merge`、`test-library-link`、`test-native-link`、`test-module-artifacts`、`test-link-boundaries`、`test-cache-codec`、`test-semantic-cache`、`test-persistent-cache`、`test-verification`（74/74 Z3 验证用例）全部 PASS。
- `packages/test` Batch 2 & Store（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=../compiler/zig-out/bin/zxc-bootstrap`，`-j6` / Store `-j4`）：`test-tagged-union`、`test-rx-runtime`、`test-rx-task-output`（32/32）、`test-reduce-floating`、`test-filter-traces`、`test-map-traces`、`test-rx-store-runtime`、`test-rx-store-io` 全部 PASS。
- **CLI Node 集成测试**（使用本波重编 `./packages/cli/zig-out/bin/zxc`）：`store_paths_test.ts`（16/16 PASS）与 `watch_test.ts`（1/1 PASS）。
- （备注：`packages/test/build/native_modules.zig` 中的历史目标 `test-native-module-checks` 自 commit `b29312c3` 删除 `zx/ir/native_modules.zig` 起即处于基线不可编译状态，故本波新增 `ExternalTable` 单元测试统一落地在 `packages/test/tests/core/external_table_test.zig` 并接入 `compiler-core-tests` 实跑验证。）
