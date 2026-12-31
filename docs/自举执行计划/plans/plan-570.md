# Plan 570: `DX-28` + `AR-5` + `AR-11` + `AR-12` — 枚举穷举 `match`、共享行号表与精准所有权建议、清理 `loop` 错误码绕写及私有函数 5 参数放宽

> 对应任务：[docs/todos_self_hosted.md](../../todos_self_hosted.md) `DX-28`、`AR-5`、`AR-11`、`AR-12`
> 前置：`Wave 569`（`ac6d0869f`）已提交推送，固定 `stage0`：`.zig-cache/verification-tmp/w569-stage3/bin/zxc-bootstrap`（SHA-256 `53343cfd27b46ed129c9035c75950a7b80e5890382a6ded05e9fde965354f8bb`，`14.25 MB`，空闲 3× `smoke_stage1.py` `11.39s / 11.34s / 11.29s`，均值 `11.34s`，峰值 RSS `425–428 MB`）。
> 门禁：`--diagnosis-gate`（纯编译器/`genz`/`lint`/`std` 语言与诊断能力完善波，严守 `AR-31` 不混杂删 Zig 迁移；零新公开语法、零新增 `op_switch`、`SEED_NET <= 0`、`unref == 0`、`REPO_RULES=PASS`、`AUDIT=PASS`、三阶段逐字节不动点并确保空闲 3× `smoke_stage1.py <= 12.0s / <= 1200 MB` 不回退）。
> 策略：`CODEX_DELEGATION=on`（`CODEX_SPEED_TIER=default`、`CODEX_CONCURRENT=6`），4 条严格互斥 `--owns` 轨道全并行执行；自举源码中利用新特性（无 `_ =>` 枚举 `match` 与私有函数 4–5 参数）的存量清理待本批晋升新 `stage0`（`w570-stage3`）后再启用。

## 共享辅助与唯一归属清单（`AR-31`）

- 枚举 `UnionMatch` 校验/发射路径：唯一归属 **Track 570A**（`matching/`, `ir/.../union_control.zx`, `verification/.../push_union_arm.zx`, `genz/.../tagged_union/start.zx`）。
- 共享行号表与 `loop_copy/format.zx` 建议分化：唯一归属 **Track 570B**（复用 `std:bytes/scan` `buildLineOffsets` + 新建 `genz/.../loop_copy/line_map.zx`）。
- 私有函数 5 参数上限与非阻断 `policy` 提示（`large-input` / `prefer-loop-throw`）：唯一归属 **Track 570C**（`private/parse_params.zx`, `packages/lint/src/policy/`, `packages/cli/src/cli/lint/policy/`）。
- `packages/std` 存量 `loop` `s.err = 1/2/3` 清理：唯一归属 **Track 570D**（仅改 `packages/std/src/{child_process_std,compress,zlib}/`）。

---

## 并发执行轨道（4 轨严格互斥并行）

- [x] **Track 570A（`DX-28`：`Kind.Enumeration` 穷举 `match` 无需 `_ =>` 兜底与真实 Zig 穷举 `switch` 发射）**
    - **OWNS**: `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/matching/subject.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/matching/next.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/matching/union_pattern.zx`, `packages/compiler/src/zx/analysis/analyzer/expressions/traversal/matching/union_arm.zx`, `packages/compiler/src/zx/ir/canonical/expressions/rules/union_control.zx`, `packages/compiler/src/verification/execution/engine/vm/push_union_arm.zx`, `packages/genz/src/analysis/expressions/tagged_union/start.zx`, `packages/test/tests/ergonomics/dx123_diagnostics_test.zig`
    - 在 `subject.zx` 对 `is_enum && !node.flag`（无 `_ =>` 的枚举 `match`）走 `is_union = true` 穷举分支（保留含 `_ =>` 的 `is_enum && node.flag` 走既有 `ExpressionKind.Match` 以 100% 兼容运行时枚举变量分支）。
    - 在 `union_pattern.zx` 与 `next.zx` 适配 `Kind.Enumeration`：从 `table.names` 查找成员、载荷固定 `scalar_void`、拒绝带绑定的 `Enum.A(x)`（`"enum member pattern does not take a binding"`）、拒绝重复成员（`"duplicate enum member pattern in match arm"`）与漏成员（`"non-exhaustive match on enum"`）。
    - 在 `ir/canonical/expressions/rules/union_control.zx` 允许 `ExpressionKind.UnionMatch` 接受 `Kind.Enumeration`（`payload_type = type_id_void`，`sym.is_null`）；在 `verification/.../push_union_arm.zx` 对 `Kind.Enumeration` 直接读取 `sn.scalar ?? smt_false`；在 `genz/.../tagged_union/start.zx` 对 `Kind.Enumeration` 从 `types.names` 读取成员名，发射真实无 `else` 的 Zig 穷举 `switch`。
    - 在 `dx123_diagnostics_test.zig` 新增枚举穷举正例（验证生成 Zig 不含 `else`）、漏分支、重复分支、带绑定报错与含 `_ =>` 兼容回归测试。

