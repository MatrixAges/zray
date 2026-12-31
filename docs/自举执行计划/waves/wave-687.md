# Wave 687 — `[x] CM-3` + `[x] CM-1..4` + `[x] BT-30` `gh_archive_online_scan` 双语言同构基准与空载隔离 `BT-30` 全组验收收口

- **结论**：按 [plan-687.md](../plans/plan-687.md) 与 `AR-31`（纯基准与验收文档提交，零 `packages/` 混交、零官网改动）落地 `gh_archive_online_scan`（`137,019` 更新 / `32,508` 用户 / `3,599` 次全表在线扫描）Blood vs zray 双语言同构基准并锁定黄金校验和 `7598850805868259483`；空载隔离实测 `BT-30` 全组 8/8 项全面反超 Blood（`0.60x–0.81x`），圆满收口 `[x] CM-3`、`[x] CM-1..4` 与 `[x] BT-30`。
- **Metrics**：`BT-30(isolated idle, --assert-target): 8/8 PASS, failures=0, checksum_mismatches=0, golden_mismatches=0` | `gh_archive_online_scan: zray_fast=5.608ms (min 5.554ms, RSS 8.41MiB) vs Blood=8.699ms (min 7.222ms, RSS 9.86MiB) => 0.64x latency / 0.85x RSS, zray_safe=5.711ms, ck=7598850805868259483` | `map_u64_lookup=0.70x, map_insert_u64=0.80x, map_str_insert=0.60x (RSS 0.49x), map_count_words=0.74x, nested_map_vec_mut=0.81x, interner_100k=0.70x, forest_lru_64x64=0.66x`
- **核心改动**：
    - `skills/blood-as-teacher/blood_bench/{extra_rows_a,main}.blood` & `skills/blood-as-teacher/zray_bench/{dispatch_ext4.zx,rows/gen_gh_archive_stream.zx,rows/gh_archive_online_scan.zx}`：实现同算法、逐比特一致的 32,508 用户（50% `<=12B` 内联短键 + 50% `>12B` 长键）与 137,019 事件流在线扫描负载。
    - `skills/blood-as-teacher/scripts/run_bench.py`、`skills/blood-as-teacher/SKILL.md` & `docs/{blood_as_teacher,todos_self_hosted}.md`：注册 `BT-30` 分组与黄金校验和 `7598850805868259483`，沉淀空载实测表并勾选 `[x] CM-3`、`[x] CM-1..4`、`[x] BT-30`。
- **Diff 摘要**：遵循 `AR-31` 仅含 `skills/blood-as-teacher/` 与收口文档改动，无编译器源码混合；`CM-1..4` 专项全量完成，下一步推进 `SR-1..4`（外部资源 `owned ref` 零新语法局部自动回收与 RX `<Provider ref>` 短命资源）。
