# Wave 325：Part C3-a `integers.narrow(xs.length)` + push → `append` 语义门禁、`TableFull` 防线与 `cli`/`core` 试点

## 1. 目标与边界

- **前置依赖**：Wave 323–324 已清零全仓 `fromText`/`"..." .bytes` 与可打印 ASCII `u8` 字节魔数（6 清单均为 `0`）。本波承接 [标签联合 Switch、字面量模式与集合查找方案](../../zx_union_switch_literals_find_plan.md) §C3.4–§C3.6（`todos_self_hosted.md` 第 154 行子项），新增 `integers.narrow(xs.length)` + `.push(v)`/`concat([v])` 语义检测规则，加固全仓 `TableFull` 防 OOM 防线，并在 6 清单普查后先行试点迁移 `packages/cli/src` 与 `packages/core/src`。
- **范围约束**：仅标记同接收者存在 `.push` 或单元素 `.concat([v])` 的 `integers.narrow(xs.length)`，纯计数窄化（如 `cli/build/lru/manifest.zx`）与已有 `.append(v)` 零误报；`check_repo_rules.py` 与非测试宿主桥接禁止将 `TableFull` 重映射为 `OutOfMemory`；复用 `w314-stage3` 执行 Tier 1 快验。

## 2. 改动明细（`packages/` + `scripts/` 共 `106` 个文件，`PROD_ZIG` 仅向既有 `InternalOverflow` 分支补充 `, error.TableFull`）

1. **`narrow_append.zx` 语义规则与 `TableFull` 防线（`packages/lint/`、`packages/cli/`、`packages/compiler/build/`、`scripts/`、`packages/test/`）**：
    - 新增 [narrow_append.zx](../../../packages/lint/src/semantic/shortcut/narrow_append.zx) 并接入 [model.zx](../../../packages/lint/src/semantic/shortcut/model.zx)（新增 `narrow_callees: bool[]`）与 [collect.zx](../../../packages/lint/src/semantic/shortcut/collect.zx)：两遍扫描 `ExpressionKind.ListOperation`（`Push` 与单元素 `Concat`）及 `std:integer.narrow(ExpressionKind.Length)`，按空白无关归一化源文本匹配同一接收者并报 `use xs.append(v) instead of integers.narrow(xs.length) paired with push`。
    - 经 [source.zig](../../../packages/lint/src/source.zig)（新增 `isNarrowCallee`）、[shortcuts.zig](../../../packages/cli/src/cli/shortcuts.zig)、[loop_copy.zig](../../../packages/cli/src/cli/loop_copy.zig) 与 [shared_generation.zig](../../../packages/compiler/build/shared_generation.zig) 透传 `functions` / `native_modules`。
    - 扩展 [check_repo_rules.py](../../../scripts/check_repo_rules.py)（`OVERFLOW_TO_OOM_LINE_PATTERN` 同时禁止 `error.TableFull => OutOfMemory`）与 [test_repo_rules.py](../../../scripts/test_repo_rules.py)；加固 `packages/{cli,compiler,genz}/src/` 74 个非穷尽/任意错误 `.zig` 宿主桥接，在 `InternalOverflow` 分支同步显式捕获 `error.TableFull`。
    - 在 [shortcut_lint_test.zig](../../../packages/test/tests/ergonomics/shortcut_lint_test.zig) 新增 `C3 semantic lint flags integers.narrow(xs.length) paired with push or single-item concat...`（`9/9` 通过）。
2. **6 清单普查与 `cli`/`core` 试点迁移（18 文件 18 处，按 C3.6 登记 `narrow` 与重映射变化）**：
    - 6 清单普查全仓共检出 `187` 处：`cli` `2` 文件 `2` 处、`core` `16` 文件 `16` 处、`compiler` `43` 文件 `80` 处、`genz` `47` 文件 `89` 处（余下 `compiler`/`genz` 留待 Wave 326 扩面）。
    - **试点迁移（`cli` 2 文件 + `core` 16 文件）**：将 `cli/watch/observation/publish.zx`、`package/install/fresh/remember_archive.zx`、`core/bytes/index/{insert,put}.zx`、`core/control_table/append/block.zx`、`core/expression_table/append/{binary,call,collection,conditional,header,match,object,scope,string,task,union_match,update}.zx` 与 `core/symbol_table/append.zx` 全部改写为 `xs.append(v)` 并裁剪 `8` 处不再使用的 `std:integer` 导入。
    - **C3.6 指标**：`cli` `integers.narrow(*.length)` `3 -> 1`（`-2`，仅余纯计数），`core` `38 -> 22`（`-16`），全仓 `narrow` 存量净减 `18` 处；全仓新增 `TableFull -> OutOfMemory` 重映射 `0` 处。

## 3. 验证与性能数据（`STAGE0=w314-stage3`）

| 检查项                            | 命令 / 工况                                                                                                                     | 实测结果                                                                                                                                                        |
| :-------------------------------- | :------------------------------------------------------------------------------------------------------------------------------ | :-------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Stage1 冒烟（`w325-stage1`）      | `scripts/smoke_stage1.py --bin w325-stage1`                                                                                     | **`wall=10.62s` / `max_rss=247MB` / `bin=11.39MB`**（`infer 4724ms / emit 4011ms / write 283ms`，`9345` 模块，`STAGE1_SMOKE=PASS`）                             |
| 6 清单普查复核 + 所有权审计       | `w325-stage1` + `ZXC_REPORT_SEMANTIC_SHORTCUTS` + `ZXC_CHECK_OWNERSHIP=1`（`main`, `execution`, `io`, `host`, `cli`, `pkgs`）   | **6/6 清单全部 `magic=0`、`cli=0`、`core=0` 且 `[ownership-audit] total=0`**（余 `compiler` 43f/80、`genz` 47f/89）                                             |
| 7 清单未引用检查（`w325-stage1`） | `scripts/report_unreferenced.py --bin w325-stage1 --fail-on-findings`                                                           | **`manifests=7 files=0 exports=0`**（`reachable=11946/12001`）                                                                                                  |
| 编译器 & CLI & `packages/test`    | `compiler`（`test-rx test`）、`cli`（build + `test test-stores` + `store_paths_test` 16/16 + `watch_test` 1/1）、`pkgs` build   | **`COMPILER_TESTS=PASS` · `CLI_TESTS=PASS` · 26 套干净 `packages/test`（含 `test-collections-find-append`/`test-shortcut-lint`/`test-arena ReleaseSafe`）全绿** |
| 仓规与硬门禁审计                  | `test_repo_rules.py` + `check_repo_rules.py --files --base HEAD --check-serve` + `audit_wave.py --diagnosis-gate --check-serve` | **`26/26 OK` · `REPO_RULES=PASS` · `AUDIT=PASS`**                                                                                                               |
