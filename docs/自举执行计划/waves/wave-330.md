# Wave 330：Part D-1 `string ==`、`scalar_*` 常量迁移与 §4 规范文档同步

## 1. 目标与边界

- **前置依赖**：Wave 329 已完成全仓 6 清单 `linear_search` / `narrow_append` / `byte_magic` 全面归零并收口 `todos_self_hosted.md` 第 154 行。本波执行 [标签联合 Switch、字面量模式与集合查找方案](../../zx_union_switch_literals_find_plan.md) **Part D (1/2)**，先落地全仓 `string ==` 替换、`scalar_*` 类型 ID 常量替换以及 §4 设计/规则/用户文档同步；`Part D-2`（点路径展开 `{ ...s, a.b: v }` 存量推广）拆至 Wave 331 独立执行并收口第 155 行。
- **范围约束**：严格不动 `.zig` 生产源码（`PROD_ZIG NET=0`）；复用 `w314-stage3` 执行 Tier 1 快验；面向用户的 `packages/skills/rx/编码约定.md` 严格只写语法与用法边界，不泄露编译器内部实现。

## 2. 改动明细（代码 `41` 个 `.zx` 文件 + `4` 份文档，`PROD_ZIG NET=0`）

1. **`string ==` 替换（`8` 文件 `11` 处 `bytes.equals(a.bytes, b.bytes)` -> `a == b`）**：
    - `packages/compiler/src/`（`backends/zig/gateway/bindings/identity.zx`、`zx/modules/compiled/imports/find.zx`、`zx/modules/link/source/entry/own.zx`）。
    - `packages/cli/src/`（`cli/abi/plan/append.zx` `2` 处、`cli/rx/collection/files/{escape_diagnostic,register_physical}.zx`、`cli/rx/collection/kind.zx` `3` 处、`cli/sources/path/is_rx.zx`），同步裁剪不再使用的 `std:bytes` 导入。
2. **`scalar_*` 类型 ID 常量替换（`compiler/src/zx/` `33` 个文件）**：
    - 引入 `"core/type_table/const"` 的 `scalar_void`、`scalar_bool`、`scalar_u8`、`scalar_u16`、`scalar_u32`、`scalar_u64`、`scalar_i32`、`scalar_i64`、`scalar_f64`、`scalar_string`，全面替换 `analyzer/{collections,contracts,expressions,statements}` 与 `ir/canonical/{expressions/rules,scopes}` 中的真实标量类型 ID 与整数区间魔数（保留 `simd` 与 `callback.zx` 通配哨兵 `0` 不误改）。
3. **§4 规范文档同步（`4` 更新 + `1` 已对齐核验）**：
    - 更新 [rx_design_doc.md](../../rx_design_doc.md) 与 [RX开发约定.md](../../../rules/RX开发约定.md)：补齐 `<Switch on={...}>` + `<Case value={Union.Variant}>` 标签联合分派、穷尽检查、`<主体>.<变体名>` 流敏感载荷访问及 `Union.Variant(value)` 进入 RX 值白名单。
    - 更新 [zx_design_doc.md](../../zx_design_doc.md)（§6.4 补充点路径展开 `{ ...s, a.b: v }`；§6.1/§6.3/§8 与 [zx_match设计.md](../../zx_match设计.md) 已对齐字面量/区间/集合查找与 `append`）与 [编码约定.md](../../../packages/skills/rx/编码约定.md)（用户侧语法与集合原语说明）。

## 3. 验证与性能数据（`STAGE0=w314-stage3`）

| 检查项                            | 命令 / 工况                                                                                                                                                     | 实测结果                                                                                                                            |
| :-------------------------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------- | :---------------------------------------------------------------------------------------------------------------------------------- |
| Stage1 冒烟（`w330-stage1`）      | `scripts/smoke_stage1.py --bin w330-stage1`                                                                                                                     | **`wall=10.22s` / `max_rss=247MB` / `bin=11.46MB`**（`infer 4681ms / emit 4085ms / write 277ms`，`9347` 模块，`STAGE1_SMOKE=PASS`） |
| 6 清单普查复核 + 所有权审计       | 重建 `cli`/`pkgs` 后跑 `w330-stage1` + `ZXC_REPORT_SEMANTIC_SHORTCUTS` + `ZXC_CHECK_OWNERSHIP=1`                                                                | **6/6 清单继续保持 `linear_search=0`、`narrow_append=0`、`byte_magic=0` 且 `[ownership-audit] total=0`**                            |
| 7 清单未引用检查（`w330-stage1`） | `scripts/report_unreferenced.py --bin w330-stage1 --fail-on-findings`                                                                                           | **`manifests=7 files=0 exports=0`**（`reachable=11948/12003`）                                                                      |
| 编译器 / CLI / Pkgs / Lint / Node | `compiler`（`test-rx test`）、`cli`（build + `test test-stores` + `store_paths_test` 16/16 + `watch_test` 1/1）、`pkgs` build、6 包 `zxc lint --max-lines 2000` | **`COMPILER_TESTS=PASS` · `CLI_TESTS=PASS` · `PKGS_BUILD=PASS` · `LINT_6_PKGS=0 errors`**                                           |
| `packages/test` 全套回归          | `test-arena`（`ReleaseSafe`）+ `test-verification` + Batch B（13 套）+ Batch C（12 套，`ReleaseSmall`）                                                         | **全部 26 套干净套件全绿（`BATCH_B_DONE` + `BATCH_C_DONE`）**                                                                       |
| 仓规与硬门禁审计                  | `test_repo_rules`（`26/26 OK`）+ `check_repo_rules.py --files --base HEAD --check-serve` + `audit_wave.py --diagnosis-gate --check-serve`                       | **`26/26 OK` · `REPO_RULES=PASS` · `AUDIT=PASS`**                                                                                   |
