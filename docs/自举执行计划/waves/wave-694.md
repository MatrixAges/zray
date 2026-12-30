# Wave 694 — `LG-3`: 泛型热路径防退化、边界验收与单分区 `ReleaseSmall` `stage0` 晋升

- **结论**：按 [plan-694.md](../plans/plan-694.md) 完成 `LG-3`：补齐泛型热路径零分配快扫与 `genz` `Kind.TypeParam`/`Kind.TypeTemplate` 支持，修复泛型 `Task` 实例化诊断并收敛 `validate_copy` 为单遍 `O(V+E)` 扫描，补全跨 `.zxcir` 去重、`TaggedBox<Handle>` `emitModules` 与嵌套仿射拒收边界测试；单分区 `ReleaseSmall` 三阶段冷自编译 `stage1 == stage2 == stage3` 逐字节一致（`16,526,320 B`），3× 空载 `smoke_stage1.py` 全部达标并晋升 `w694-stage3`（零触碰 `packages/website/`）。
- **Metrics**：`stage1==stage2==stage3=PASS (16,526,320 B, e4cebc40…)` | `smoke_stage1 3x=11.83–11.86s, 272–273MB, ast_check=PASS` | `compiler test + 9 test suites=PASS (8m31s incl. ReleaseFast zxc rebuild)` | `format:zray:check=PASS` | `AUDIT=PASS (EFF_RX_ZX=+115, PROD_ZIG=+0, SEED_NET=+0)` | `REPO_RULES=PASS`
- **核心改动**：
    - `expressions/generics/{has_type_param,count_params}.zx` 与 `traversal/{coercion,sequence/next,sequence/finish,imported/enter/enter}.zx`：增加 `kind_type_param` 字节快扫与轻量 `seen` 去重，收窄非泛型路径触发条件，守住单分区 `smoke_stage1` `<= 12.0s` 预算。
    - `packages/genz/src/analysis/{names/fields,uniqueness/identity/types/{tag,row}}.zx`：补齐 `Kind.TypeParam`/`Kind.TypeTemplate` 分支，修复泛型模板保留场景下 `emitModules` 的 `IndexOutOfBounds`。
    - `packages/compiler/src/zx/modules/monomorphize/validate_copy.zx` 与 `expressions/generics/check_subst.zx`：迭代扫描容器拦截嵌套仿射 `copy(x)`，改为循环内直判 `NativeReference && (second & 1) != 0` 并复用 `core/type_table` `isUnary`；在 `check_subst` 拦截 `Kind.Task` 实例化并给出 `ownership` 诊断。
    - `packages/test/tests/generics/lg2_test.zig`：新增跨 `.zxcir` 多包共享 `push_back<Order>` 去重断言、`TaggedBox<Handle>` `emitModules`（含 `defer`/`close` 与 `std.zig.Ast.parse`），以及 `dup<T>` 拒收 `Task<u64>` 与 `Box<Atomic<u64>>` 负例。
- **Diff 摘要**：`19` 文件（`EFF_RX_ZX +115`，`PROD_ZIG +0`，含巡检 `AGENTS.md`/`behavior_health_diagnosis.md` 与历史报告轮换；`packages/website/` 未改）；下一步规划 `LG-4`（仓内半页极简泛型规范同步与 `[x] AR-14` 收口）。
