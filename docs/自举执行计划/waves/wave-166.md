# Wave 166：Stage 2C `S2-C3` 唯一性 DAG 分层批量求解、热路径去 COW 与 $O(1)$ 写入前缀和

- **阶段**：Carbon 诊断整改期（`Stage 2C` 轨道 `S2-C3` 完结；固定 `stage0` 沿用 `.zig-cache/verification-tmp/stage2b-clean-stage2/bin/zxc-bootstrap`）
- **基线**：`master@f5ca53d69`

## 1. 核心交付（严格零 `.zx`/`.rx` -> Zig 旁路）

1. **`S2-C3.1` 纯 `.rx`/`.zx` Tarjan SCC + 双向 DAG 分层批量求解与热路径优化**：
    - `packages/genz/src/analysis/uniqueness/topology/{model.zx,tarjan.zx,depths.zx,bucket_sort.zx,layers.zx,build.rx}` & `program/open.rx`：以单层平铺循环在 `.zx` 中构建 Tarjan SCC 与正/反向 DAG 分层（无 COW 膨胀）。
    - `packages/genz/src/analysis/uniqueness/work/round/{model.zx,add_dirty.zx,feedback_batch.zx,take_layer.zx,plan_chunk.zx}` & `program/driver/{effect.zx,model.zx,begin_visits.rx,continue_visit.rx,visit_body.rx,visit_step.rx,visit_batch.rx,resume.rx}`：扩展驱动协议按层批量派发 `VisitBatch`（`op_switch=+0`、`entries=+0`）。
    - `packages/genz/src/zx/uniqueness/{ahead.zig,program/{driver,visits}.zig}`：新增 `Pool.runBatch`（`stride = 1`、有界 `futexWake`）与 `visits.batch`（worker 只读探测与无锁分析、主线程确定性 `Reuse.apply` + `Updates.commit`），严格保持语义与调度全在 `.rx`/`.zx`。
    - `packages/genz/src/analysis/uniqueness/function/{levels/{init_deps,settle,visit,visit_tracked}.zx,summary/{contributions,outputs}.zx,updates/merge.zx}` & `sites/classify.zx`：消除 `init_deps` `known`/`carried` COW 弱化（`zx_weaken_*`）、`visit.zx` 中 `completion` 双次 `Context` 转换、内层 `contributions`/`outputs` `Context`/`Carried` 重复装箱与缓存短路、`merge.zx` 稳态快速跳过及 `classify.zx` 空站点短路。
2. **`S2-C3.2` 多级分离字段区间追踪回归验证**：
    - 经核查 `packages/genz/src/analysis/uniqueness/sites/` 已完整实现按扁平化槽位区间 `[lo, hi)` 的嵌套字段分离所有权追踪；在 `packages/compiler/tests/ownership/consumption_test.zig` 新增兄弟结构体列表字段（`{ left: [1, 2], right: [3, 4] }`）独立追踪回归测试。
3. **`S2-C3.3` $O(1)$ Store 写入前缀和表**：
    - `packages/genz/src/analysis/uniqueness/order/{write_prefix.zx,store_interference.zx,store_getters.zx}`：按 Store 槽预处理前缀和表，`store_interference.zx` 以 $O(1)$ 区间减法判定借用干扰。

## 2. 实测指标、测试与审计门禁（`main.json`，`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）

| 指标                               | 基线（`wave165`）                        | 本波实测（`stage1`）                                      | 变化幅度                      | 门禁               |
| ---------------------------------- | ---------------------------------------- | --------------------------------------------------------- | ----------------------------- | ------------------ |
| 墙钟耗时 (`wall`)                  | `8.45s–8.47s`（`ZXC_PROFILE=1` `8.09s`） | **`7.33s`**（Run 1 `8.49s`；`ZXC_PROFILE=1` **`7.05s`**） | **`-1.12s to -1.14s`**        | `<= 12.00s` PASS   |
| 唯一性阶段 (`05c_uniqueness_done`) | `3,223 ms`（前序 `3,351 ms`）            | **`2,128 ms`**                                            | **`-1,095 ms`**（**-34.0%**） | PASS               |
| 生成耗时 (`emit`)                  | `4,463–4,498 ms`                         | **`3,359–3,390 ms`**                                      | **`-1.10s`**                  | PASS               |
| 峰值 RSS (`max_rss`)               | `507–515 MB`                             | **`531–534 MB`**（`ZXC_PROFILE=1` `537 MB`）              | `+20 MB`（DAG 拓扑分层常驻）  | `<= 1,200 MB` PASS |
| 二进制体积 (`bin`)                 | `12.39 MB`                               | **`12.43 MB`**                                            | `+0.04 MB`                    | `<= 13.00 MB` PASS |

- **Tier 1 全量验证**：
    - `smoke_stage1.py --timeout 30`：连续两轮冷跑均通过（`STAGE1_SMOKE=PASS`）。
    - `packages/compiler` `zig build test -Doptimize=ReleaseSmall -Dgenerated-partitions=4`：全绿通过（含新增 `consumption_test.zig` 兄弟字段测试）。
    - `packages/test` 分批验证（`-j4 -Doptimize=ReleaseSmall -Dgenerated-partitions=4`）：`test-type-validation`、`test-persistent-cache`、`test-semantic-cache`、`test-library-link`、`test-arena`、`test-verification`、`test-rx-runtime` 全绿通过。
- **治理与审计门禁**（登记必填项）：
    - `audit_wave.py --base HEAD --diagnosis-gate --check-serve`: `AUDIT=PASS POW=EXEMPT(diagnosis)`
    - 总 Zig 净增删行：`+419 / -49`（`PROD_ZIG NET=+370`，仅驱动宿主线程池与 `VisitBatch` 分发）| 单文件最大 Zig 净增：`+220`（`packages/genz/src/zx/uniqueness/program/visits.zig`）| `seed Zig 净变`：`+0`
    - `EFF_RX_ZX=+972`（`+1119/-147`，`new_files=10`，`unref=0`，`micro_wrap=0`）；`bad_mem=0`, `zig_imp=0`, `std_opaque=0`, `commit_fn=+0`, `cg_store=+0`, `op_switch=+0`, `entries=+0`, `diff_check=ok`, `extra_wt=0`, `serve_procs=0`, `zig_procs=0`
    - `check_repo_rules.py --files --base HEAD --check-serve`: `REPO_RULES=PASS`
