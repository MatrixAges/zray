# Wave 162：Stage 2B Phase 2B-3 彻底收官、`S2-C2` 推进与值优先 ABI 性能/内存根治

- **阶段**：Carbon 诊断整改期（Phase 2B-3 收尾完成；Stage 2B 待 P0 内部 `*const` ABI 方案调整压回 `~600 MB ps / < 1.0 GB maxrss / < 10s` 后最终封关）
- **基线**：`master@220afc077`

## 1. 核心交付

1. **Stage 2B Phase 2B-3 兼容层退役收尾（`todos_diagnosis.md` L191 `[x]`；Stage 2B 新增 P0 性能/内存方案调整子项）**：
    - 物理退役 `packages/std/src/abi.zig`、`ptrOrVal`、`bindAlloc`/`viewAlloc`/`borrowAlloc` 及 `core`/`std`/`genz`/`compiler` 中全部 `stage0` `*const` 双兼容包装；`ir.FunctionTable` 与 `ir.ContractTable` 扁平零分配绑定。
    - 修复 `packages/genz/src/analysis/functions/signature/finish.zx`（`inferred = store_count > 0 || tasks`）与 `<Parallel>` `parallel: bool` 贯通 `Entry.Flags` → `Body.Input` → `Signature.Input.tasks`，同步更新 3 处值优先 ABI 测试夹具。
2. **`S2-C2` 精确错误集与 SIMD 扩展**：
    - `packages/core/src/error_effects/` 移除 `<Store>`/`<Parallel>` 无条件 `unknown = true` 毒化。
    - `packages/genz/src/analysis/simd/` 扩展 8 种标量、`IntDivide`/`Remainder`、`@splat`、结合律 `.reduce` 与消费者 `emit_owned`。
3. **Wave 161 性能/内存严重退化根因定位与修复**：
    - **恢复内部 `*const` 借用与 `state/{frozen,element_storage,borrowing}`**：`callValue` `*const` 覆盖率升至 `48.7%`（3.5x W146），先降 RSS `5.51 GB -> 4.15 GB`。
    - **消除 `facade.zig` 静默回退与巨型按值可选 struct 膨胀**：`packages/core/src/facade.zig` + `facade_view.zig` 补齐 `can_value_out`（消除 `genz_analysis_facade` 23/29 路静默回退 `executeIn`）、`*const` 借用与 2 级分组 `TaggedUnion`；将 `frontend_modules_facade`（`68.5 KB -> 1 KB` 入口壳）、`genz_analysis_facade`（`17.6 KB -> 1 KB` 入口壳，并吸收 `UniquenessProgram` 远离 `40 KB` `LowerLoop`）、`execution_genz_facade`（`103.9 KB` 5 组联合）与 `compiler_facade`（`13.2 KB` 4 组联合）切换为分组 `TaggedUnion`（`entries.zig` 净增 `0`）。
    - **消除 `library.zig` Arena 滞留与 `facts.collect` / `BasisBuild` $O(N^2)$ `zx_weaken` 拷贝**：`library.zig` 为 `typeDeclarations`/`functionSignatureDeclarations` 使用即用即释局部 arena 并复用 `TypeScratch`；`packages/genz/src/analysis/state/{small_value,borrowing/select,has_list,records,queries/build}.zx` 消除内层 `loop` 未回传导致的 $O(N^2)$ `cap = 0` COW；`uniqueness/flow/solve/{fixpoint_pop,fixpoint_detach,fixpoint_visit,fixpoint_step,layer_row,layer_visits,layer_step}` 消除工作表与 DAG 分层 `rows` 别名毒化。
4. **防复发系统性门禁与提示词加固**：
    - `scripts/smoke_stage1.py` 增加 `main.json` 峰值 RSS（`--max-rss-mb`）与墙钟（`--max-wall-s`）硬红线门禁。
    - 更新 `AGENTS.md`、`skills/swarm-orchestrator/SKILL.md` 与 `docs/user_request.log`，固化 ABI 值优先与内部借用边界、巨型 facade / `ZxSlice` 状态机红线及 3 天冲刺快节奏验收纪律。

## 2. 验收与性能基准（`main.json` 3 轮冷构建中位数）

| 指标         | `wave146-stage2`（固定基线） | `wave161-stage2`（`220afc077`） |                      `wave162-stage2`（本次） |            较 W161 改善 |
| :----------- | ---------------------------: | ------------------------------: | --------------------------------------------: | ----------------------: |
| 墙钟（Wall） |                      `8.01s` |                        `22.11s` | **`17.91s`**（infer `5.55s` / emit `11.54s`） |   **`-4.20s` (-19.0%)** |
| 用户态 CPU   |                      `22.1s` |                        `92.43s` |                                  **`60.13s`** |  **`-32.30s` (-35.0%)** |
| 峰值 RSS     |                    `0.93 GB` |                       `5.51 GB` |                  **`2.78 GB`**（`2,657 MiB`） | **`-2.73 GB` (-49.5%)** |
| 二进制体积   |                    `9.72 MB` |                      `17.27 MB` |             **`15.89 MiB`**（`16,664,176 B`） |         **`-1.38 MiB`** |

- **三阶段自编译不动点**：`wave162-stage2 == wave162-stage3`（`BINARY_PARITY=EXACT`，SHA-256 `da7408c756fe02f7536a16024cada78f9d4c28f81f59593994ea51d44f7834f7`）；5 清单 `12,360 / 12,360` 文件逐字节一致（`collections` 75、`execution` 3,936、`growth` 131、`host` 219、`main` 7,999）。
- **门禁**：`smoke_stage1.py` (`STAGE1_SMOKE=PASS`)、`verify_tier1.py` (`TIER1_VERIFY=PASS`)、`audit_wave.py --diagnosis-gate` (`AUDIT=PASS`)、`check_repo_rules.py` (`REPO_RULES=PASS`)。
