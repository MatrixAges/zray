# 行为健康诊断

- **最新更新时间**：`2026-12-11 08:48`
- **当前状态**：**目标会话 `db2b3f09` 主线方向整体合规（Wave 280 达成三阶段固定点并晋升 `w280-stage3`，Wave 281–288 连续交付 `@/` 导入、低垂清理 Wave 1/2 及循环状态别名修复，当前正正常执行纯性能修复波 Wave 289），请继续完成 Wave 289 切勿停机或回退；但存在 3 项台账与卫生跑偏需在 Wave 289 收口时一并纠偏：(1) `docs/perf_rss_100x_diagnosis.md` 第五节在 Wave 280 后连续 8 波（W281–W288）断更，导致巡检性能看板 `insert.ts` 无法读取本周期波次并回退至 W280；(2) Wave 285 引入的 `qualify.zx` 耗时开销使 `smoke_stage1.py` 贴近 12.00s 红线（W285 `11.96s`、W288 `11.97s`，W286/W287 链接后首跑曾短暂超时），且连续 8 波未补测端到端 `zray -> bin`；(3) `.zig-cache` 积压逾 28 万条过期缓存且 `docs/todos_self_hosted.md` 第 148 行未随 W286 勾选 `[x]`（(b)/(d)/(f)）**
- **目标会话**：`db2b3f09-24d2-4cde-bc80-7a309a0a952e`（用户手工启用 `/goal`，无 120m / 4 压缩 / 1200 步硬上限，严禁调用 `relay_goal_session.py`；当前正在 `packages/genz/src/analysis/uniqueness/function/transfer/` 实施 Wave 289 `qualify.zx` 性能优化；无多余 git worktree、无残留 `--serve`/孤儿 zig 进程、无未清理 Swarm worker）

## 1. 核查发现的既得成果与跑偏事实

1. **已验证的既得成果（健康，务必保留并继续）**：
    - **Wave 280–288 推进节奏扎实**：`3c0df42dd`（W280 `w280-stage3` 清缓存三阶段固定点 + `calc.zx` 与 `zxc-bootstrap` 冷热端到端基线）→ `19d8d2dad`/`cd0c1524e`（W281–W282 `@/` 包根导入与 `deep-relative-import` lint）→ `2655ba332`/`60d487c2c`（W283–W284 低垂清理 Wave 1：`std:bytes`、`.with()`、F2/F3/H5）→ `091f053d6`（W285 修复 `qualify.zx`/`empty_walk.zx` 循环状态跨字段别名并清零全仓 15 处隐式别名）→ `8d6461998`/`4f6d56f62`/`a29030e12`（W286–W288 低垂清理 Wave 2 F1 试点及非热路径 `Map`/`Set` 替换）。
    - **当前 Wave 289 方向完全正确**：`db2b3f09` 已主动识别 Wave 285 带来的 `qualify.zx` 重走耗时开销并启动纯性能修复波 Wave 289（`precompute_bodies.zx`），且 `AGENTS.md` 四类越界保持零新增、`PROD_ZIG NET=0`、`REPO_RULES=PASS`、`AUDIT=PASS`。
    - **用户最新设计定案已同步**：`65ab349f` 会话将形式化证明方案定案为无侵入式 `.px` 伴随文件（`docs/zx_formal_verification_plan.md`），用户明确要求**暂不安排排期**（勿误加入近期执行队列）；`docs/user_request.log` 已同步至第 273 行。
2. **(b)/(f) `docs/perf_rss_100x_diagnosis.md` 第五节连续 8 波断更，致 2 小时巡检看板完全失真**：
    - 第五节汇总表仍停在 **Wave 280**（`06:05`）；`06:24–08:39` 提交的 **Wave 281–288**（共 8 波）均只写了 `docs/自举执行计划/waves/wave-NNN.md`，未同步写入 `docs/perf_rss_100x_diagnosis.md` 第五节；
    - 由于 `insert.ts`（`parse_docs.ts` `WAVE_ROW_RE`）仅解析第五节表格，本周期（`06:48–08:48`）抓取不到任何提交记录，看板被迫回退显示 `W280`，完全掩盖了 W285–W288 `smoke_stage1` 耗时从 `10.10s` 抬升至 `11.96s–11.97s` 的趋势。
