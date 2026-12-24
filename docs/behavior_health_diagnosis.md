# 行为健康诊断

- **最新更新时间**：`2026-12-24 13:05`
- **当前状态**：**需纠偏（`drift` 中轻度：`audit_wave.py --wave-gate` 实测 `AUDIT=FAIL`、`smoke_stage1` 贴线 `11.94/11.99s` 且本波混入 `FunctionFacts` 并发化大改、`packages/test/.zig-cache` 两小时暴涨 `+21G` 至 `59G`、2 套件 212 项失败仍以“基线漂移”挂账、8 个闲置 `flash_lite` wrapper 子代理未清理）**
- **目标会话**：`11aa87e1-3710-49b5-ba56-3bbfc5b59495`（手动 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；严禁放宽 `scripts/smoke_stage1.py` 默认阈值 `1200MB / 12.0s`）

## 1. 近两小时执行复核（11:05–13:05）

- **已消解与正向进展**：
    - `test-mut`（`4/12 -> 12/12`）与 `test-ownership-contracts`（`165/166 -> 166/166`）已全部修绿；`packages/` 中已无 `inout` 残留，无新增 `>360L` `.zx`/`.rx` 文件。
    - `11:05` 指出的微文件已收拢：`mut_check/` 由 `53f / 4,839L` 合并至 `32f / 4,716L`（移除 `bitset/` 7 个微文件与 `line_col/` 目录）；`mut_lower` 迁入 `zx/analysis/analyzer/mut_lower/`（`10f -> 7f`）。
    - 构建重试大幅收敛：`bootstrap-stage` 构建调用由前两小时 `47` 次 / `61` 次 `InvalidParserSource` 降至 **`11` 次 / `2` 次**。
    - 补跑了 `6` 次 `smoke_stage1.py`，末两次空载隔离结果为 `11.94s / 657MB` 与 `11.99s / 624MB`（`bin=15.88MB`，`STAGE1_SMOKE=PASS`）；零多余 worktree，零残留 `zxc-bootstrap`/`zig` 进程。
- **实证问题与风险**：
    - **波次收口门禁未过（`(d)`）**：`plan-600.md` 与 `wave-600.md` 已先写完并宣称“无新增未引用导出或越界写法”，但只读复测 `audit_wave.py --base HEAD --wave-gate --check-serve` 实测 **`AUDIT=FAIL`**（`6` 处硬阻断：`mut_lower/{mut_write_build.zx:6,validate_mut_place.zx:9}` `error[barrel]` × 2；`fingerprint/unit/request/model.zx:44`、`state_hooks/ast_lower/build_listener_ast.zx:29`、`statements/traversal/initial.zx:21` `hint[large-input]` × 3；`uniqueness/order/order_expression.zx:194` `no-comments` × 1）。同时 `task-45158` `test:rules` 另报 `packages/lint/src/semantic/{generator,pipeline}/model.zx` `hint[large-input]`。
    - **贴线压过红线 + 功能波混入并发性能大改（`(b)` / `(c)`）**：前 `4` 次 `smoke_stage1.py` 均越过 `12.00s`（`12.21–12.35s`）；随后在 `MVS-1/2` 功能波内改了 `backends/zig/modules.zig`（`batch_size: 6144 -> 8192`）并在 `packages/genz/src/zx/function_analysis/generated.zig` 新增 `std.Thread.spawn` 并发 `FunctionFactsPart`（`+79/-26`，`NET=+53L`，导致本波 `PROD_ZIG +306/-59 NET=+247`）。最终 `wall=11.94s / 11.99s` 仅余 **`0.01–0.06s`** 余量，`max_rss=624–657MB` 较 `wave-599`（`537–588MB`）升约 **`+12%`**，`bin=15.88MB`（较 `15.42MB` 增 `+0.46MB`）。
    - **缓存暴涨与闲置子代理未清理（`(d)`）**：`packages/test/.zig-cache` 由 `32G`（09:05）→ `38G`（11:05）→ **`59G`**（13:04，两小时净增 **`+21G`**，`z/` 52k 项、`cli-functions/` 47k 项、`bootstrap-functions/` 13k 项），根分区可用空间降至 `586Gi`（`.zig-cache/old-compiler-cache` 仍占 `27G`）。本周期 `11aa87e1` 派发 `8` 个 `flash_lite` Codex wrapper 子代理、`0` 次 `manage_subagents(Action="kill")`（当前全部 `RUN_STATE_IDLE`，但未及时回收）。
    - **“基线既有失败”挂账未消（`(e)`）**：`wave-600.md` 将 `test-private-functions`（`2/13`，实测 `alloc_index` 期望 `1` 得 `0`，系 `06c9544f2` 扩大 `program_needs_arena.zx` 命中 `1024B` 内联缓冲所致）与 `conformance-frontend`（`210/6,693`，`operators` 204 等）标为“与本次无关，留待专项处理”，但未补验当前 `HEAD` 对照或将其排入 `docs/todos_self_hosted.md`。
