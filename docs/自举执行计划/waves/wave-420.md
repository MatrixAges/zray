# Wave 420 (`H-lint-ssot-1`: Unify `zxc lint` Rules Across All Modes)

**结论**：完成 `H-lint-ssot-1`——抽离共享 `barrel.zig` 并新增 `policy.zig` 统一接入单文件、`--semantic` 与 `--workspace` 全模式，补齐 `.d.zx` 含 `ref` 的声明顺序及 `.state.zx` 单文件兼容，清除核心仓仅存的 2 处纯转发 `.zx` 微包装并全量通过 9 核心包目录自检（16s 零报错）与 109 项 lint 回归测试。

- **Stage1 & Verify**：`w420-stage1`（`-Doptimize=ReleaseSmall`）`BIN=12,914,512 B`（`12.32 MB` <= `13,631,488 B`），`Segment __TEXT=12,701,273 B`（净减 `176 B`）；`smoke_stage1.py` `wall=10.30s max_rss=280MB`（`STAGE1_SMOKE=PASS`）；4 清单 `ZXC_CHECK_OWNERSHIP=1` 全 `total=0`；9 核心包/接口目标 `zxc lint --no-comments` `exit=0`（zero errors/false positives）；`test-semantic-lint`（94/94，含新增 `policy_test.ts` 与 `.d.zx`/`--semantic`/`--workspace` 回归）+ `test-shortcut-lint`（15/15）全绿（109/109）；`TIER1_VERIFY=PASS (12/12, 624.6s)`；`REPO_RULES=PASS`、`AUDIT=PASS (unref=0, micro_wrap=0, ptrCast=+0, bad_mem=0)`。

## 核心改动

1. **`.d.zx` 声明顺序补齐与核心微包装清理（`packages/compiler/src/`）**：在 `parser/native/header/start.zx` 将 `before_decls` 补齐 `in.refs.isEmpty`；物理删除 `zx/modules/project/target/package/path.zx`（`admit.zx` / `convention.zx` / `resolve_source_path.zx` 改直引 `@/zx/modules/path`）与 `zx/analysis/analyzer/module/privates/finish_ownership.zx`（并入 `append_one.zx` 并精简 `step.rx`）。
2. **`zxc lint` 规则补齐与全模式统一（`packages/cli/src/cli/lint/`）**：抽离 `barrel.zig`（含 RX `<Call fn="memory.*">` 边界拦截）并新建 `policy.zig` 实现 `.zx`/`.rx` 文件名 `snake_case` + 多后缀检查（含 `labels/` 豁免与 `.state.zx`）、基于 AST 的包内 `micro-wrapper` 纯转发拦截、`packages/std/` `.d.zx` 原生原子/`mutable_opaque` 检查及 `from "zig:*"` / `memory.*` / `bytes.loadAtomic*` 逃生边界检查（保留 `genz/uniqueness` 2 处 `SH-0` 前白名单）；统一接入 `source.zig`（含 `.state.zx` 语法豁免）与 `semantic.zig`（同步覆盖 `--semantic` 与 `--workspace`）。
3. **测试补强（`packages/test/tests/semantic_lint/`）**：新增 `policy_test.ts` 并注册至 `build/semantic_lint.zig`，扩充 `barrel_test.ts` `--semantic`/`--workspace` 闭环测试与 `comments_test.ts` `.d.zx` 注释回归测试，勾选 `[x] H-lint-ssot-1`。

- **Diff**：`PROD_ZIG +1052 -319 (NET=+733, SEED_NET=0)`，`EFF_RX_ZX +0 (eff +10/-10, raw +18/-44 net -26, del_zx=2, unref=0, micro_wrap=0)`。
