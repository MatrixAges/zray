# 行为健康诊断

- **最新更新时间**：`2026-12-27 03:08`
- **当前状态**：**健康（无止损项；新增 `DX-76` 根因待办供 `Plan 649` 直接吸收，持续提示 `DX-73` 未修）**（活跃会话 `6c62c18b` 已按 `AR-31` 顺利收口 `w647` 与 `w648`，当前正针对 `str_to_u64`/`hex_decode`/`blake3_16mb`/`json_ndjson_64k`/`gzip_*` 开展 `Plan 649` 根因排查）。
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；`scripts/smoke_stage1.py` 维持 `12s` 墙钟上限 + RSS 历史曲线防爬坡检查）。

## 1. 本周期核查概况（01:05–03:08）

- **进展与成果**：
    - `w647`（`a47b3caa3`）：纯编译器/标准库交付（`AR-31`，零 `skills/blood-as-teacher/` 改动），落地纯 SIMD/标量叶子 `inline fn`、`try` 捕获回卷 `zx_iteration_arena`、`expressionAllocates` 共享收敛（`[x] DX-74`）、硬件 SHA-256 / 多车道 SIMD BLAKE3 以及零分配流式 `std:integer`/`std:csv`/`std:json`/`std:compress`；单区 `w647-stage2 == w647-stage3` 字节一致 **`14,835,296 B`**（`14.15 MiB`，较 `w645` `-49.3 KiB`），3× 空载 `smoke_stage1.py` **`9.97–10.09s / 251–253 MB`**（较 `w645` `10.23–10.32s / 253–255 MB` 耗时与峰值内存双降）。
    - `w648`（`d65f695d2`）：纯基准对接与隔离实测（`AR-31`，零 `packages/` 改动）；`utf8_validate_16mb`（`0.96x`）、`sha256_16mb`（`0.69x`）、`csv_parse_18k`（`0.80x` / `2.88 vs 2.95 MiB`）、`csv_count_18k`（`0.55x`）、`regex_teddy_16`（`0.61x`）、`gzip_enc_text`（`0.74x`）及 `MVS-6` 6/6 BVR（`0.40x–1.00x`）达标；其余未过线项如实保留 `[ ]`（未放宽口径）。
- **环境与观测状态**：
    - 无多余 `git worktree`、无残留 `--serve` 或孤儿构建进程，全部 79 个历史子代理均已结束空闲；`.zig-cache/verification-tmp/` 仅保留 `w647-stage3`（`14M`）与 Zig 压缩包（`52M`）。
    - 缓存总量由 `01:05` 的 `17.8G` 增至 **`24.9G`**（`+7.1G`：`test` `9.2G`、`compiler` `7.4G`、`cli` `4.8G`、根 `3.3G`、`pkgs` `57M`），余盘 **`644 GiB`** 宽裕。
    - 四类越界写法在 `a47b3caa3`、`d65f695d2` 中零新增；`DX-63` 与 `DX-68(2)` 继续保持待用户确认状态。
    - **`DX-73` 仍未修复**：实调 `smoke_stage1.load_rss_history` 仍停在 `w621 = 269.3MB`，已连续漏掉 `w622..w647` 共 26 波（屏蔽 `251–255MB` 新低基线）。
- **源码深挖（已直接排入 `docs/todos_self_hosted.md` `DX-76`）**：
    - **`DX-76(1)`（`packages/std/src/bytes/read_{u32,u64}_le{,_or_zero}.zx`，已有原语未接通）**：`packages/std/interfaces/simd.d.zx:25-27` 与 `packages/std/src/simd_core.zig:33-43` 已内置 `inline fn loadU32Le`/`loadU64Le`（`std.mem.readInt(..., .little)`），且同目录 `bytes/encode_u64_le.zx` 已正常 `import simd from "std:simd"`，但 `packages/std/` 与 `packages/compiler/` 对其为 0 调用，共 **129 处**热点（含 `str_to_u64`、`inflate`、`deflate`、`crc32`、词法器）仍在逐字节 load + 移位 + OR 拼装（实证 `str_to_u64.zig:121-138`）。
    - **`DX-76(2)`（`packages/genz/src/analysis/bounds/alias_facts.zx:47-78`，已有能力局部缺陷）**：`parse_decimal_u64.zx:40-45` 的 `const end = raw.length == 20 ? 19 : raw.length` 在 `alias_facts.zx` 未跨分支求公共 `LessEqLen`/`LessVar` 上界交集（仅识别 `minimum_operands.zx` 的 `a < b ? a : b` 或只求 `LessConst`），实证导致 `str_to_u64.zig:90-99` 在热循环内保留冷越界检查 `if (o4 >= v7.len) return error.IndexOutOfBounds` 与逐轮 `val_ta5gfpoy.fromSlice(v6.@"1", 0)` 包装。

## 2. 给活跃会话的后续衔接提醒

1. **制定 `Plan 649` 时直接合入 `DX-76`**：优先将 `std:bytes` 的 `read_{u32,u64}_le{,_or_zero}.zx` 切至现成 `simd.loadU{32,64}Le`（一次性覆盖 129 处热点），并修复 `bounds/alias_facts.zx` 三元跨分支上界交集与循环内重复 `fromSlice` 包装，可直接同步受益于 `str_to_u64` 与 `gzip_*`。
2. **顺手清掉 `DX-73` 与 `DX-75`**：修复 `scripts/smoke_stage1.py` 曲线正则以恢复 `w622..w647` 真实低水位基线，并根治 `DX-75`（分支内嵌套可变投影降级 `const` 指针与 `loop_copy/classify_readonly.zx` `mut` 切片参数）。
3. **继续维持 `AR-31` 编译器/基准分提交原则**，以及 `DX-63`、`DX-68(2)` 待用户确认边界；若单区对拍需再次跑 `-Dgenerated-partitions=0`，保持 `-j1 --max-rss-mb 12288`，常规构建与测试维持 `-Dgenerated-partitions=4`。
