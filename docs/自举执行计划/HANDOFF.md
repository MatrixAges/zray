# 交接指引：Stage 2B P0 红线收官与 Phase B2（100x RSS / 耗时优化）接力

> 本波次已完成 Stage 2B Phase 2B-3 P0 红线恢复与 Tier 2 全量验收（`smoke_stage1.py` 三轮全绿 `10.37s–10.47s / 803–804 MB / 12.35 MB`，三阶段不动点 `stage2 == stage3` 零差异，`verify_tier1.py` 12 步与 `test-type-validation` 全绿），并刷新固定 `stage2` 引导器。下一接力会话应直接围绕 [perf_rss_100x_diagnosis.md](file:///Users/xwd/Documents/MatrixAges/zxc/docs/perf_rss_100x_diagnosis.md) 推进 **Phase B2** 与 **Phase C**（同时严守 [todos_diagnosis.md](file:///Users/xwd/Documents/MatrixAges/zxc/docs/todos_diagnosis.md) 先诊断/优化后删 Zig 原则）。

## 1. 当前固定产物（`.zig-cache/.cleanup-keep`）

- Line 1（当前 `stage0`）：`.zig-cache/verification-tmp/stage2b-p0-recovered-stage2/bin/zxc-bootstrap`
    - 体积：`12,947,296 B`（`12.35 MB`）
    - SHA-256（`stage2 == stage3` 不动点）：`c8da5be8a0285cb4e7d02c581d3044af7b93cbd043885c0ba4f13a761c3d1da6`
- Line 2（历史不可变参考基线，不可作 `stage0`）：`.zig-cache/verification-tmp/wave146-stage2/bin/zxc-bootstrap`（`9.27 MB`，`wall=7.92s–8.01s`）

## 2. 最新实测基线（`main.json`，`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）

| 指标                       | 上波基线 (`slice2a-stage2`) | 本波验证后 (`stage2b-p0-recovered`)    | `smoke_stage1.py` 红线   | 下一里程碑靶标                                               |
| -------------------------- | --------------------------- | -------------------------------------- | ------------------------ | ------------------------------------------------------------ |
| 二进制体积 (`bin`)         | `15.04 MB`                  | **`12.35 MB`**（`-3.18 MB` vs W163）   | `<= 13.00 MB` (**PASS**) | 维持 `<= 12.50 MB`                                           |
| 冷墙钟 (`wall`)            | `14.98s`                    | **`10.37s–10.47s`**（三轮冷跑 `-30%`） | `<= 12.00s` (**PASS**)   | **`< 7.92s`** → Phase C **`<= 150 ms`**（热 **`<= 15 ms`**） |
| 峰值 RSS (`max_rss`)       | `1,010 MB`                  | **`803–804 MB`**（`-205 MB`）          | `<= 1,200 MB` (**PASS**) | **`<= 600 MB`** → Phase B2 **`<= 150 MB`** → 诚实下限        |
| 生成 `.zig` (`main`)       | `153.37 MB` (`8,050` f)     | **`60.43 MB`** (`4,565` f，`-60.6%`)   | —                        | Phase B2/C 去重 + 二进制模块缓存                             |
| 热态 populated `main.json` | —                           | **`48 ms` / `28 MB`**                  | —                        | 扩展到细粒度单文件修改 `<= 15 ms`                            |

- **最新 `ZXC_PROFILE=1` 分阶段剖析（总耗时 `10.54s real`，峰值 `803 MB` RSS）**：
    - `02a_prefetch_done`: `+324 ms`, `max_rss=269 MB` (`parse_cache=178 MB`)
    - `03_infer_done`: `+3,093 ms`, `max_rss=535 MB`
    - `05c_uniqueness_done`: **`+4,588 ms`**, `max_rss` 跃升 `+199 MB`（`535 -> 734 MB`）
    - `06_types_done`: `+119 ms`, `max_rss` 跃升 **`+69 MB`**（`734 -> 803 MB`）
    - `06b_funcs_done` + `07_write_done` + `09_after_persist`: `+1,618 ms` (`max_rss=803 MB`)

## 3. 下一接力会话执行计划（Phase B2 聚焦轨道，严格先小切片试点实测再扩面）

1. **优先轨道 1：`Uniqueness.analyzeConcurrent` 加速与内存峰值压降（`05c_uniqueness_done`: `4,588 ms / +199 MB`）**
    - 用 `ZXC_PROFILE=1`（或最小函数级计时探针，清探针后提交）定位为何 `Uniqueness` 在冷跑消耗 `4.59s`、`max_rss` 骤增 `+199 MB`，甚至在热 memo 命中时也耗 `~2s`（重点核查 [driver.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/zx/uniqueness/program/driver.zig)、[visits.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/zx/uniqueness/program/visits.zig)、[trace.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/zx/uniqueness/trace.zig)、[ahead.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/zx/uniqueness/ahead.zig) 与 `S2-C3` 单趟 DAG 摘要/分离字段）。
    - 目标：将 `emit`（当前 `6.03s`）打穿历史 `< 3.63s` 标杆、推动冷 `wall < 7.92s`，并将 `Uniqueness` 峰值增量压低 `50%+`。
2. **优先轨道 2：`TypeBundle.extract` (`06_types_done`, `+69 MB`) 与 `parse_cache` (`02a_prefetch_done`, `269 MB`) 流式释放（打穿 `<= 600 MB -> <= 150 MB`）**
    - 检查 [types.zig](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/zx/types.zig) `TypeBundle.extract` 滞留 `Storage` 与双份复制 `owned` 切片；检查 `06_types_done` 前立即释放 `Uniqueness`/模块中间 AST 与 `ParseCache`（一趟 `main` 不需同时滞留全仓 9,413 模块语法树）及按页回收，先一举将冷态 `max_rss` 压破 `<= 600 MB`，再向单模块流式生成 `<= 150 MB` 逼近。
3. **常规波 Tier 1 收口纪律**：
    - 使用 `.zig-cache/verification-tmp/stage2b-p0-recovered-stage2/bin/zxc-bootstrap` 作 `-Dstage0`；仅 Tier 1 验证 + `smoke_stage1.py`（未改后端/生成器时无需跑清缓存 Tier 2）；`export ZXC_RESIDENT_GENERATOR=0` 与 `-Dgenerated-partitions=4`；完成后全量提交并运行 `relay_goal_session.py`。