- **并发文档提醒（非跑偏）**：`b1c87f2a`（`11:20` 已空闲）新增 `docs/zx_compact_zig_codegen_plan.md`（`CZ-1..6`）并更新了 `docs/todos_self_hosted.md`、`docs/zx_build_speed_architecture_plan.md` 与 `docs/user_request.log`；本次巡检遵守冲突规则未改写 `docs/todos_self_hosted.md`。

## 2. 建议合入 `docs/todos_self_hosted.md` 的待办项（因目标文件当前有未提交修改）

- `[ ]` **`DX-44`（验证卫生 / 归位章节：`DX`）**：核实并清零 `conformance-frontend`（`210/6,693`：`operators` 204、`relational_string_order` 3、`object_computed` 2、`enum_missing_default` 1）与 `test-private-functions`（`2/13`：`limited.alloc_index` 期望 `1` 实得 `0`，`06c9544f2` 扩大 `program_needs_arena.zx` 命中 `1024B` 内联缓冲所致）；逐项区分“旧用例断言过期”与“真实语义回归”，确认行为后更新用例或修复编译器，禁止长期以“基线既有漂移”跳过（前置：无；验收：两套件 100% 通过）。

## 3. 明确纠偏指令（目标会话 `11aa87e1` 立即遵守）

1. **先修通 `audit_wave.py --wave-gate` 全部 6 处阻断与 `test:rules` 报错再提交**：修复 `mut_lower/{mut_write_build.zx,validate_mut_place.zx}` `no-barrel-bypass`、清理 `order_expression.zx:194` 注释、收拢报错的 `large-input` 结构（含 `packages/lint/src/semantic/{generator,pipeline}/model.zx` 若属本波触发），严禁在 `AUDIT=FAIL` 时把 `plan-600.md`/`wave-600.md` 标为已收口或提交。
2. **禁止后续功能波再混入并发/调度性能大改，并立即给 `12.0s` 红线腾出安全余量**：本波提交前先确认 `FunctionFactsPart` 并发化无数据竞争且在 `wave-600.md` 诚实记录；紧随本波之后，**先单独开性能优化波落地 `BS-1a` / `BS-2` / `CZ-1`**（不要带 `0.01s` 余量硬上 `MVS-3..7`），严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。
3. **补记并尽快清理两套件挂账失败 + 保留 `b1c87f2a` 文档**：把上方 `DX-44` 合入 `docs/todos_self_hosted.md` 并在后续独立修复波清零 `conformance-frontend` 与 `test-private-functions`；提交时务必保留 `b1c87f2a` 的 `docs/zx_compact_zig_codegen_plan.md`、`docs/zx_build_speed_architecture_plan.md` 等需求文档。
4. **回收闲置子代理并控制测试缓存膨胀**：收口时调用 `manage_subagents` 清理已闲置的 `flash_lite` wrapper 子代理；提交完成后按 `skills/build-artifact-cleanup/SKILL.md` 清理 `packages/test/.zig-cache` 陈旧条目（当前 `59G`，保护 `.cleanup-keep` 内的 `w579-stage3` 与 `zig-aarch64-macos-0.17.1.tar.xz`）与 `.zig-cache/old-compiler-cache`（`27G`）。
