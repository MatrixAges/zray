# Wave 327：Part C3-b (2/2) `packages/genz/src` 全量 `xs.append(v)` 迁移与全仓 `narrow_append` 清零

## 1. 目标与边界

- **前置依赖**：Wave 325–326 已完成 `narrow_append.zx` 语义检测（含自推豁免）与 `cli`/`core`/`compiler` 的 `xs.append(v)` 迁移。本波承接 [标签联合 Switch、字面量模式与集合查找方案](../../zx_union_switch_literals_find_plan.md) §C3.4–§C3.6（`todos_self_hosted.md` 第 154 行子项），将最后 `packages/genz/src` 剩余的 `47` 文件 `89` 处命中全部迁移为 `xs.append(v)`，使全仓 6 大工作区清单 `narrow_append` 全面归零。
- **范围约束**：严格不动 `.zig` 生产源码（`PROD_ZIG NET=0`）；复用 `w314-stage3` 执行 Tier 1 快验；不勾选 `todos_self_hosted.md` 第 154 行（留待 Wave 328 完成 `Part C3-c` 线扫规则与迁移后再一并收口）。

## 2. 改动明细（`packages/genz/src` 共 `47` 个文件，`+505/-477`，`PROD_ZIG NET=0`）

1. **`analysis/{abi,expressions,external,host,iteration,partition,shape,state,string_append}`（`23` 文件 `35` 处）**：
    - `abi/view/{namespace,reexports}.zx`（提取 `buildTarget` 处理 `match` 分支内对象返回）、`expressions/read/emit_field_path.zx`、`external/finish.zx`、`host/node/runner/capability.zx`、`host/wasm/{capabilities,is_scalar,scalar_exports,scalar_finish,scalar_input,scalar_type,variable}.zx`。
    - `iteration/{assignment/publish,borrow/walk/enter,conversion/walk/enter,types/walk/{advance,append}}.zx`（`publish.zx` 提取 `writeAssignment` 辅助函数；`advance.zx` 合并 pre-push `leaves.append(id)`）。
    - `partition/root/{indexed_modules,modules}.zx`、`shape/walk.zx`、`state/conversion/{plan/append,view/enter}.zx` 与 `string_append/analyze_loop.zx`（仅在 `existing.isNull` 分支内部调用 `s.slots.append(entry.field_index)`）。
2. **`analysis/types/`（`14` 文件 `42` 处）**：
    - `abi/emit.zx`、`abi/emit/{map_set,named,task,wrapped}.zx`、`definitions/construct.zx`、`definitions/construct/{definition,map_set,task}.zx` 与 `state/construct/{aggregate,list,optional,selected,step}.zx`（前置解构多数组 `.append(...)`，并在 `aggregate.zx` 提取 `optionalWrap`、`emit.zx`/`step.zx` 改为浅层早返回）。
3. **`analysis/uniqueness/` 与 `ast/declarations/`（`10` 文件 `12` 处）**：
    - **严格保留推入后长度等价语义**：`uniqueness/function/updates/{marks,merge}.zx`（1-based 哈希桶下标 `upd_id + 1`）与 `uniqueness/topology/tarjan.zx`（闭区间尾标 `scc_end_prev + 1`）；`uniqueness/sites/iteration_effects.zx` 新增循环态 `ro_len: u32` 跨分支同步维护 `state.readonly` 长度，在无多余计数扫描的前提下精确替换 `integers.narrow(state.readonly.length)`。
    - `uniqueness/order/walk.zx`、`uniqueness/sites/trace.zx` 与 `ast/declarations/{append_constant,table/{batch,constant,function}}.zx`。
    - 同步裁剪不再使用 `std:integer` 的文件导入；按 C3.6 口径登记存量变化：`packages/genz/src` 的 `integers.narrow(*.length)` 从 `197` 文件 `325` 处降至 `164` 文件 `263` 处（`-62`，`6` 清单语义 `narrow_append` 从 `47f/89 -> 0`）。

## 3. 验证与性能数据（`STAGE0=w314-stage3`）

| 检查项                            | 命令 / 工况                                                                                                                                                     | 实测结果                                                                                                                                   |
| :-------------------------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------- | :----------------------------------------------------------------------------------------------------------------------------------------- |
| Stage1 冒烟（`w327-stage1`）      | `scripts/smoke_stage1.py --bin w327-stage1`                                                                                                                     | **`wall=10.82s` / `max_rss=247MB` / `bin=11.44MB`**（`infer 4737ms / emit 4105ms / write 281ms`，`9345` 模块，`STAGE1_SMOKE=PASS`）        |
| 6 清单普查复核 + 所有权审计       | 重建 `cli`/`pkgs` 后跑 `w327-stage1` + `ZXC_REPORT_SEMANTIC_SHORTCUTS` + `ZXC_CHECK_OWNERSHIP=1`                                                                | **6/6 清单全部 `narrow_append=0`、`byte_magic=0` 且 `[ownership-audit] total=0`**（`execution`, `host`, `io`, `main`, `cli`, `pkgs` 全零） |
| 7 清单未引用检查（`w327-stage1`） | `scripts/report_unreferenced.py --bin w327-stage1 --fail-on-findings`                                                                                           | **`manifests=7 files=0 exports=0`**（`reachable=11946/12001`）                                                                             |
| 编译器 / CLI / Pkgs / Lint / Node | `compiler`（`test-rx test`）、`cli`（build + `test test-stores` + `store_paths_test` 16/16 + `watch_test` 1/1）、`pkgs` build、6 包 `zxc lint --max-lines 2000` | **`COMPILER_TESTS=PASS` · `CLI_TESTS=PASS` · `PKGS_BUILD=PASS` · `LINT_6_PKGS=0 errors`**                                                  |
| `packages/test` 全套回归          | `test-arena`（`ReleaseSafe`）+ `test-verification` + Batch B（12 套）+ Batch C（12 套，`ReleaseSmall`）                                                         | **全部 26 套干净套件全绿（`BATCH_B_DONE` + `BATCH_C_DONE`）**                                                                              |
| 仓规与硬门禁审计                  | `test_repo_rules`（`26/26 OK`）+ `check_repo_rules.py --files --base HEAD --check-serve` + `audit_wave.py --diagnosis-gate --check-serve`                       | **`26/26 OK` · `REPO_RULES=PASS` · `AUDIT=PASS`**                                                                                          |
