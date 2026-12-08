# 执行交接（HANDOFF）

## 1. 当前定位与基线

- **当前所处总期**：Carbon 诊断整改期（`Stage 1`、`Stage 2`、`Stage 3`、`Stage 4C` 与 **端到端 `zray -> bin` `100x` 架构升级（`Phase A2` / `Phase B2` / `Phase C1+C2`）已全部 `[x]` 完结**；[todos_diagnosis.md](../../docs/todos_diagnosis.md) 仅余 `Stage 4` 末三项：`S4-A2b`（循环字符串追加融合与 `--warn-loop-copy`）、`S4-B1`（语言内建不可变 `Map<K, V>` 与 `Set<K>`）与 `S4-D4`（反哺简化 + 终局 Tier 2 刷清基线）；全部 `[x]` 前严禁提前启动 [todos_self_hosted.md](../../docs/todos_self_hosted.md) 删 Zig 自举任务）。
- **核心 KPI 红线（已持久化写入 `AGENTS.md` / `todos_diagnosis.md` / `perf_rss_100x_diagnosis.md` / `user_request.log`）**：
    - **100 倍优化目标**在**耗时**与**峰值内存（RSS）**两个维度上都必须以**端到端 `zray -> bin` 全冷总构建**为准（同时覆盖编译器自举 `bin/zxc-bootstrap` 与用户程序 `zxc build`），不仅限于 `zray -> .zig`。
- **固定 `stage0` 引导器**：`.zig-cache/verification-tmp/w192-stage2/bin/zxc-bootstrap`（`11.86 MB` / `12,438,544 B`，SHA-256 `5379a359b8b2822d7aa6ca07387c9684d5bbe4d5779138c8c8d85a06c2576a37`；保留 `.zig-cache/verification-tmp/stage2c-clean-stage2/bin/zxc-bootstrap`）。
- **最新实测（Wave 193：`Phase B2 + C1/C2` Honest Floor 收口，详细账本见 [perf_rss_100x_diagnosis.md](../../perf_rss_100x_diagnosis.md)）**：
    - **端到端 `bin/zxc-bootstrap`**（`-Doptimize=ReleaseSmall`）：
        - 全冷 `N=12`：**`54.65s real` / `952.1 MiB`**（`N=8` `58.96s / 958.2 MiB`、`N=4` `70.78s / 975.3 MiB`，较 W186 `102.73–105.93s / 3.58–3.64 GB` **-3.7x RSS / -1.94x 墙钟**）；
        - 热无改重编（`packages/compiler` `bootstrap-stage`）：**`0.41s real` / `44.2 MiB`**（**`-135x` / `-21x`**，对比 W186 冷 `-250x / -81x`）；
        - 核心 `main.json` `zray -> .zig`：**`5.25s–5.60s / 236–239 MB`**（冷），**`51 ms / 42.8 MB`**（热无改）。
    - **端到端用户程序 `zxc build calc.zx --mode app --optimize small`**（2 文件 `calc.zx` + `helper.zx`）：
        - **全冷**（`--no-cache`，空工具链 + 空全局缓存）：**`4.310s real` / `312.6 MiB` / `168,200 B`**（`-fstrip -fno-unwind-tables`）；
        - **暖工具链 + 空全局缓存**：`1.452s / 313.1 MiB`；**单行编辑增量**：`0.709s / 173.2 MiB`；
        - **热无改 / LRU 命中**（`.zxc/build/<digest>/artifact.bin`）：**`18.1–39.1 ms` / `13.8 MiB`**（LRU 回退 **`40.6 ms` / `14.3 MiB`**，**`110x–238x` vs 全冷**）。
    - **回归测试与门禁**：`packages/cli` build+`test`（`-Dstage0=w192-stage2 -Doptimize=ReleaseSmall -Dgenerated-partitions=4`）、`audit_wave.py`（`AUDIT=PASS`）与 `check_repo_rules.py`（`REPO_RULES=PASS`）全绿。

## 2. 本波已完结项（Wave 193：`Phase B2 + C1/C2` 收口）

1. **CLI `--optimize small` 产物裁剪与内容寻址二进制缓存**：[start.zx](../../packages/cli/src/cli/build/command/prefix/start.zx) 为非 Node `--optimize small` 增加 `-fstrip -fno-unwind-tables`（`184 KB -> 168 KB`）；新增 [artifact_cache.zx](../../packages/cli/src/cli/rx/execution/backend/artifact_cache.zx) 与 [staged.rx](../../packages/cli/src/cli/rx/execution/backend/staged.rx) 内容寻址 `artifact.bin` + `artifact.sig` 缓存，实现热无改 `18.1–39.1 ms / 13.8 MiB` 与 LRU 跨历史秒级命中（同时严格验证 `--no-cache` 旁路、单行编辑失效及 `--optimize debug` 隔离）。
2. **`100x` 与 `2C` 清单全面收口**：在 [perf_rss_100x_diagnosis.md](../../perf_rss_100x_diagnosis.md) §6 补齐严格冷/热隔离与物理下限分解，完成 [todos_diagnosis.md](../../todos_diagnosis.md) 中 `2C`、`Phase B2`、`Phase C1+C2` 与总 `100x` 条目 `[x]` 勾选。

## 3. 下一波主攻方向（Wave 194：`S4-A2b`）

1. **推进 `S4-A2b`（[todos_diagnosis.md](../../todos_diagnosis.md) §Stage 4A）**：
    - `genz` 识别循环内独占状态字符串追加 `` s.acc = `${s.acc}${piece}` `` 自动升级为 `ZxSlice(u8)` 尾部 `zxReserveExclusive` 原地扩容（$O(N^2) \to O(N)$）；
    - 新增 `zxc check --warn-loop-copy` / `zxc lint` 诊断，报告循环内退化为深拷贝的集合更新与借用冲突证据链，并补齐端到端单测与 `tests/` 执行验证后勾选 `S4-A2` 与 `Stage 4A` `[x]`。
2. 随后推进 `S4-B1`（`Map<K, V>` / `Set<K>`）与 `S4-D4`，全部 `[x]` 后再正式转入 [todos_self_hosted.md](../../todos_self_hosted.md)。当前手动 `/goal` 会话连续推进，**严禁调用 `relay_goal_session.py`**。

## 4. 环境与卫生备忘

- 零临时 `[PROBE]` 残留、零 `worktree`、零 `--serve`/`zig` 残留、零活跃 Swarm worker；所有构建测试严格使用 `ZXC_RESIDENT_GENERATOR=0`、`-Dstage0=...` 与 `scripts/run_bounded.py`。
- 已知基线无关红灯：`packages/test/tests/standard/resources/fs/metadata_test.zig`、`child_process/allocation.zig`、`tests/collections/predicate_order`，以及 `test-toolchain`（`standalone_test.ts:58` 查找 `toolchains/<digest>` 与 Wave 111 `locations.zx` `toolchains/zig/<digest>` 既有路径错位）。
