# Plan 694 — `LG-3`: 泛型热路径防退化加固、全边界验收与单分区 `ReleaseSmall` 三阶段 `stage0` 晋升

> 对照 [todos_self_hosted.md](../../todos_self_hosted.md) `LG-3`（前置：`LG-1` `c6e6fdfdb`、`LG-2` `3aba55edc`）。
> 范围红线：**严禁触碰 `packages/website/`**；新 `stage0` 晋升前自举源码不使用新泛型语法。

## Part 1 — 泛型热路径防退化加固与全边界补测（2 轨严格互斥并发）

- **轨道 3A（`LG-3 Hot-Path & Affine Copy`，`Gemini Helium (XHigh)`，`Workspace="inherit"`）**
    - `--owns`: `packages/compiler/src/zx/analysis/analyzer/expressions/generics/{has_type_param,count_params}.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/{coercion,sequence/next,sequence/finish,imported/enter/enter}.zx`, `packages/compiler/src/zx/modules/monomorphize/validate_copy.zx`
    - [x] `has_type_param.zx` 与 `count_params.zx` 增加 `bytes.indexOfScalar(..., kind_type_param)` 零分配快速路径，有 `TypeParam` 时用轻量 `seen: u32[] = []` 取代 `Array.filled(total, false)`。
    - [x] `coercion.zx` 先判 `actions.is_empty && type_params.is_empty` 再调用 `hasTypeParam`。
    - [x] `sequence/next.zx` 与 `sequence/finish.zx` 仅在 `fixed.is_not_null && target.kind == Kind.Tuple` 时调用 `hasTypeParam`。
    - [x] `imported/enter/enter.zx` 在构造 `sig_ids` 与调用 `countParams` 前先做 `kind_type_param` 字节快扫。
    - [x] `monomorphize/validate_copy.zx` 递归/迭代扫描容器内部（`Optional`/`List`/`Set`/`Map`/`Tuple`/`Object`/`TaggedUnion`/`FixedArray`/`AlignedSlice`），拦截嵌套仿射类型（`Task`/`Atomic`/`PageRegion`/`Cursor` 及 `owned ref`）上的 `copy(x)`；同时改为循环内直判 `NativeReference && (second & 1) != 0` 并复用 `core/type_table` `isUnary` 实现单遍 `O(V+E)` 扫描。
    - [x] （补充）`packages/genz/src/analysis/names/fields.zx` 与 `uniqueness/identity/types/{tag,row}.zx` 补齐 `Kind.TypeParam`/`Kind.TypeTemplate` 分支，修复 `emitModules` 在泛型模板保留场景下的 `IndexOutOfBounds`。
    - [x] （补充）`packages/compiler/src/zx/analysis/analyzer/expressions/generics/check_subst.zx` 在 `typeDepth` 前拦截 `Kind.Task` 实例化并给出 `ownership` 诊断（覆盖全部 4 处泛型调用点，避免透出 `contract` IR 校验错误）。

- **轨道 3B（`LG-3 Edge-Case Acceptance Tests`，`Gemini Helium (XHigh)`，`Workspace="inherit"`）**
    - `--owns`: `packages/test/tests/generics/lg2_test.zig`
    - [x] 跨 `.zxcir` 包多消费模块共享单份 `push_back<Order>` 符号断言（仅 2 份克隆：`Order` + `u64`）且最终 IR 无可达 `type_param`。
    - [x] `owned ref` 装入泛型容器 `TaggedBox<Handle>` 后发射 Zig 校验 `std.zig.Ast.parse` 零错且包含自动 `defer` 与 `close`。
    - [x] 泛型 `dup<T>(x: T): T { return copy(x) }` 拒收 `Task<u64>` 与嵌套 `Box<Atomic<u64>>`。

- **Part 1 晋升前快速验证（主控串行，pinned `w690-stage3`）**：
    - [x] 回收 2 个子代理并串行跑通 `packages/test` `test-lg1 test-lg2 test-generators test-state`。

## Part 2 — 单分区 `ReleaseSmall` 三阶段冷自编译不动点

- [x] 使用清洁共享 `--cache-dir` 逐阶段清空重跑 `-Doptimize=ReleaseSmall -Dgenerated-partitions=0 --max-rss-mb 12288`：`w690-stage3 -> w694-stage1 -> w694-stage2 -> w694-stage3`。
- [x] 核对 `sha256(w694-stage2) == sha256(w694-stage3)` 逐字节一致并记录体积与 SHA-256，随后清理 `w694-stage1`、`w694-stage2` 与共享缓存。

## Part 3 — 3× 完全空载 `smoke_stage1.py` 验收

- [x] 在零并发负载环境下串行执行 3× `scripts/smoke_stage1.py --bin ...w694-stage3/bin/zxc-bootstrap --profile release-small-mono`，确认全部 `STAGE1_SMOKE=PASS`、`ast_check=PASS`、墙钟 `<= 12.0s` 且峰值 RSS 相对 `w690`（`265–266 MB`）无退化。

## Part 4 — 晋升新 `stage0`、全套验证与收口

- [x] 更新 `.zig-cache/.cleanup-keep` 登记 `w694-stage3` 并删除过期 `w690-stage3`。
- [x] 用 `w694-stage3` 重编根 `ReleaseFast` `zxc` 并同步到 `packages/cli/zig-out/bin/zxc`。
- [x] 串行跑通 `packages/compiler` `zig build test` 与 `packages/test` `test-lg1 test-lg2 test-generators test-zx-import-order test-semantic-lint test-shortcut-lint test-state test-rx-inference test-library-codec`。
- [x] 跑通 `format:zray:check`、`audit_wave.py`、`check_repo_rules.py`、`git diff --check` 且 `packages/website/` 未改。
- [x] 勾选 `[x] LG-3`、写入 `wave-694.md`、更新 `HANDOFF.md`（指向新 pinned `w694-stage3`）、提交推送并交回规划 `LG-4`。
