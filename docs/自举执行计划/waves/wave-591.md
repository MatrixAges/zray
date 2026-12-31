# Wave 591: 完成 `DX-38`（展开基死性、`std:test/fs` 纯只读隔离、20 处冗余拷贝清零与状态边界诊断）

**结论**：完成 [todos_self_hosted.md](../../todos_self_hosted.md) `DX-38`（`--diagnosis-gate`，零新语法、免重编 `stage0`）：补齐结构体展开基 `Object.evaluation` 槽位掩码并恢复整结构体逃逸 `SubsequentRef` 检测；以纯只读 `require_dir.zx` 解耦 `std:test/fs` 伪写污染并清除 20 处冗余 `copy(...)`；按用户决议保持有状态助调边界并在诊断中给出纯函数重构示例（同时将巡检建议纳入待办 `DX-39`）。

- **指标**：`18 files changed, +315/-579`（纯诊断与库代码清理，`FILES_ZIG=0`）；`smoke_stage1.py` `wall=11.72s max_rss=426MB bin=14.60MB STAGE1_SMOKE=PASS`。
- **展开基死性与边界诊断**：`find_subsequent_ref.zx` 对 `ExpressionKind.Object` 的展开基 `evaluation` 节点（非字段值槽位）置掩码并移除 `lhs != related[0]` 临时旁路；`enter.zx:70` 保持 `__zx_eff_defer`/`__zx_listener_` 授权限制并补充纯函数+`useState(state)` 重构示例。
- **只读路径隔离与 20 处拷贝清零**：`std:test/fs` 新增内部纯只读 `require_dir.zx`，`children.zx`/`rename_path.zx`/`ensure_dirs.zx` 不再借写路径判存在，清零 `ensure_dirs` (3)、`remove` (6)、`move` (7，配合 `Map.delete` 返回二元组与后置 `.with`) 及 `verify/fsm/{hit,record_mutation,suites/fsm_suite}` (4，分离 `createReach(tags)` 实例) 共 20 处冗余 `copy(...)`；核定 `secure_map` (9) 与 `truncate.zx` (1) 为语义必需快照。
- **回归与门禁全绿**：`packages/{compiler,cli}`、`test-ownership-contracts` (166/166)、`test-dx123` (25/25)、`test-m4`、`test-standard-test-doubles` (9/9)、`test-standard-bt8-security` (4/4)、`test-verify` (8/8)、`test-library-rx-boundary` (8/8)、`test-function-updates`、`format:check`、`test:rules` (56/56) 与 `zxc lint` 全过；计划 [plan-591.md](../plans/plan-591.md)，pinned `stage0` 见 [HANDOFF.md](../HANDOFF.md)。
