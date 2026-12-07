# Wave 171 收口记录（Tier 1 · 纯诊断新特性波 · `Stage 4C` `S4-C3` `std:json` 与 `Stage 4C` 全面完结）

> 基线：`b3f675f9e`（Wave 170 / `S4-A1`）· 固定 `stage0`：`.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`（未变动）· 零新增 `mutable_opaque`、零 `worktree`、零 `--serve`/`zig` 残留。

## 1. 本波完成内容（`Stage 4C` `S4-C3 std:json` + `Stage 4C` `[x]`）

1. **接口与注册（`packages/std/`）**：
    - 新增纯值并发接口 `packages/std/interfaces/json.d.zx`（`JsonMember`、`JsonValue`、`PrettyOptions`、`parse`、`tryParse`、`stringify`、`stringifyPretty`），无任何 `mutable_opaque`/`opaque` 句柄。
    - 在 `packages/std/modules.json` 注册 `"std:json"`（挂载 `zxc_standard.json_api`），并在 `packages/std/src/root.zig` 导出 `json` 与 `json_api`。
2. **RFC 8259 零拷贝实现（`packages/std/src/json/{parse,stringify,root,api}.zig`）**：
    - `parse.zig` 实现严格 RFC 8259 递归下降解析（最大深度 `max_depth = 128`，严格空白/字面量/前导零与指数数字/UTF-8 原始串零拷贝快路径/转义及 UTF-16 代理对 `\uD800..\uDBFF`+`\uDC00..\uDFFF` 解码；`ArrayList` 解析块内严格限制 `errdefer` 作用域至 `append` 成功前，避免 `toOwnedSlice` 失败二次释放，确保任意分配失败点零泄漏）。
    - `stringify.zig` 实现紧凑与缩进美化序列化（`-0.0` 归零、非有限浮点拦截 `NonFiniteNumber`、控制字符安全转义与批量安全分段拷贝）。
    - `api.zig` 直接零拷贝特化 `zxc_abi.native.@"std:json"`（`parseInto`/`stringifyInto`），无中间 AST 转换树。
3. **`genz` 递归 `TaggedUnion` 环路防护（`packages/genz/src/analysis/state/duplicates.zx`）**：
    - 修复从 `Optional(JsonValue)` 等容器遍历嵌套 `Kind.TaggedUnion` 时 `state.seen` 仅记录 `Object`/`Tuple` 导致 `JsonValue <-> JsonValue[]` 无限压栈直至 OOM 的缺陷：将 `Kind.TaggedUnion` 纳入 `state.seen` 访问标记并在同代重访时跳过重复展开，保持 `Optional`/`List` DAG 对共享对象的重复检测语义不受影响。
4. **测试覆盖（`packages/test/`）**：
    - 新增独立资源测试 `packages/test/tests/standard/resources/json_test.zig`（并挂载至 `standard_resources_mod` 与 `test-standard-json`），验证 RFC 8259 全部类型、未转义字符串零拷贝指针共享、代理对、`stringifyPretty`、负数/非法语法/深度限制/非有限数边界，以及 `allocation_testing.checkAllAllocationFailures` 全失败点零泄漏。
    - 新增端到端 ZX 测试 `packages/test/build/standard_json.zig` 与 `packages/test/tests/standard/json/{compile.zig,execution_test.zig,fixtures/{main,transform}.zx}`，覆盖 `std:json` 在源码与库（`library.link/codec`）两条链路下的 `parse`/`tryParse`/`match` 递归变换/`stringify`/`stringifyPretty` 与错误传播。

## 2. 验证、性能与门禁结果

- **`stage1` 增量构建与 `smoke_stage1.py`**：
    - `stage1`：`wall = 7.52s`，`max_rss = 535 MB`，`bin = 12.50 MB` — **`STAGE1_SMOKE=PASS`**。
- **Tier 1 测试矩阵（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `packages/compiler`: `zig build test` — PASS。
    - `packages/test`: `test-standard-json`（`standard-json-resources` + `standard-json-source` + `standard-json-library`）、`test-recursive-types`、`test-tagged-union`、`test-type-validation` — 全部 PASS。
    - `zxc lint` 检查全部触及 `.zx` 文件与 `zig ast-check` 检查全部 `.zig` 文件 — exit 0。
    - 注：完整 `test-standard-resources` 步骤另含两处既有无关预存编译失败（`tests/standard/resources/child_process/allocation.zig:10,30,52` `&input` 值参不匹配与 `tests/standard/resources/fs/metadata_test.zig:21` `!=` 结构体比较），已通过 `test-standard-json` 独立验证 `json_test.zig` 4/4 全绿。
- **治理与规则门禁**：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`：**`AUDIT=PASS POW=EXEMPT(diagnosis)`**。
    - `check_repo_rules.py --files --base HEAD --check-serve`：**`REPO_RULES=PASS`**；工作区零 `[PROBE]` 与临时探针文件残留。
