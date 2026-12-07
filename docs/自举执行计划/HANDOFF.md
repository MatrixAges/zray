# Stage 2B P0 止损交接与下一波执行指引（2026-12-06）

> 当前分支 `master` 已恢复干净（仅提交 `docs/`、`AGENTS.md` 诊断/交接与用户目标记录；未达 `smoke_stage1.py` 默认红线的源码已导出已校验补丁并干净还原 `packages/`）。严禁调宽 [smoke_stage1.py](file:///Users/xwd/Documents/MatrixAges/zxc/scripts/smoke_stage1.py) 默认红线（`<= 1200 MB RSS / <= 12s wall / <= 13 MB bin`）或使用 `--allow-perf-regression`。
> 若本会话是按本 `HANDOFF.md` 新启动的接力 `/goal` 会话，请忽略 [behavior_health_diagnosis.md](file:///Users/xwd/Documents/MatrixAges/zxc/docs/behavior_health_diagnosis.md) 中针对旧会话 `6f131c3f-0a21-4f9e-8e4d-b4f8c604639f` 的一次性止损指令，直接按下方路线推进。

## 1. 保留产物与可复现补丁（已通过 `git apply --check`）

- `.zig-cache/.cleanup-keep`（保持原状，禁止提前删除）：
    - Line 1（`stage0`）：`.zig-cache/verification-tmp/wave163-stage2/bin/zxc-bootstrap`
    - Line 2（性能对照不可变基线，不可作 `stage0`）：`.zig-cache/verification-tmp/wave146-stage2/bin/zxc-bootstrap`（`9.27 MB`，`__text=7,913,940 B`、`__const=313,560 B`、`wall=7.92s–8.01s`、`infer 3,481ms`、`emit 3,629ms`、`write 280ms`）
- 本会话导出的**全套已通过 `stage2` 与 `test-type-validation` 验证**的累积补丁：
    - `.zig-cache/verification-tmp/p0-stage2b-slices-2b-a4-a3-b1-verified-20261206.patch`（`827 KB`，`git apply --check` 通过；对应 `stage2` 快照见 `.zig-cache/verification-tmp/slice-b1-stage2`）
    - 包含内容：`Slice 1 + Pilot 2A` + `Slice 2B`（`borrows` 别名消解）+ `Slice A4`（按需 `pub fn call`）+ `Slice A3`（叶子 `original/` + 根闭包 `signatures.zig` + 恢复 `part_*_abi.zig` 分片）+ `Slice B1`（`Scope.read` 局部 Arena、复用 worker scratch/TypeScratch、`expr_scratch` 有界回收、消除 `resident.request == null` 下的重复历史哈希与 `scratch_frame` 提前释放）。

## 2. 本会话实测对比（`main.json`，`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）

| 阶段 / 切片                  | Binary     | `wall`        | `infer` / `emit` / `write`       | `max_rss`      | `main` 生成目录                           | 验证状态        |
| ---------------------------- | ---------- | ------------- | -------------------------------- | -------------- | ----------------------------------------- | --------------- |
| 历史标杆（`wave146-stage2`） | `9.27 MB`  | `7.92s–8.01s` | `3,481 / 3,629 / 280 ms`         | `~952 MB`      | —                                         | 不可变参考      |
| 基线快照（`slice2a-stage2`） | `15.04 MB` | `14.98s`      | —                                | `1,010 MB`     | `153.37 MB` / `8,050` 文件                | 已归档          |
| `Slice 2B`（`stage2`）       | `15.06 MB` | `14.83s`      | `4,982 / 7,726 / 211 ms`         | `1,022 MB`     | `execution (in).* 4,604 -> 4,525`         | `type-val PASS` |
| `Slice A4`（`stage2`）       | `15.33 MB` | `14.54s`      | `4,992 / 7,534 / 178 ms`         | `1,021 MB`     | `103.76 MB`（`-49.61 MB`）                | `type-val PASS` |
| `Slice A3`（`stage2`）       | `15.33 MB` | `14.61s`      | `5,005 / 7,579 / 178 ms`         | `1,022 MB`     | **`60.06 MB`** / `4,566` 文件（`-60.8%`） | `type-val PASS` |
| **`Slice B1`（`stage2`）**   | `15.33 MB` | **`12.94s`**  | **`3,291` / `7,576` / `200 ms`** | **`1,005 MB`** | `original/ 0.12 MB`（`12` 文件）          | `type-val PASS` |

- **剩余红线缺口与根因定位**（见 [perf_rss_100x_diagnosis.md](file:///Users/xwd/Documents/MatrixAges/zxc/docs/perf_rss_100x_diagnosis.md)）：
    1. **`bin = 15.33 MB > 13.00 MB`（差 `2.33 MB`）**：4 个 `main` 分区 `.o` 合计 `__text = 6.14 MB`（`part_0..3`: `2.51 / 1.83 / 1.78 / 0.02 MB`），剩余 **`6.65 MB __text` + `780 KB __const`** 来自**未分区**的 `execution`（`56.26 MB`、`types.zig 3.69 MB`、`zxc_module_0fc318fb 454 KB`、`ab0c082b 325 KB`）及 [execution_model.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/facade/execution_model.zx) 巨型按值 Facade Union。
    2. **`wall = 12.94s > 12.00s`（差 `0.94s`）**：`infer` 已压到 **`3.29s`**（优于历史 `3.48s`），当前主要卡在 `emit`（`7.58s`）。

## 3. 下一会话直接执行的单一聚焦路线（先打穿红线并完成 Stage 2B，再冲 Phase B2/C）

1. **先恢复已验证基线补丁或单独试点 `Slice A2`**：
    - 可直接执行 `git apply .zig-cache/verification-tmp/p0-stage2b-slices-2b-a4-a3-b1-verified-20261206.patch`（并以 `.zig-cache/verification-tmp/slice-b1-stage2` 作为 `-Dstage0` 起点，避免重跑 3 次 `A4/A3/B1` 自举）；或先在干净 `master` 上单独小切片验证 `Slice A2` 后合入。
2. **首要聚焦试点：`Slice A2`（击穿 `bin <= 13.00 MB` 与 `wall <= 12.00s`）**：
    - 核查并拆分 [execution_model.zx](file:///Users/xwd/Documents/MatrixAges/zxc/packages/genz/src/analysis/facade/execution_model.zx) 中 4 个巨型按值变体（`LowerLoop`、`LowerParallel`、`ExecuteTransform`、`ExecuteStatementTraversal`）及 `execution` 未分区超级模块体积，消解 `1.14 MB __const` 与 `execution` 冗余代码生成（注意严守 `audit_wave.py` `entries.zig` `.path =` 净增 `<= 0` 门禁）。
    - 同步对 `emit`（`7.58s`）做轻量热点剖面定位（如 `Batch.generate` / `createJobs` 热路径与 `execution_genz_facade` 分发开销），争取一举压至 `wall <= 12.00s`、`bin <= 13.00 MB`。
3. **Stage 2B 关口收口（仅当默认 `smoke_stage1.py` 实测 `PASS` 后）**：
    - 依次通过 `test-type-validation`、`scripts/verify_tier1.py`、`audit_wave.py --base HEAD --diagnosis-gate --check-serve` 与 `scripts/check_repo_rules.py --files --base HEAD --check-serve`；
    - 运行 **1 次** Tier 2 清缓存三阶段自编译等价闭环（`stage1 == stage2 == stage3` + 5 清单 + 3 次冷/热 `main.json`）及回归测试，刷新 `.zig-cache/.cleanup-keep` 第 1 行后删除旧 `wave163-stage2` 与旧 `verification-tmp` 快照，勾选 [todos_diagnosis.md](file:///Users/xwd/Documents/MatrixAges/zxc/docs/todos_diagnosis.md#L192) Phase 2B-3 `[x]`，全量提交推送。
4. **后续 100x 路线**：转入 [perf_rss_100x_diagnosis.md](file:///Users/xwd/Documents/MatrixAges/zxc/docs/perf_rss_100x_diagnosis.md) **Phase B2（单模块流式生成 + `types.zig` / 跨库 `469` 重复模块压缩）** 与 **Phase C（内容寻址细粒度缓存 `<= 15ms` 增量 + Honest Floor 实测证明）**。
