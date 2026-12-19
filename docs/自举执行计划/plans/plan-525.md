# 自举迁移计划（`plan-525.md`）：`SH-1`（`pkgs`/`lint`/`dsl`/`rx/schema`）与 `SH-3.2` / `SH-4` / `SH-5.2` 前段

## 目标与基线

- **Pinned `stage0`**：`/Users/xwd/Documents/MatrixAges/zxc/.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap`（`12.20 MB`，严禁修改或删除）
- **基线提交**：`461bb3160`（工作区干净）
- **提交门槛**：按 `SH-Phase 0..6` 规范，本计划原规划两轮在同一未提交工作树中推进；因 **Round 1 单轮已新增 `5,438` 原始行 / `3,552` 有效行生产 `.rx`/`.zx`（远超 `>= 3,000` / `>= 1,500` 门槛）并完整收口 `SH1-A`（`pkgs`）、`SH1-B`（`lint`）与 `SH3-2A`（`zx/modules/{standard_sources,source_signature,binding}`）**，按里程碑原则先动态调整计划：Round 1 全套验证、隔离 `smoke_stage1.py`、`zxc lint` 与 `audit_wave.py --base HEAD --wave-gate --check-serve`（`AUDIT=PASS POW=PASS`）通过后独立提交推送为本波里程碑；Round 2（`SH1-C` + `SH4` + `SH5-2` + `SH2-C`）顺延至 `plan-526.md`。严禁任何注水、重复样板、微碎片或死代码。
- **公共硬约束**：两轮均**不导入 `std:json` / `std:compress`**（pinned `stage0` 尚未内置），**不新增** `packages/compiler/build/entries.zig` 条目，**不新增** `packages/{compiler,genz}/` `.state.zx`，**零新增四类越界写法**。

---

## Round 1：`SH-1` 前半段（`pkgs` / `lint`）+ `SH-3.2`（`zx/modules`）

- [x] **Track 1A（`SH1-A`，Owns：`packages/pkgs/`）**：
    - 在 `packages/pkgs/src/json/` 实现严格遵循 RFC 8259 的纯 ZX 词法扫描与数值/字符串/对象解码器（共享于 `registry` 与 `lock`，完整处理转义、代理对、整数溢出与位置/缺失/未知/重复字段报错）。
    - 在 `packages/pkgs/src/registry/parse/` 与 `packages/pkgs/src/lock/parse/` 实现 `Index` 与 `Lock` 结构化解析入口，通过 `packages/pkgs/build/pkg.yaml` 导出 `./index_parse` 与 `./lock_parse`（同步更新 `packages/pkgs/build.zig` 目录复制）。
    - 将 `packages/pkgs/src/root.zig` 中的 `std.json.parseFromSlice` / `std.json.Parsed` 替换为纯 ZX 解析器与自有 `Parsed(T)` 生命周期管理，确保 OOM 全路径零泄漏及源缓冲覆写独立性（`std.json` 彻底清零）。
- [x] **Track 1B（`SH1-B`，Owns：`packages/lint/`）**：
    - 在 `packages/lint/src/configuration/json/` 实现保留原始数字字面量（如 128 位整数、`-0`、`1.2300e+04`）、保留键顺序并拒绝任意深度重复键的纯 ZX 4 空格 JSON 格式化模块，接入 `lint_cli_facade`（`packages/lint/src/facade/{cli.rx,cli_model.zx}`）。
    - 将 `packages/lint/src/root.zig` 中的 `configuration.json.format` 切换为调用 `lint_cli_facade`（清除 `std.json`）。
    - 将 `packages/lint/src/source.zig` 中剩余 4 个判定器（`isNarrowCallee`、`classifyWidenCallee`、`isEffectfulCallee`、`symbol_is_pipeline`）及临时布尔/状态分配循环整体迁入 `packages/lint/src/semantic/{shortcut,widen,pipeline}/`。
    - 从 `packages/lint/build.zig` 移除未使用的 `dsl` 依赖。
- [x] **Track 1C（`SH3-2A`，Owns：`packages/compiler/src/zx/modules/{standard_sources*,source_signature*,binding*,project/execution/body.zig,facade/}`）**：
    - 将 `packages/compiler/src/zx/modules/standard_sources.zig` 迁移至 `zx/modules/standard_sources/`（通过已有 `generated_frontend_modules_facade` 暴露两阶段 `StandardSources` 操作：快速发现判断 + 完整传递依赖收集、包作用域补充与路径解析），Zig 侧仅保留 6 行 `raw DEFLATE` 解压与切片物化薄桥接。
    - 将 G2 `Cursor` 签名合成（`source_signature.zig` L48–137、`internStep`、`appendType`）收敛进 `zx/modules/source_signature/`（通过 `../../analysis/semantic/resolving` 直接解析第 2/3 类型参数，消除 2 次多余 FFI 往返及 AST 临时篡改）。
    - 将 G2 生成器导入/重导出校验（`reexportsDefault` 等）与 `Cursor.importMethods` 注入收敛进 `zx/modules/binding/`（`ProjectBindingDelivery`），并清理 `project/execution/body.zig` 中 `registerGenModule` / `cursorMembers` 纯计划逻辑（保留供 Round 2 清理前 `rx/analysis/project/mixed/zx.zig` 所需的公共接口兼容）。
