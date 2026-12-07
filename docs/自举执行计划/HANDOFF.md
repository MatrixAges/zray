# Stage 2B P0 止损交接与后续冲刺计划（2026-12-06）

> 当前分支 `master`（基线 `d7fd6af15`）已保持干净（仅提交 `docs/` 目标与交接更新；未达标源码已导出已校验补丁后干净还原）。严禁调宽 `scripts/smoke_stage1.py` 默认红线（`<= 1200 MB RSS / <= 12s wall / <= 13 MB bin`）或使用 `--allow-perf-regression`。

## 1. 当前核心产物与可复现补丁（已通过 `git apply --check`）

- `.zig-cache/.cleanup-keep`（已保持原状，禁止提前删除）：
    - Line 1（`stage0`）：`.zig-cache/verification-tmp/wave163-stage2/bin/zxc-bootstrap`
    - Line 2（性能对照不可变基线，不可作 `stage0`）：`.zig-cache/verification-tmp/wave146-stage2/bin/zxc-bootstrap`（`9.27 MB`，`__text=7,913,940 B`、`__const=313,560 B`、`wall=7.92s–8.01s`、`infer 3,481ms`、`emit 3,629ms`、`write 280ms`、`ru_maxrss=0.93 GB` / `ps ~600–700 MB`）
- 本会话导出的两份干净补丁（均已通过 `git apply --check`，可直接基于 `HEAD` 复现）：
    1. `.zig-cache/verification-tmp/p0-stage2b-pilot3-verified-20261206.patch`（`753 KB`，`stage1 -> stage2` 可零报错自编译）：
        - 含 `.cap=0`/arena RSS 修复 + `Continuation` 6 变体 `TaggedUnion` + 3 路 Facade 收缩 + Steps A–D `*const` 传参借用；
        - Pilot 1：`packages/genz/src/ast/rows/value_expressions.d.zx` + `bind_address.zx` 左值直取免 `publishOperand`（`main` `(&operand_` `20,042 -> 14,718`）+ `clip_needed`；
        - Pilot 2：`compiler/src/rx/analysis/execution_facade/` 扁平化 42 路 `is_direct` `TaggedUnion` + `validate.zig` / `commit.zig` 切至 `executeCanonical`；
        - Pilot 3：`genz/src/analysis/facade/execution.rx` 扁平化 27 路直派（删除 5 个 `exec_group`/`exec_dispatch_*` 中间体）+ `genz/src/analysis/references/thread.zx` 按需生成 `callThread`（`main` 生成目录 `pub fn callThread` 从 `1,194` 降至 `92`）。
    2. `.zig-cache/verification-tmp/p0-stage2b-pilot4-wip-20261206.patch`（`770 KB`，= Pilot 3 全部改动 + Pilot 4 `genz/src/analysis/state/` 恢复 `>=6` 字段结构体重装箱）：
        - `frozen.zx` 恢复 `small_built = count < 6`（移除 `!has_list` 与 `pure_built` 绕过，删除 `pure_built.zx` 与孤儿 `has_list.zx`）；
        - `grown.zx` 移除 `from_boundaries`/`threaded` 强制拆箱，`row_storage.zx` + `select.rx` 移除 `carrier` 强制拆箱（保留行容器内小行拆箱，且已确认 `query.zx:60-72` / `storage.zx:44` / `list.zx:24-36` 同受 `selected[child]` 守卫一致）。

## 2. 本会话实测对比（`main.json`，`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）

| 阶段 / 切片                          | Binary     | `__text`       | `__const`     | `ru_maxrss`                  | `wall`        | `infer` / `emit` / `write`                     | 状态                          |
| ------------------------------------ | ---------- | -------------- | ------------- | ---------------------------- | ------------- | ---------------------------------------------- | ----------------------------- |
| 基线参考（`wave146-stage2`）         | `9.27 MB`  | `7,913,940 B`  | `313,560 B`   | `0.93 GB` (`ps ~600–700 MB`) | `7.92s–8.01s` | `3,481ms / 3,629ms / 280ms`                    | 历史标杆                      |
| WIP（`facades-borrow-wip` `stage2`） | `15.77 MB` | —              | —             | `995 MB`                     | `15.78s`      | `5,198ms / 8,354ms / 198ms`                    | RSS 过线                      |
| Pilot 1（`stage2`）                  | `15.28 MB` | `12,661,416 B` | `1,237,656 B` | `992 MB`                     | `16.02s`      | `5,289ms / 8,608ms / 204ms`                    | 可自编，超红线                |
| Pilot 2+3（`stage2`）                | `15.36 MB` | `12,773,476 B` | `1,211,608 B` | **`976 MB`**                 | `15.87s`      | `5,149ms / 8,578ms / **`188ms`**`              | `write` 优于基线              |
| Pilot 4（`stage1 -> stage2`）        | 待测       | 待测           | 待测          | 待测                         | 待测          | `stage1` 生成耗时 `6,333ms / 10,589ms / 827ms` | `stage2` Zig 编译报 2 处 7 错 |

