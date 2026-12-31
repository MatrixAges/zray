# Wave 676 — `JU-3` 与 `BT-14` 晋升及空闲隔离性能基准收口

- **结论**：完成 `f7ae41516` 之后的单分区 `ReleaseSmall` 三阶段自编译不动点晋升（`w676-stage3`）与根工具链重建，并在完全空闲隔离下实测 `BT-14` 全组 7/7、`json_ndjson_64k`（`0.58x` Blood）与 16,384 条 GH Archive `Event[]`（`0.84x` Blood）全部达标且校验和位精确一致，正式收口 `[x] JU-3` 与 `[x] BT-14`。
- **Metrics**：`w676-stage2==w676-stage3=15,968,128 B (15.23 MiB, -Doptimize=ReleaseSmall -Dgenerated-partitions=0, SHA-256 89f54aff9e6c05b551733ebba5bdd70ad6d001f68ba4e07ec8eb4733356d5a53)` | `smoke_stage1(3x)=10.95s/264MB, 10.92s/261MB, 10.94s/266MB (ast_check=PASS, STAGE1_SMOKE=PASS)` | `BT-14 --assert-target=7/7 PASS (failures=0, 0 mismatches): u64_to_str 0.62x, str_push 1.00x, str_join 0.98x, vec_sort_str 0.78x, map_str_insert 0.62x (RSS 10.80 vs 22.77 MiB), nested_map_vec_mut 1.05x, f64_parse_and_fmt 1.02x` | `wasm_kernels: json_ndjson_64k 3.246 vs 5.582 ms (0.58x Blood, 7.94 vs 8.00 MiB, ck=1914450096090144537), json_gharchive_events 3.531 vs 4.199 ms (0.84x Blood, 11.88 vs 12.84 MiB, ck=2266203148629437524)`
- **核心改动**：
    - `skills/blood-as-teacher/subsystems/zray_sub/rows/json_ndjson_bench.zx`：`parseLineStream` 迁至强类型 `json.tryDecode`（`Rec`），校验和保持 `1914450096090144537`，耗时压至 Blood 的 `0.58x`。
    - `skills/blood-as-teacher/subsystems/{blood_sub/{main,wasm_rows}.blood,zray_sub/{dispatch_more,rows/index,rows/json_gharchive_bench}.zx}` 与 `scripts/run_subsystems.py`：新增 16,384 条 GH Archive `Event[]`（`8.18 MiB`）同台基准 `json_gharchive_events`，实现 `0.84x` Blood 耗时、`11.88 vs 12.84 MiB` 峰值内存及位精确校验和 `2266203148629437524`。
    - `docs/{todos_self_hosted.md,自举执行计划/{HANDOFF.md,plans/plan-675.md,waves/wave-676.md}}`：更新 `stage0` 基线至 `w676-stage3` 并勾选 `[x] JU-3` 与 `[x] BT-14`。
- **Diff 摘要**：遵循 `AR-31` 仅含基准与收口文档改动，无编译器/语言源码混合，准备推进 `JU-4`。