- [x] **Track 570B（`AR-5`：共享 `LineMap` 替换 `loop_copy/format.zx` 双次全文件扫描 + 按 `ConflictReason` 精准分化修复建议）**
    - **OWNS**: `packages/genz/src/analysis/loop_copy/line_map.zx`, `packages/genz/src/analysis/loop_copy/format.zx`, `packages/genz/src/analysis/loop_copy/model.zx`, `packages/genz/src/analysis/loop_copy/index.zx`, `packages/genz/src/zx/render.zig`, `packages/compiler/src/backends/zig/library.zig`, `packages/compiler/src/verified_compile.zig`, `packages/cli/src/cli/loop_copy.zig`, `packages/test/tests/ergonomics/dx46_capacity_exhaustiveness_test.zig`, `packages/test/tests/ownership/returns_test.zig`
    - 新增 `loop_copy/line_map.zx`，复用 `std:bytes/scan` `buildLineOffsets` 一次建表并提供二分查找 `locate(line_offsets, offset) -> { line, column }`；在 `FormatInput` 增可选 `line_offsets?: u32[]`，`format.zx` 不再逐字节扫描两遍源码；在 `render.zig`、`library.zig`、`verified_compile.zig` 与 `cli/loop_copy.zig` 对同文件多条诊断只构建一次行首表复用。
    - 按 `ConflictReason` 精准分化修复建议（不再一律附带 `or move shared state to <State>`）：
        - `SubsequentRef`：提示调整读取顺序移除后续引用，或显式 `copy(x)`；
        - `LoopCapture`：提示将变量纳入 `loop` 状态或显式 `copy(x)`；
        - `AliasBinding`：提示移除别名或显式 `copy(x)`；
        - `BorrowedInput`：提示显式 `copy(x)` 创建独占副本（不再误推 `<State>`）；
        - `MissingCapacity` / `ReadonlyConstant`：保持现有精准文案；
        - `SharedStorage`：仅在真正跨调用/共享存储冲突时保留 `remove the conflicting reference, wrap with explicit copy(x), or move shared state to <State>`。
    - 在 `dx46_capacity_exhaustiveness_test.zig` 为全部 7 种 `ConflictReason` 补齐快照测试，并同步检查 `returns_test.zig`。

