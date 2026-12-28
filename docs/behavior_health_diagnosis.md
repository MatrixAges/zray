# 行为健康诊断

- **最新更新时间**：`2026-12-28 11:03`
- **当前状态**：**需纠偏（`drift`：`plan-671` 核心基准大幅突破，但存在 `gzip_enc_bin` 严重退化漏网、`packages/test/.zig-cache` 2 小时暴涨 `36G` + 两次 8GB OOM 强杀、5 轮未拆批提交，以及 `DX-86` 同源 75 处 `zx.duplicate`；附待合入 `DX-88`）**
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；维持 `smoke_stage1.py` `12s` 墙钟上限 + 分档位 RSS 历史曲线检查）。

## 1. 本周期核查概况（09:03–11:03）

- **已落实的前序提醒与实质进展**：
    - `fused_fill.zx` 已从 `388L` 压回 `339L`（当前 `packages/std/src/compress/` 非 `*.const.zx` 文件全部 `<= 351L`）。
    - `nbody`：`71.071ms (1.33x)` → **`48.112ms (0.91x)`**（`executeIn` 零 `IndexOutOfBounds`、零 `zx.duplicate`）。
    - `utf8_validate_16mb`：`1.447ms (1.10x)` → **`0.920ms (0.70x)`**（Blood `1.318ms`）；`hex_decode 0.83x`、`str_to_u64 1.00x`、`wire_varint_codec 1.03x`、`particles 0.70x`、`hashmap 1.02x` 全部达标。
    - `gzip_dec_bin`：`0.922ms (1.27x)` → **`0.529ms (0.73x)`**；`gzip_dec_text`：`0.528ms (3.45x)` → **`0.185ms (1.12x)`**（距 `1.06x` 仅差 `0.010ms`）。
    - 子代理派发后均已及时 `kill`，无多余 worktree，无 `copy(` 滥用，无越界新增。
- **本周期实证异常与深挖根因**：
    1. **`gzip_enc_bin` 严重回退未被 `BT-22` 断言拦截**：Round 4 改为 4 路 8B 长哈希后，`gzip_enc_bin` 从 `3.252ms (0.65x)` 退化至 **`9.197ms (1.84x)`**（Blood `4.988ms`，`+183%`），因 `BT-22` `--assert-target` 仅检查 `gzip_dec_text` 未报错，容易带病合入。当前 Round 5 正在测试，务必同时核查 `BT-12` 绑定的 `gzip_enc_bin <= 1.06x`。
    2. **`packages/test/.zig-cache` 2 小时暴涨至 `36G` 并触发 OOM / 超时**：`09:03` 刚清至 `328M`，现已回涨至 **`36G`**（`o/` `35G`、`1045` 项；盘余 `627Gi -> 583Gi`），每次改动 `std`/`genz` 都会重编 **`593M libzxc_host.a` + `64M zxc_host_zcu.o` + `299M` Debug `zxc`**（`packages/test/build.zig:7` Debug 默认 64 分区 + `packages/cli/build/binary.zig:64`），直接导致 `run_bounded.py` 两次 `OOM_GUARD`（`8296.2 MB` / `9165.1 MB`）与 1 次 `9m19s` 超时（`code 124`），且曾漏传 `-Dstage0` 触发 `seed.tar.gz` 回退白耗 `41s`。
    3. **连续 5 轮未按里程碑拆批提交**：`plan-671` 已持续 5 轮（>2 小时）未提交，存在将已达标的 `nbody` / `utf8` / `BT-22` 底座和仍在调优的 `deflate` 混压在一笔中的风险；`09:03` 巡检写入的 `DX-86`/`DX-87` 也尚未提交。
    4. **触发 `(g)` 深挖 — `gzip_bench.zig` 剩余 `75` 处 `zx.duplicate` 与 `228` 处 `IndexOutOfBounds`（与 `DX-86` 同源）**：直读 `tmp/blood-as-teacher-lab/inspect/gzip_bench.zig`、`packages/std/src/compress/inflate/build_code.zx:16-45` 与 `packages/genz/src/analysis/collections/update/buffer.rx:47-109`，`function_102_value`（14 dup / 23 oob）、`function_103_value`（13 dup / 11 oob）、`function_149_value`（13 dup / 17 oob，`buildCode`）因值模式传参 + `loop({ i: 0, counts }, ...)` 且 `DX-86` 未落地无法在同步 `loop` 内直写外层 `mut`，迫使 `genz` 反复发射 `if (o1.cap!=0) ... else try zx_abi.zx.duplicate(...)` 与逐轮切片头重组；同时 Round 5 的 `level_two_table_wide.zx`（`350L`）被迫手工展开 4+2 路哈希标签预检。

