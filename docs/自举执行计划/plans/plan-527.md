# 里程碑验收计划（`plan-527.md`）：Tier 2 三阶段不动点晋升新 `stage0`（`w527-stage3`）

## 目标与基线

- **当前 `stage0`**：`.zig-cache/verification-tmp/w500-stage3/bin/zxc-bootstrap`（`12.20 MB`，`12,788,336 B`，SHA-256 `a48057c2c10cbfbeec18bb8977d5b62a8605b27365b2acc18b9ef7e82f2a10fd`）
- **基线提交**：`09e115bc7`（已包含 `CT-1..3`、`ST-1..12`、`pkgs`/`lint`/`zx/modules` 迁移与 `standard_source_catalog` 拆分瘦身，`bin=12.50 MB`）
- **目标**：完成 `w500-stage3 -> w527-stage1 -> w527-stage2 == w527-stage3` 逐字节三阶段不动点验证并晋升 `w527-stage3` 为新 `stage0`（`--diagnosis-gate`），解锁 `0x...`、`*.const.zx`、`std:json`、`std:compress` 等能力供后续自举迁移使用。**实测发现并同步修复 `genz` 缺陷**：首次 `stage1 -> stage2` 在 `execution/part_2/mod_kdwfxeni.zig`（源自 `backends/hardware/graph/scan.zx`）触发 `error: pointless discard of local constant`（`borrowed_field.zx` 无条件输出 `_ = evaluated;`；已验证改 `filter_trivial.zx` 会把更多借用字段送入同一缺陷，正确修法是在 `borrowed_field.zx` 中用结构化 `ExpressionsKind.AddressOf` 输出 `_ = (&evaluated);`，经 Zig 0.17.1 实测对已用常量/未用常量/临时右值全零报错、零运行开销）。
- **硬约束**：`ZXC_RESIDENT_GENERATOR=0`；全程 `run_bounded.py --timeout` 串行执行；严禁放宽 `smoke_stage1.py` 阈值（`<= 1200 MB / <= 12.00s / <= 13.00 MB`）或使用 `--allow-perf-regression`。

## 待办清单

- [x] **修复 `genz` `borrowed_field.zx` 结构化 `_ = (&evaluated);` 丢弃**：
    - 回退 `filter_trivial.zx` 与两处 `object_source.zx` 改动；
    - 在 `packages/genz/src/analysis/aggregate/execute/borrowed_field.zx` 追加 `ExpressionsKind.AddressOf` 节点并对 `evaluated_ref` 调用 `discard`，通过 `zxc format`/`lint`

- [x] **三阶段自编译与逐字节不动点**：
    - `w500-stage3 -> w527-stage1`（`13,103,680 B` / `12.50 MB`，SHA-256 `e619bdc13d076a85eb18b298c4906d19a9a35dc47fe4464e56b31836a7b068aa`）+ 稳态冒烟 `STAGE1_SMOKE=PASS wall=11.88s max_rss=417MB`
    - `w527-stage1 -> w527-stage2`（`13,057,904 B` / `12.45 MB`，SHA-256 `51e3ee27d7b9099913aac1fd5092e2705067bad93e49a2433f27dbdf215fd90b`）+ 冒烟 `STAGE1_SMOKE=PASS wall=10.29s max_rss=350MB`
    - `w527-stage2 -> w527-stage3`（`13,057,904 B` / `12.45 MB`，SHA-256 `51e3ee27d7b9099913aac1fd5092e2705067bad93e49a2433f27dbdf215fd90b`）
    - `STAGE2_EQ_STAGE3=PASS`（`cmp -s` 逐字节一致，`12.45 MB <= 13.00 MB`）
- [x] **以 `w527-stage3` 全量复验**：
    - `compiler`（`bootstrap-stage` + `test` `ReleaseSmall`）、`pkgs`（`ReleaseSmall`）、`cli`（`ReleaseSafe`）全绿
    - `--report-unreferenced --workspace --fail-on-findings`（`manifests=7 files=0 exports=0 reachable=13350/13361`）
    - `packages/test` 代表性回归（`test-package-index`、`test-configuration-formatting`、`test-rx-text`、`test-standard-cli`、`test-standard-json-app`、`test-standard-compress-app`、`test-standard-regex-app`、`test-genz-mem-lowering`）全部通过
- [x] **隔离 3 轮 `stage3` 冒烟基准与清理**：
    - 冷却 15s 后连续 3 轮：`10.12s / 349MB`（`infer=2849ms emit=6287ms write=351ms`）、`10.19s / 349MB`（`2855/6315/355ms`）、`10.20s / 349MB`（`2864/6294/366ms`），均 `STAGE1_SMOKE=PASS`（`bin=12.45MB`）
    - 删除中间产物 `w527-stage1` / `w527-stage2`，更新 `.zig-cache/.cleanup-keep` 登记 `w527-stage3`
- [x] **更新文档并提交推送**：
    - 更新 `plan-527.md`、新建 `wave-527.md`、刷新 `HANDOFF.md` 固定 `stage0` 指针
    - 通过 `REPO_RULES=PASS` 与 `audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-bin ...`，提交推送并交回规划下一批 `>= 3,000` 行自举迁移