- **Pilot 4 `stage2` 精确编译报错（已完全定位，只需修复手写 Zig 包装层 2 处）**：
    1. `packages/genz/src/zx/members.zig:71,80`：`target.state = result.state;`（`collections` 中 `State` 在 `>=6` 字段重新装箱后变为 `zx_type_*` vs `value_*`，需按装箱边界转换而非直接字段赋值）。
    2. `packages/genz/src/zx/value_call/locals.zig:61` → `packages/core/src/columns.zig:293,299`：`expected struct or union; found '[]const bool'` / `'[]const u32'`（`Locals` 重新装箱后原始 `[]const bool` / `[]const u32` 切片触发了 `columns.zig` 的 `List` 包装误匹配）。
- **另记观察项**：Pilot 2+3 相比 Pilot 1 `bin` 反而上升 `+0.08 MB`（`__text +112 KB`），恢复可编后应核查是 `generated_genz_exports.reference_thread`、42 路扁平 `execution_rx_facade` 还是 `validate/commit` `executeCanonical` 引起。

## 3. 下一会话直接执行的单一聚焦路线（先打穿红线过关，再冲 `~600 MB ru_maxrss` + 历史最优各阶段耗时）

1. **首选最小试点 Pilot 4A（先修复 `>=6` 字段重装箱链路并实测收益）**：
    - 执行 `git apply .zig-cache/verification-tmp/p0-stage2b-pilot4-wip-20261206.patch`；
    - 仅修复 `packages/genz/src/zx/members.zig:71,80` 与 `packages/genz/src/zx/value_call/locals.zig:61` 两处类型适配，直接编 `stage1 -> stage2` 并跑 `smoke_stage1.py`，立即观察 `small_built = count < 6` + `*const` 传参下 `bin`、`__const`、`emit` 与 `wall` 是否直接跌破 `<= 13.00 MB / <= 12.00s`（若无效或负收益，则回到 `p0-stage2b-pilot3-verified-20261206.patch` 分块排查）。
2. **若仍需压降 `bin` / `emit` / `wall`（Pilot 4B 备选正交切片）**：
    - 裁剪 `zxc_partition_0..3.o` 中 `~349 KB` 死 `_zxc_module_*_call` 导出（`compiler/src/backends/zig/partition/emission/{scan,support}.zx`、`output/assembly/public_files.zx`、`genz/src/analysis/references/imports.rx`）；
    - 去重无调用者的 `executeValue`（`public_a80ce9b5` 约 `145 KB`）；
    - 消除 `inline/{bind,bindings}.zx:23`（`borrows: [false]`）对内联 `unwrap_*` `TaggedUnion` 的 `(in).*` 复制与 `growth/delivery` 对静态 `null` 分支的 `var renewed_N = @as(?Payload, null); zxRenew(...)`。
3. **冲刺用户新要求：`ru_maxrss ~600 MB` + 各执行时间历史最优（`infer < 3.48s`、`emit < 3.63s`、`write <= 190ms`、`wall < 7.92s`）**：
    - `infer` 剖面定位（当前 `5.15s -> 目标 <3.48s`）与 `emit` 剖面定位（`8.58s -> 目标 <3.63s`）；
    - 压降 `ru_maxrss`（当前 `976 MB -> 目标 ~600 MB`）：在 `infer` 完成后及时收缩/释放不再用于 `emit` 的前端临时 arena，并约束 `emit` 并发分区 worker 的 scratch arena 峰值叠加。
4. **Stage 2B 关口收口**：仅在默认门禁 `smoke_stage1.py`（`<=1200MB / <=12s / <=13MB`）实测通过后，依次跑 `verify_tier1.py`、`audit_wave.py --base HEAD --diagnosis-gate --check-serve`、`check_repo_rules.py --files --base HEAD --check-serve` 与 1 次清缓存 Tier 2 三阶段自编译（`stage1 == stage2 == stage3` + 5 清单 + 3 次冷 `main.json`），刷新 `.zig-cache/.cleanup-keep` 第 1 行后再删 `wave163-stage2`、勾选 [todos_diagnosis.md](file:///Users/xwd/Documents/MatrixAges/zxc/docs/todos_diagnosis.md#L192) Stage 2B `[x]`、全量提交推送，再进入 Stage 2C。
