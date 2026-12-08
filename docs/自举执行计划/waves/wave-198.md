# Wave 198：Stage 4D / S4-D4 终验收收口（泛型 `<...>` 排版修复、Map/Set 编译器狗食与 Tier 2 三阶段不动点晋升）

> 基线：`39445eda8`（Wave 197 / `Stage 4D` / `S4-D4` Part 1）· 新晋 `stage0`：**`.zig-cache/verification-tmp/w198-stage2/bin/zxc-bootstrap`**（干净三阶段逐比特不动点、`12.00 MB`、SHA-256 `7817b7e152f9826c0ecd31e4c27bd99cb5ea0585fccad6dc86363b406247aa70`）· **`docs/todos_diagnosis.md` 全仓 100% `[x]` 收口，下一波正式切换主线至 `docs/todos_self_hosted.md`** · 零新增四类越界、零 `RawCode`、零 `@ptrCast`、零 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker。

## 1. 本波核心改动

1. **修复 `zxc fmt` 泛型角括号内逗号换行缺陷（`packages/lint` + `packages/test`）**：
    - 新增 [generic_angle.zx](../../../packages/lint/src/layout/generic_angle.zx)，以零前间距 `token.gap == 0`、前置分隔符/关键字排除、内部运算符边界与闭合后 token 预判识别配对泛型 `<...>`（涵盖 `Map<string, u64>`、`Map<string, u64?>`、`Map<string, Set<u64>>`，且不误伤 `a < b && c > d` 比较表达式）；
    - 更新 [scan.zx](../../../packages/lint/src/layout/scan.zx) 将配对泛型 `<`/`>` 纳入分隔符 `stack` 跟踪（逗号归属于 `<` 而非外层 wrapped `{`，同时免于 `previous_operator` 重置），并在 [breaks.zx](../../../packages/lint/src/layout/breaks.zx) 中清除配对泛型 `<`/`>` 的 `previous_priority`；
    - 在 [s4b1_map_set_test.zig](../../../packages/test/tests/collections/s4b1_map_set_test.zig) Test 10 中将 `helper_zx` 的 `Map<string, u64>` 恢复为单行写法。
2. **编译器自举源码 `Set<string>` 与 `Map<string, u64>` 狗食（`packages/compiler`）**：
    - 先以 [select.zx](../../../packages/compiler/src/backends/zig/regular_calls/select.zx) 完成单文件 `Set<string>` 试点（替换 `bytes`/`pathIndex`/`probe`/`flags` 平行哈希探查），构建 `w198-pilot-stage1` 并实测 `smoke_stage1.py`（`6.05s / 240 MB / 12.00 MB`、`STAGE1_SMOKE=PASS`）后扩面；
    - 在 [collect.zx](../../../packages/compiler/src/backends/zig/function_files/collect.zx)、[prepare.zx](../../../packages/compiler/src/backends/facade/unit_meta/prepare.zx) 与 [commit.zx](../../../packages/compiler/src/backends/zig/function_sources/updates/commit.zx) 以 `Map<string, u64>` 替换 `capacityFor` + `buckets` + 手工线性探测循环（移除冗余 `bytes`/`capacityFor`/`max_u64` 导入），保持原语义与 `in.unit_count == 0` / `in.values[id]` 边界守卫不变。
3. **关闭诊断总表（`docs/todos_diagnosis.md`）**：
    - 勾选 `S4-D4`、`Stage 4D` 与总览表 `4D` 行为 `[x]`，使 `docs/todos_diagnosis.md` 全量完结。

## 2. Tier 2 端到端冷态三阶段自编译与实测验证

1. **Tier 2 清缓存三阶段自编译与逐比特不动点（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`）**：
    - `w198-stage1`（由 `w197-stage2` 构建）：`smoke_stage1.py` **`wall=6.74s max_rss=243MB bin=12.00MB STAGE1_SMOKE=PASS`**；
    - 清缓存 `w198-stage2`（由 `w198-stage1` 构建，`--cache-dir w198-s2-cache`）：全冷 `zray -> bin` **`72.21s real`（`202.35s user`、`max_rss=1047740416` bytes / `~999.2 MB`）**，`smoke_stage1.py` **`wall=5.93s max_rss=242MB bin=12.00MB`**；
    - 清缓存 `w198-stage3`（由 `w198-stage2` 构建，`--cache-dir w198-s3-cache`）：全冷 `zray -> bin` **`72.26s real`（`202.99s user`、`max_rss=1052360704` bytes / `~1003.6 MB`）**；
    - **逐比特 SHA-256 核验**：`w198-stage2 == w198-stage3` = `7817b7e152f9826c0ecd31e4c27bd99cb5ea0585fccad6dc86363b406247aa70`（**`SHA_MATCH=PASS`**）；
    - **4/4 清单逐字节对照**（`main.json`、`execution.json`、`io.json`、`host.json`）：全部 **`0_DIFF`**；
    - **3 轮冷 `smoke_stage1.py`（对 `w198-stage2`）**：**`5.57s / 240 MB`**、**`5.57s / 242 MB`**、**`5.59s / 236 MB`**（均 `12.00 MB`，`STAGE1_SMOKE=PASS`）；
    - 已晋升保留 `.zig-cache/verification-tmp/w198-stage2` 并清理 `w198-stage1`/`w198-stage3`/缓存目录与旧 `w197-stage2`。
2. **Tier 2 全量回归矩阵（全部使用 `w198-stage2`）**：
    - `packages/compiler`：`zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=4 test` **`28/28 steps; 380/380 tests passed`**（`test 39/39`、`zx-frontend-tests 320/320`、`zx-integration-tests 21/21`）与 `zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=0 test-rx` **`21/21 steps; 39/39 tests passed`**；
    - `packages/cli`：`zig build -Doptimize=ReleaseSmall -Dgenerated-partitions=4` **`69/69 steps`**、`zig build ... test` **`99/99 steps; 35/35 tests passed`**（`31 + 4`）；新 `./packages/cli/zig-out/bin/zxc` 对全部 7 个改动 `.zx` 文件执行 `fmt --write` / `fmt --check` / `lint` / `lint --warn-loop-copy` 零告警通过，另行 `Map<string, u64>` / `Map<string, u64?>` / `Map<string, Set<u64>>` + `if (in.a < in.b && in.c > in.d)` 格式化往返验证 **`FMT_ROUNDTRIP=PASS`**；
    - `packages/test`（`ReleaseSmall`, `-Dgenerated-partitions=4`）：`zig ast-check s4b1_map_set_test.zig` + 7 套目标（`test-map-set` `10/10`、`test-slice-views` `3+3`、`test-loop-string-copy` `4/4`、`test-standard-json` `1+1+4`、`test-tagged-union` `4+4+13+6`、`test-contracts`、`test-types-sharding`）合计 **`69/69 steps succeeded; 53/53 tests passed`**。
3. **合规门禁**：
    - `git diff --check`、零 `[PROBE]` 残留、`audit_wave.py --base HEAD --diagnosis-gate --check-serve`（`AUDIT=PASS`）、`check_repo_rules.py --files --base HEAD --check-serve`（`REPO_RULES=PASS`）。
