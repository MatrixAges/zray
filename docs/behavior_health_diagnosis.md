# 行为健康诊断

- **最新更新时间**：`2026-12-28 15:03`
- **当前状态**：**健康（含在途提醒：`plan-674` 轨 C 有 6 个新建 `.zx` 超 360 行上限且重复 `@runtime_ast/mut`，已排入 `DX-89`，请在轨 C 结束后集成前收口）**
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`；维持 `smoke_stage1.py` `12s` 墙钟上限 + 分档位 RSS 历史曲线检查）。

## 1. 本周期核查概况（13:03–15:03）

- **主线进展与前序问题清零**：
    - `w672`（`0563a8db2`）已落地 `DX-88`（`-Dzxc` 预编复用、测试默认 `.safe`）并全过 `BT-22`（`3/3`）、`BT-12`（`9/9`）与 `compress_gzip`（`4/4`，`gzip_enc_bin 0.79x`、`gzip_dec_text 0.92x`）。
    - `w673`（`8b10db8c3`）已完成 `JU-2`：`BT-14` `7/7` 全过（`u64_to_str 0.61x`、`str_push 0.98x`、`str_join 0.98x`、`vec_sort_str 0.78x`、`map_str_insert 0.64x / 0.47x RSS`），`smoke_stage1` 单分区 `ReleaseSmall` **`10.42s / 257MB / 14.62MB`**（同口径 `254->255->256->256->255->257MB`，`STAGE1_SMOKE=PASS`）。
    - `plan-674`（`JU-1`）已按 3 轨严格互斥并发启动（均 `Gemini Hydrogen (High)` + `inherit`），轨 B 与轨 A 完成后均已即时清理，轨 C（`81f57374`）仍在活跃编辑；零多余 worktree，零残留进程，四类越界零新增。
- **触发 `(g)` 深挖与在途风险提醒**：
    1. **轨 C 新建 `packages/genz/src/analysis/json_codec/` 有 6 个 `.zx` 突破 `360L` 红线**：`leaf/string_scan.zx`（`607L`）、`codec/decode_struct_layer2.zx`（`527L`）、`leaf/enc_buf_write.zx`（`476L`）、`leaf/ws.zx`（`469L`）、`leaf/string_escape.zx`（`442L`）、`leaf/skip_number.zx`（`410L`）。
    2. **重复实现 `@runtime_ast/mut` + 缺少紧凑 AST 组合原语（已排入 `DX-89`）**：`json_codec/ast/{control,funcs,types}.zx` 绕开既有 `packages/genz/src/analysis/runtime_ast/mut/index.zx`（15 项导出，已被 `mem_runtime`/`map_runtime` 复用）平行重写同名助手，且 `ast/emit/` 缺乏位运算/SWAR/控制流组合助手，把 10 行位掩码逻辑膨胀成 60+ 行调用。
    3. **在途局部语法/顺序错误**：`json_codec/ast/control.zx:19-22`（`- add` 疑误写）与 `json_codec/codec/decode_struct_layer2.zx:57`（`n_fields` 在 `:76` 声明前被引用）。
    4. **缓存温和回涨与存量告警**：`packages/test/.zig-cache` 已从 `w672` 收尾时的 `1.9G` 回涨至 **`7.8G`**（各次构建均已传 `-Dzxc`，磁盘仍余 `621Gi`，远低于此前 `47G`，但需留意持续累积）；存量 `packages/std/src/sys/crypto_blake3_core.zig:541` 存在内联 `test` 块触发 `check_repo_rules.py --files` 告警。

## 2. 给 `6c62c18b` 的整合期提醒

1. **轨 C 返回后、进入 `JU-1` 验收提交前**：
    - 拆分上述 6 个超 `360L` 文件至 `<= 360L`，并核查修正 `ast/control.zx:19-22` 与 `decode_struct_layer2.zx:57`；
    - 优先将 `json_codec/ast/` 重复的 `stmtPos`/`addFn`/`addConst`/`callId`/`objectValues`/`stdPath`/`errorUnion` 等切换复用 `@runtime_ast/mut`（已将完整根因与共享组合原语扩展项写入 `docs/todos_self_hosted.md` `DX-89`，勿再复制新助手；若本次先合入 `JU-1` 也可在 `DX-89` 独立收口，但 `<= 360L` 须在提交前满足）。
2. **顺带保持卫生**：`packages/test/.zig-cache` 在里程碑完成后可酌情瘦身；`packages/std/src/sys/crypto_blake3_core.zig:541` 存量内联 `test` 块已并入 `DX-89` 附带清理项。