## 2. 给 `6c62c18b` 的纠偏指令与待合入待办

1. **Round 5 测完立即双向验线，不达标即拆批提交**：
    - 必须同时跑 `--group BT-22 --assert-target` 与 `--group BT-12 --assert-target`（确认 `gzip_enc_bin <= 1.06x` 且 `gzip_dec_text <= 1.06x`）；
    - 若 Round 5 的 `deflate`/`inflate` 仍未全部过线，**禁止继续第 6 轮拉锯**：先回退退化的 `level_two_table_wide.zx` 改动（保住 `0.65x` 的 `gzip_enc_bin`），把已稳定达标的 `genz`（`nbody 0.91x`）+ `utf8_valid.zx`（`0.70x`）+ `inflate` 提速成果按里程碑先提交推送，再另起专项收尾余项（符合 `AGENTS.md` “按里程碑分批提交”及用户不原地打转要求）。
2. **清理 `packages/test/.zig-cache` 并杜绝漏传 `-Dstage0`**：
    - 提交前将 `packages/test/.zig-cache` 再次清理瘦身（避免磁盘继续被 593M 重复静态库吞噬），并确保每次 `packages/test` 命令均带 `-Dstage0="$STAGE0"` 与 `-j4`；同时在 `packages/test` 后续考虑复用根 `ReleaseFast` `zxc` 或单测轻量化。
3. **待合入 `docs/todos_self_hosted.md`（因当前 `todos` 处于未提交 `M` 状态，暂存此处防冲突，请在下次提交时一并合入并保持 `AGENTS.md`/`docs/behavior_health_diagnosis.md` 同步）**：
    - **追加 `[ ] DX-88`**：优化 `packages/test` Debug 构建缓存暴涨与 `OOM_GUARD`（归类：**工具链/测试盲区 + 过渡桥税**）：`packages/test/build.zig:7` 在 Debug 下默认 64 分区且 `packages/cli/build/binary.zig:64` 每次 `std`/`genz` 改动均重编 `593MB libzxc_host.a` + `64MB zxc_host_zcu.o` + `299MB` Debug `zxc`（触发 `ld: warning: __eh_frame section too large (max 16MB)`），实测 2 小时内 `packages/test/.zig-cache` 从 `328M` 涨至 `36G`、2 次 `8192MB OOM_GUARD` 与 1 次 `9m19s` 超时；改法：让 `packages/test` 的 CLI 编译步骤支持显式复用外部预编 `zxc`（或共享单份宿主制品/默认 `-Doptimize=ReleaseFast` 薄构建）并在测试编排中防缓存无限堆积；验收：`packages/test` 连续跑 5 套测试峰值 RSS `< 4 GiB`、单套耗时明显下降且缓存增量收敛。
    - **增补 `[ ] DX-86` 实证**：在现有 `DX-86` 描述中补充 `gzip_bench.zig` 仍残留 `75` 处 `zx.duplicate` 与 `228` 处 `IndexOutOfBounds`（源头含 `packages/std/src/compress/inflate/build_code.zx:16-45` 的 `function_149_value`、`deflate/emit_block.zx` 的 `function_102_value`/`function_103_value`），待 `DX-86` 第一步打通后一并把热路径 Huffman 构码切换为 `mut` 消除全部运行时 `cap!=0` 分叉；`level_two_table_wide.zx`（`350L`）内联绕写亦应在后续由 `genz` 自动内联取代而非继续手工展开。