- [x] **Track 570C（`AR-12` + `AR-11` Lint 提示：私有函数 5 参数上限 + `large-input` 与 `prefer-loop-throw` 非阻断 lint 提示）**
    - **OWNS**: `packages/compiler/src/zx/frontend/parser/program/private/parse_params.zx`, `packages/lint/src/policy/entry.rx`, `packages/lint/src/policy/combine.zx`, `packages/lint/src/policy/advisory.zx`, `packages/cli/src/cli/lint/policy/const.zx`, `packages/cli/src/cli/lint/policy/evaluate.zx`, `packages/test/tests/language/private_functions_test.zig`
    - 将 `parse_params.zx` 私有纯函数位置参数上限由 `3` 放宽至 `5`（报错文案更新为 `"private functions support at most 5 parameters; pass a record type instead"`）。
    - 在 `packages/lint/src/policy/advisory.zx` 新增两项非阻断（`warning = true`，不置 `has_errors`）`zxc lint` 提示并接入 `entry.rx` / `combine.zx` / `cli/lint/policy/{const,evaluate}.zx`（`op_switch == +0`）：
        - Kind `13` (`hint[large-input]`)：`export type Input = { ... }` 顶层对象字段数 `> 10` 时输出建议按职责拆分的非阻断提示；
        - Kind `14` (`hint[prefer-loop-throw]`)：检测 `loop` 初始状态含 `err`/`error_code` 等整型/布尔错误标志字段且紧随循环后按该字段条件 `throw` 的旧绕写，提示改为在 `loop` 内直接 `throw`。
    - 更新 `private_functions_test.zig`：验证 4/5 位置参数通过、6 参数报错 `"at most 5 parameters"`，并新增 `large-input` 与 `prefer-loop-throw` 提示正反例与非阻断断言测试。

- [x] **Track 570D（`AR-11`：清理 `packages/std` 存量 `loop` `s.err = 1/2/3` 出循环再 `throw` 绕写）**
    - **OWNS**: `packages/std/src/child_process_std/validate_options.zx`, `packages/std/src/compress/inflate/dynamic_header.zx`, `packages/std/src/compress/inflate/huffman.zx`, `packages/std/src/compress/inflate/raw_step.zx`, `packages/std/src/zlib/decompress/dynamic_header.zx`, `packages/std/src/zlib/decompress/gunzip.zx`, `packages/std/src/zlib/decompress/huffman_build.zx`, `packages/std/src/zlib/decompress/inflate_raw_bounded.zx`, `packages/std/src/zlib/zstd/decode_literals.zx`, `packages/std/src/zlib/zstd/decode_sequences.zx`, `packages/std/src/zlib/zstd/decompress.zx`, `packages/std/src/zlib/zstd/huffman_decode.zx`, `packages/std/src/zlib/zstd/read_frame.zx`
    - 逐一检查上述 13 个标准库文件，将全部“在 `loop` 状态里维护整数/布尔 `err` 标志位、循环结束后再 `if (state.err == N) throw error.*`”的存量绕写（含 `zstd/decompress.zx:24-111`、`child_process_std/validate_options.zx` 等）改写为在 `loop` 内直接 `throw error.<Name>`（保持公开签名、抛出的错误集名称与所有边界条件 100% 语义等价，且不破坏非 `throw` 返回 `{ ok, err }` 辅助函数的调用契约）。

---

## 主控串行集成、验证与收口

- [x] **集成与针对性测试**：回收全部 4 条 Codex 轨道并立即销毁子会话；验证 `zxc format --write` / `zxc lint`、`w570-stage1` 构建与 `test-dx123`、`test-dx46`、`test-private-functions`、`test-ownership-contracts`、`test-standard-compress`、`test-child-process`、`test-enum-verification`、`compiler`/`cli` 单测全绿。
- [x] **三阶段不动点与全量收口**：执行冷态三阶段 `ReleaseSmall`（`-Dgenerated-partitions=4`）逐字节不动点（`w569-stage3 -> w570-stage1 -> w570-stage2 -> w570-stage3`），空闲隔离 3× `smoke_stage1.py`（`<= 12.0s / <= 1200 MB`），完整回归矩阵、`doc_examples_drift`、`test_repo_rules.py`、`unref == 0`、`REPO_RULES=PASS`、`AUDIT=PASS`。
- [x] **晋升 `w570-stage3` 并提交推送**：勾选 `AR-5`、`AR-11` `[x]`（注：`DX-28` 与 `AR-12` 编译器能力与单测均已合入并晋升 `w570-stage3`，剩余自举源码存量 `_ =>` 与 `search_cond.zx` 元组绕写清理在下一波启用新引导器完成并勾选 `[x]`），记录发现的既有 `Debug` 生成器校验缺陷 `DX-31`，写精简 `wave-570.md`，更新 `HANDOFF.md`，提交推送。
