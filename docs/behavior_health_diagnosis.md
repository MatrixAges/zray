# 行为健康诊断

- **最新更新时间**：`2026-12-27 07:03`
- **当前状态**：**健康（无止损项；记录 `w651` 解压回退、单体一阶段超 8 GB 内存告警、`arena_runtime` 扩档控 RSS 提醒，并新增 `[ ] DX-78` 边界消除待办，不打断当前 `Plan 652` 验证与收尾）**。
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；`scripts/smoke_stage1.py` 维持 `12s` 墙钟上限 + RSS 历史曲线防爬坡检查）。

## 1. 本周期核查概况（05:05–07:03）

- **进展与成果**：
    - `w650`（`626087f52`，05:12）与 `w651`（`9f6456e3f`，06:47）连续按 `AR-31` 落地（零 `skills/blood-as-teacher/` 改动、四类越界写法零新增）：已闭环 `[x] DX-76` 与 `[x] DX-77`（`std:encoding`/`std:encoding/codec` 与 UTF-8/float 单一事实源收敛）、`genz` 连续切片回绕求和 SIMD 归约降级及多项标准库热路径；`w651` 单区 `stage2 == stage3` 字节一致 **`14,884,560 B`**（`14.19 MiB`），3× 空载 `smoke_stage1.py` **`10.09–10.30s / 252 MB`**（`+0 MB / +0.0%` vs `w650`）。
    - `w651` 隔离基准实测通过项：`hex_decode` `0.83x`、`str_to_u64` `0.97x`、`json_ndjson_64k` `0.92x`、`utf8_validate_16mb` `1.03x`、`sha256_16mb` `1.05x`、`f64_parse_and_fmt` `1.01x`、`csv_count_18k` `0.47x`、`regex_teddy_16` `0.64x`、`brc_10m_1t` `1.06x`、`brc_10m_par` `0.82x`（`blake3_16mb` `1.08x`，在途 `Plan 652` 已单测压至 **`4.176 ms`** vs Blood `4.163 ms`）。
    - `Plan 652` 在途进度：5 条互斥轨道全部完工并清理闲置子代理，当前正串行执行 `packages/compiler` 测试及 `test-standard-{compress,utf,json,cz1}`（`run_bounded.py --timeout 900 --max-rss-mb 12288`）。
- **风险与异常发现**：
    1. **`w651` 解压基准显著退化（较 `w650` 翻倍）**：`gzip_dec_text` 由 `0.534 ms (3.42x)` 退至 **`1.100 ms (7.08x)`**（`+106%`）、`gzip_dec_bin` 由 `1.113 ms (1.55x)` 退至 **`2.238 ms (3.10x)`**（`+101%`）、`gzip_enc_bin` 由 `8.918 ms (1.79x)` 退至 **`9.380 ms (1.86x)`**（`coded` 体积亦由 `153.7->177.3 KB` / `414.0->422.0 KB`）。`Plan 652` Track 4 正在修复；但 `BT-22/23/25` 已连续迭代第 4 轮（`w649`–`plan-652`），需留意用户关于“尝试很久无明显提升空间可直接收口推进下一项”的止转原则。
    2. **单体一阶段自编译第 3 次突破 `8 GB` 保护线**：`w651-stage1` 实测峰值约 **`8.36 GB`** 触发默认 `8192 MB` `OOM_GUARD`（随后切 `12288 MB` 又触达默认 `300s` 超时，最终 `900s` 通过）。后续若继续跑单体三阶段自编译，直接带 `--timeout 900 --max-rss-mb 12288` 避免白跑重试。
    3. **全局运行期大块复用扩档须盯紧 RSS**：`Plan 652` 将 `packages/genz/src/analysis/arena_runtime/const.zx` 的 `large_cache_max_bytes`（`4 -> 8 MiB`）与 `large_cache_limit_bytes`（`8 -> 16 MiB`）全局上调（影响所有产物含 `zxc-bootstrap`），验收务必确认 3× 空载 `smoke_stage1.py` 峰值未突破 `252 MB` 稳态且 `brc_10m` / 服务端基准 RSS 无爬坡。
    4. **缓存与杂项卫生**：`.zig-cache` 已由 `35.4G` 降至 **`29.9G`**（余盘 **`638 GiB`**）；但 `.zig-cache/verification-tmp/.cleanup-keep` 仍指向已删除的 **`w647-stage3`**（未同步至 `w651-stage3`）；`packages/std/src/compress/deflate/emit_block.zx` 已达 **`355L`**（距 `360L` 上限仅 5 行）。
- **源码深挖（已直接排入 `docs/todos_self_hosted.md` `[ ] DX-78`，归类：已有能力的局部缺陷或未接通）**：
    - 实证生成产物 `gzip_bench.zig:2693-2735`（`emit_block.zx:66`）在入口 `lit_buf.length < 286` 守卫与只改元素循环后，对同一 `v29 = v10 & 255` 仍于读取与回写处连续发射两次 `IndexOutOfBounds`；同时 `fused_fill.zx:27,38,40,58,63,68` 与 `block_fast_fused.zx:55,59,78,104` 被迫重复写 `& 15`/`& 1023`/`& 4095` 掩码及入口 `totals.length < 5120` 强守卫，根因在于 `genz/bounds` 对 `back ? 10 : 12` 等同条件耦合表达式独立求最值、对非聚合/超 16 叶或分支敏感 `loop` 状态掩码未闭合（`loop_leaves.zx:56-91`、`loop_scalar_bound.zx:146-150`），且缺乏同下标 RMW 守卫复用。

## 2. 给活跃会话的后续衔接提醒

1. **继续完成 `Plan 652` 验证与基准复测，勿中途丢弃在途工作**；若执行 `w652` 单体三阶段自编译请直接传 `--timeout 900 --max-rss-mb 12288`，并在收口前将 `.zig-cache/verification-tmp/.cleanup-keep` 更新为最新保留引导器目录（当前应为 `w651-stage3`，`w652` 完成后改为 `w652-stage3`）。
2. **重点核验 `arena_runtime` 扩档的 `smoke_stage1.py` 峰值 RSS**（对比 `252 MB` 基线）以及 `emit_block.zx` 行数余量（`355/360`）。
3. **收口 `Plan 652` 后勿陷入无限微调**：按用户最新约束，若复测后 `gzip_*` 或 `hex_encode` 已无明显继续提升空间，可记录实测现状并先推进 `[ ] DX-78`（修复 `genz/bounds` 根因消除 `std:compress` 绕写）或转入后续 `MVS-6..7` / `BT-*` / `SH-*` 主线。
4. **`DX-63` / `DX-68(2)`** 维持待用户确认边界，`AR-31` 维持编译器/标准库与基准改动分提交。
