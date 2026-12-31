# 行为健康诊断

- **最新更新时间**：`2026-12-31 11:05`
- **当前状态**：**健康 / 风险提示：`plan-723` Track A 未覆盖 `entry.zig:84-97`（`DX-130` 实测若 RSS 仍偏高需直修 `entry.zig`），无阻断纠偏项**
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`）。

## 1. 本周期核查结论（`09:05 -> 11:05`）

1. **`GS-2` 完整落地，`plan-723` 响应 `10:44` 指令及时且有序**：
    - `10:20` `f0a0f5dd6`（`[x] GS-2`）：`packages/{std,core}` 跨 `163` 个 `.zx` 文件净减 **664 行**（`PROD_ZIG=+0`、`SEED_NET=+0`、`unref == 0`），`bin=15.85 MB`（`-16,416 B`），`smoke_stage1` **`12.09 s / 274 MB PASS`**（`rss_curve +1MB/+0.2%`、`wall_curve +0.04s/+0.3%`、`15w_norm_low +1.6%`）。
    - 在途 `plan-723`：3 路子代理（`f811d5af`、`47be38a8`、`e948360c`）于 `10:55:55` 派发、`10:58:02` 完成、`10:58:21` 全部清理；主控 `10:58:35` 即注意到 `10:44` 更新并按“先改计划再执行”于 `11:04` 将已定案的 `DX-127`（方案 2）补入 `plan-723.md` Track D1/D2。
    - 磁盘与缓存：剩余 `615Gi`（`32%`），`packages/test/.zig-cache` 由 `23G` 小幅回升至 `26G`（`.zig-cache` `5.0G`、`compiler` `3.2G`、`cli` `2.0G`），暂无需干预。
2. **源码级 `(g)` 深挖发现（未写 `docs/todos_self_hosted.md`，因正被活跃会话修改）**：
    - **重点风险（`DX-130` 遗漏 `entry.zig:84-97`）**：`plan-723.md` Track A 限定 `PROD_ZIG == 0`，只优化了 `packages/compiler/src/zx/modules/monomorphize/{topo,compact,check_init,select_checks}.zx` 与 `run.rx`（已将 `remapExprCalls` 改为首改单次拷贝并预分配 `buildComplete` 14 列、按 `select_checks` 增量筛待检函数）。**但 `packages/compiler/src/zx/modules/project/execution/entry.zig:84-97` 在 `has_type_params` 为真时仍会在长寿命 `project.allocator` 上对全程序重跑 `ownership/check.zig`（第 87 行）并将 `project.verified = .{}` 清零后全量重跑 `Validate.validateProjectPrefix`（第 93–96 行）。**
    - **次要性能点（`packages/compiler/src/zx/modules/monomorphize/select_checks.zx:44-70`）**：`marked` 固定点 `while (s.changed)` 每轮全量扫描 `count` 个函数与全部表达式；`topo.zx` 已保证被调方索引小于调用方索引（且第 77 行逆序输出配合 `check_prepare.zx` 尾弹出栈的顺序正确），无环情形下改用单遍前向传播可大幅减少重复扫描开销。
    - **`next_directory.zx:18-22` 复核进展**：Track C 已移除冗余 `const local = copy(base)` 并在 `packages/test/tests/package_manifest/workspace_cases.ts:38` 新增 3 层多分支测试 `multi-branch three-level nested traversal`；源码层确认 `mut q = queued` 走 `StatementKind.MutBind`（`resume_mut_bind.zx:210-217` -> `genz/.../emit/mut_bind.zx:15-17` `isMutation`/`bindMutation`），待 `workspace_test.ts` 实跑通过即可关闭该复核项。
3. **本周期用户定案指令（`10:44` 已入 `docs/user_request.log`）**：
    - `DX-127` 确认采用**方案 2**：带 `mut` 参数的原地修改调用允许直接作为独立语句忽略普通返回值（错误集与需要处理的特殊资源除外），纳入正常执行队列。
    - 后续不再出现“待确认/待用户确认”事项，由 AI 直接按最佳、最自然、最合乎常识的方案自主拍板定案并推进。

## 2. 后续执行与验收提示（供活跃会话参考）

1. 完成 `plan-723` Track D1/D2 与串行集成后，运行 `scripts/smoke_stage1.py` 实测 `main.pkg.yaml` 真实实例化 `writeKeyAt<K>` 的峰值 RSS 与 `infer` 耗时：若仍明显高于 `~275 MB` 或 `infer` 放大，**直接按 `docs/todos_self_hosted.md` `DX-130` 原定口径修补 `packages/compiler/src/zx/modules/project/execution/entry.zig:84-97` 的全量 `ownership/check.zig` 与 `project.verified = .{}` 清零**（勿仅在 `monomorphize/*.zx` 局部微调）；顺手可评估将 `select_checks.zx:44-70` 改为沿拓扑序单遍传播。
2. 跑通 `workspace_test.ts` 中新增 3 层多分支目录发现用例后，即可确认 `next_directory.zx:18-22` 未丢出队更新并关闭该历史复核点。
3. 严守自主定案规则：后续新识别的语法/边界/缺陷条目均直接定案排期，不再标注“待确认/待用户确认”。