- [x] **Round 1 串行验证与里程碑提交**：
    - `ReleaseSmall` 重建 `pkgs` 与 `stage1`、`ReleaseSafe` 重建 `cli`，分批跑通 Round 1 对应包级单测与集成测试（含修复 `pkgs/src/root.zig` Zig 0.17 `param_types` 与精简 `<= +50`），删除零引用 `core/src/constant/index.zx`，通过 `format.mjs --check`、`zxc format --check`、`zxc lint`、`REPO_RULES=PASS`、全仓未引用检查（`manifests=7 files=0 exports=0`）与冷却后隔离 `smoke_stage1.py`（`wall=11.84s max_rss=417MB bin=12.87MB`），独立提交推送；Round 2 迁入 `plan-526.md`。

---

## Round 2：`SH-1` 完结（`rx/schema` + `dsl` + `format_xml`）+ `SH-4` + `SH-5.2` + `SH-2.1` 清理

- [ ] **Track 2A（`SH1-C` + `SH4-A`，Owns：`packages/compiler/src/rx/{schema*,steps*,facade/*}`、`packages/compiler/src/zx/frontend/format_xml.zig`、`packages/dsl/`）**：
    - 实现单遍纯 RX/ZX `RxValidateDocument`，物理删除 `packages/compiler/src/rx/schema.zig`，清理 `rx/steps.zig`、`rx/root.zig`、`rx/facade/` 中 6 个失效操作、`format_xml.zig` `IndexedSyntax.Node`（~125L）与 `packages/dsl` comptime combinators（保留仍在引用的 `dsl.ast` 结构）。
- [ ] **Track 2B（`SH4-B` + `SH4-C` + `SH4-3`，Owns：`packages/compiler/src/rx/analysis/`）**：
    - 迁移 `prepare.zig`（`hasTx`/`rewriteTx`、`extractStoreGetters`、`state_identities`、synthetic 归并）、`flow.zig`（`refineFlowCase`、`hasWritableParallel`/`tx_depth`）、`flow_compile.zig` + `module_compile.zig`（`context_scope`、`checkParallel*`、`entry_bindings`）及 `mixed/*.zig`（含清理 `Cursor` 兼容调用）与 `ref_init_analyze.zig`。
- [ ] **Track 2C（`SH5-2` + `SH4-4` + `SH2-C`，Owns：`packages/cli/src/cli/`、`packages/compiler/src/zx/backends/zig/{ref_initializer,ref_fn_support}.zig`、`packages/genz/src/zx/value_call/`）**：
    - 将 `cli/compilation/state.zig` 中 `LibraryProof.commit` 改造成纯返回值阶段循环（消除 1 处 `pub fn commit(` 硬阻断），迁移 `cli/rx/{collection,load}.zig`、`cli/lint/{semantic,source}.zig`、`unreferenced` 报告输出、`ref_initializer` 规划逻辑，并物理删除 `packages/genz/src/zx/value_call/analysis.zig`。
- [ ] **Round 2 终验收与统一提交**：
    - 确认两轮累计真实新增生产 `.rx`/`.zx` 行数 `>= 3,000` 行、`unref == 0`、`AUDIT=PASS POW=PASS`，完成受影响模块全套单测/集成测试与隔离 `smoke_stage1.py`，同步更新 `docs/todos_self_hosted.md`、`plan-525.md`、`wave-525.md`、`HANDOFF.md` 后全量提交推送。

---

## 按模块验证命令对照表

| 模块 / 轨道                | 对应构建与测试命令（`-Dstage0=.../w500-stage3/bin/zxc-bootstrap`）                                                                                                                                   |
| :------------------------- | :--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 构建底座（Compiler / CLI） | `zig build -Doptimize=ReleaseSafe -Dstage0=... --prefix packages/compiler/zig-out --build-file packages/compiler/build.zig`；`... --prefix packages/cli/zig-out --build-file packages/cli/build.zig` |
| Track 1A（`pkgs`）         | `zig build --build-file packages/test/build.zig -Dstage0=... test-package-index-resources test-package-lock-parsing test-package-lock-graphs test-package-index test-package-store`                  |
| Track 1B（`lint`）         | `zig build --build-file packages/test/build.zig -Dstage0=... test-configuration-formatting test-shortcut-lint test-pipeline test-generators test-semantic-lint`                                      |
| Track 1C（`zx/modules`）   | `zig build --build-file packages/test/build.zig -Dstage0=... test-generators-cursor test-link-boundaries test-module-records test-standard-cli`                                                      |
| 格式与语义自检             | `packages/cli/zig-out/bin/zxc format --check <touched>`；`packages/cli/zig-out/bin/zxc lint <touched>`                                                                                               |
| 阶段 1 隔离冒烟            | 15s 冷却后执行 `python3 scripts/smoke_stage1.py`（检查 `max_rss <= 1200MB`、`wall <= 12s`、`bin <= 13.00MB`）                                                                                        |