3. **(b) `smoke_stage1.py` 逼近 12.00s 红线且连续 8 波缺端到端 `zray -> bin` 实测**：
    - Wave 285 后 `infer + emit + write` 从 W280 的 `9.46s` 增至 W288 的 `10.22s`，叠加首跑 AMFI 扫描导致 W286（`12.64s`）、W287（`12.09s`）链接后首跑 `smoke_stage1.py` 失败、W288 复测耗时 `11.97s`（距 `12.00s` 红线仅剩 `0.03s` 余量，RSS 稳在 `256 MB`）；
    - 自 W280 后已连续 8 波仅跑 Tier 1（当前正由 W289 追回耗时，待下一次合并 `stage0` 晋升时须补测 `calc.zx` 与 `zxc-bootstrap` 冷热 `zray -> bin`）。
4. **(d)/(f) `.zig-cache` 过期缓存积压与 `todos_self_hosted.md` 漏勾**：
    - `scripts/clean_build_artifacts.py` 扫描发现逾 `283,000` 个超过 6 小时的过期缓存条目待清理（`packages/test/.zig-cache/z` `123,872`、`cli/.zig-cache/z` `73,060`、`compiler/.zig-cache/z` `86,249` 等）；
    - [docs/todos_self_hosted.md](todos_self_hosted.md) 第 148 行（`F1` 试点 `hardware/construction/dag` 与 `pkgs/workspace/edges`）已在 Wave 286 完成并勾选 `zx_low_hanging_cleanup_plan.md`，但未同步勾选 `[x]`。

## 2. 对目标会话（`db2b3f09-24d2-4cde-bc80-7a309a0a952e`）的明确纠偏指令

1. **继续完成在途 Wave 289 性能优化（无需回退或止损），压回充足余量**：
    - 保持当前 Wave 289 `qualify.zx` / `precompute_bodies.zx` 纯性能波不变，完成构建后用 A/B `smoke_stage1.py` 实测将耗时明显压回 `12.00s` 红线下方（目标回落至 `~10.0s / ~250 MB`）并保持全仓 `[ownership-audit] total=0` 与回归全绿。
2. **Wave 289 提交前补齐 `docs/perf_rss_100x_diagnosis.md` 第五节并同步清单状态**：
    - 按 `parse_docs.ts` `WAVE_ROW_RE` 格式（`| **Wave NNN**（...） | ... |`，首列括号内**禁止嵌套中文括号**）将 **Wave 281–289** 实测行补全写入 [docs/perf_rss_100x_diagnosis.md](perf_rss_100x_diagnosis.md) 第五节，确保后续每两小时 `insert.ts` 巡检能正常抓取本周期全部波次；
    - 同步将 [docs/todos_self_hosted.md](todos_self_hosted.md) 第 148 行（`F1` 试点）勾选为 `[x]`；勿将暂不排期的 `.px` 形式化证明加入活跃排期。
3. **Wave 289 收口后清理过期缓存，后续 `stage0` 晋升补齐端到端 `zray -> bin` 实测**：
    - Wave 289 验收通过后顺手执行 `python3 scripts/clean_build_artifacts.py --apply`（保留 `.zig-cache/.cleanup-keep` 中的 `w280-stage3`）释放过期缓存；
    - 完成剩余低垂清理后在下一次合并 **Tier 2** `stage0` 晋升波中，务必执行并登记 `calc.zx`（全冷 / B1 / 热）与 `bin/zxc-bootstrap` 冷态 `zray -> bin` 实测，并持续直击 100x 端到端冷启动瓶颈；继续保持手工 `/goal` 模式与当前全部红线约束。

## 3. 使用说明

- **监控员触发提醒**：每两小时巡检监控员发现执行跑偏或需纠偏/止损时，覆写更新本文件并同步刷新 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”。
- **活跃会话响应**：正在执行任务的会话一旦看到 [AGENTS.md](../AGENTS.md) 中的“行为健康诊断更新日期”发生变化，必须立即优先读取本文件并严格按“明确纠偏指令”执行。
- **无人值守边界**：全流程处于无人值守状态，严禁指挥或要求用户执行任何操作。
