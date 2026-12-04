# 自举执行交接文档（HANDOFF）

> 单文件覆写，不堆叠流水账。每次 `/goal` 会话收口时覆写为最新基线与下一波执行计划。

## 1. 当前最新基线（Wave 149 收口）

- **最新主干基线**：本波提交基于 `master@74a70d911`（含此前 4 笔恢复 `docs/` 2,634 个历史归档文档的提交 `fff5b2031..74a70d911`；推送后工作区干净、零后台残余进程）
- **固定 Tier 2 引导器（`stage0`）**：`.zig-cache/verification-tmp/wave146-stage2/bin/zxc-bootstrap`（SHA-256: `7c2ef6b16bc1858bfe7320eb9e1eba162f6cbd688a98bbaa66c5a8851d65874b`，已登记于 `.zig-cache/.cleanup-keep`；本波 `stage1` 于 `packages/compiler/zig-out/bin/zxc-bootstrap` 已通过 30s 限时 `main.json` 冒烟，耗时 7.2s）
- **历史可比基准**：`wave144-stage2` 冷 `main` 中位 `wall=6.768s / cpu=21.076s` → `wave146-stage2` 冷 `main` 中位 `wall=7.706s / cpu=21.407s`（Wave 149 为 Tier 1 快验波，距上次 Tier 2 为 3 波；下一波若启动 `W2a` `ZxSlice(T)` 须执行 Tier 2 3 阶段自编译并刷新固定引导器）
- **任务清单状态**：
    - [docs/todos_diagnosis.md](docs/todos_diagnosis.md)：`Stage 0` `[x]`；`Stage 1` 除延后的 `S1-A3` `ExternalFunctionTable` 跨包侧表与 `S1-B1` `StringInterner` 按需接入外已全部 `[x]`；`Stage 2` `W2a` 已勾选 `core/src/memory/arena.zig` `resize` 原地 `child.rawResize` 扩页项，并已清零 `core`/`test` 外全部 `.storage = .plain` 硬编码，为 `W2a` `ZxSlice(T)` 扫清跨语言胶水障碍。
    - [docs/todos_self_hosted.md](docs/todos_self_hosted.md)：本波净删生产 `.zig` `-1,828L`、`DEL_FILES=9`、`entries.zig = -2`、`ptrCast = -3`。

## 2. 本波（Wave 149）已完成交付

- **Track 1（`packages/core/src/memory/arena.zig` + `packages/genz` + `packages/test`）**：
    - `packages/core/src/memory/arena.zig` 抽离 `growChunk` 支持 `resize`/`remap` 在 `self.last(memory)` 溢出时调用 `self.child.rawResize` 原地 1.5x 扩页，新增独立单测 `packages/test/tests/core/arena_test.zig` 并注册 `test-arena`（`ReleaseSafe` PASS）。
    - `genz` 将 `LowerValue`（`zx/expressions/value.zig`）迁入 `analysis/expressions/evaluate/{value,value_dispatch,value_model,requests}.zx`，将 `adapter.zig` 实参 `"in"` 绑定迁入 `analysis/invocation/execution/{model.zx,bind_argument.zx,run.rx}`；物理删除 `zx/expressions/value.zig`、`gateway/entry.zig`、`node/span_pool.zig` 并精简死代码。
    - 修复既有 `packages/genz/src/analysis/expressions/tagged_union/emit_value.zx` 误用 `typeExpression(..., true)`（`ActiveIterationType` 触发空指针解包）改为 `materializeType(frame, cursor.type_id, StoredType.Layout)`，`test-tagged-union` 在 `ReleaseSmall` 与 `ReleaseSafe` 下均通过。
- **Track 2（`packages/compiler/build/entries.zig` + `packages/compiler/src/rx/analysis`）**：
    - 从 `entries.zig` 移除 `rx_task_capture_init` 与 `rx_task_capture_mark`（`entries=-2`）并合入 `rx_analysis_facade`；重写 `flow_compile.zig` `Captures` 使用 `zx.columns`，清零 `core`/`test` 外最后 4 处 `.storage = .plain`；精简 10 个 `rx/analysis/` 旧 `.zig` 文件。
- **Track 3（`packages/compiler/src/zx/{modules,analysis}`）**：
    - 自举 `public_exports` 合并/诊断、`semantic_cache/binary` 编解码与 `fingerprint/{compiled_context,library_*}` 至 `generated_frontend_modules_facade`，物理删除 6 个 `.zig`：`project/publication/host.zig`、`public_exports.zig`、`semantic_cache/binary/{decode_value,encode_value,format,reader}.zig`。
- **防卡死治理与历史文档恢复（用户显式要求）**：
    - 已全量恢复 `c0fe7beae` 中被删的 2,634 个 `docs/` 历史归档文档并推送（`fff5b2031..74a70d911`）。
    - 复盘 `c0fe7beae~1:AGENTS.md` 定位简化后丢失防卡死常驻约束的原因，恢复精简常驻版 `AGENTS.md`（防卡死硬禁令、后台超时上限、波次收口与接力规则），新增 `scripts/run_bounded.py` + `scripts/test_run_bounded.py`（默认 `ZXC_RESIDENT_GENERATOR=0`、进程组硬超时回收、预检拦截沙箱 `lldb`/`gdb`/`debugserver`、无 `-maxdepth` `find .zig-cache/o`/`node_modules` 及 `.zig-cache/args/* --listen=-`），并为 `check_repo_rules.py`、`clean_build_artifacts.py`、`audit_wave.py`、`relay_goal_session.py` 补齐 `timeout=` 护栏。

## 3. 本波（Wave 149）验收实测

- **仓库规则与工作量门禁**：
    - `python3 scripts/check_repo_rules.py --files --base HEAD --check-serve` → **`REPO_RULES=PASS`**
    - `python3 -m unittest discover -s scripts -p 'test_*.py' -v` → **23/23 OK**
    - `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --wave-gate --check-serve` → **`AUDIT=PASS POW=PASS GATE=wave`**：
        - `PROD_ZIG`: `+270 -2098 NET=-1828 RATIO=0.1287 DEL_FILES=9`
        - `MAX_SINGLE`: `+27`（`packages/compiler/src/zx/modules/project/execution/body.zig`）| `SEED_NET`: `+0`
        - `EFF_RX_ZX`: `+3066`（`new_files=66, unref=0, micro_wrap=0`）
        - `GOV`: `ptrCast=-3(+0/-3)`, `bad_mem=0`, `zig_imp=0`, `std_opaque=0`, `commit_fn=+0`, `cg_store=+0`, `op_switch=+0`, `entries=-2`, `prot_empty=True`, `diff_check=ok`, `serve_procs=0`
- **构建与回归测试（`ZXC_RESIDENT_GENERATOR=0`，`scripts/run_bounded.py`，固定 `stage0=wave146-stage2`）**：
    - `packages/compiler`：`zig build bootstrap-stage -Doptimize=ReleaseSmall` + 新 `stage1` 30s `main.json` 冒烟（`STAGE1_SMOKE=PASS`, 7.2s）+ `zig build test -Doptimize=ReleaseSafe` → **PASS**
    - `packages/pkgs`：`zig build -Doptimize=ReleaseSmall` → **PASS**
    - `packages/cli`：`zig build -Doptimize=ReleaseSmall` + `zig build test -Doptimize=ReleaseSmall` → **PASS**
    - `packages/test`：
        - `test-arena`（`ReleaseSafe`）→ **PASS**
        - `test-verification`（`ReleaseSmall`, 无分区）→ **PASS**
        - `test-tagged-union`（`ReleaseSmall` 与 `ReleaseSafe` 双通过）→ **PASS**
        - `test-expression-bindings`、`test-cache-codec`、`test-semantic-cache`、`test-persistent-cache`、`test-rx-runtime`、`test-rx-task-output`（32/32）、`test-library-link`、`test-reduce-floating`、`test-filter-traces`、`test-map-traces`（`ReleaseSmall -Dgenerated-partitions=4`）→ **ALL PASS**
        - `node packages/test/tests/rx/cli/store_paths_test.ts ./packages/cli/zig-out/bin/zxc` → **16/16 PASS**
        - `node packages/test/tests/rx/cli/watch_test.ts ./packages/cli/zig-out/bin/zxc` → **1/1 PASS**

## 4. 已知平台约束与预存测试项

- **Zig `0.17.1` macOS aarch64 编译器限制**：`packages/test` 中链接 `compiler` 的目标在 `-Odebug` / `-Osafe` 下编译会触发 Zig 编译器 SEGV，须使用 `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`（仅不链接 `compiler` 的 `test-arena` 或带 `.strip = true` 的 `test-tagged-union` 可用 `ReleaseSafe`）。
- **预存旧测试（非本波引入）**：`test-function-analysis`、`test-type-query`、`test-type-resolution`、`test-frontend`（6692/6693）、`test-backend-runtime`（`build.zig:358` 引用已迁移的 `source/cli/build/observed.zig`）。

## 5. 下一波（Wave 150）建议执行计划

- **主攻方向选择**：
    - **方案 A（推荐，按 `todos_diagnosis.md` 顺序启动 `W2a` 串行主攻波，Tier 2 里程碑验）**：`core/test` 外 `.storage = .plain` 已清零、`arena.zig` `rawResize` 已落地，可直接启动 `W2a` 24B 无头 `ZxSlice(T) { ptr, len, cap }` 与 `zxReserveExclusive` 1.5x `remap` 升级；若同波需要达成 `--wave-gate`（`PROD_ZIG_NET <= -1,000`、`DEL >= 2`），配 1–2 条与 `W2a` 零交集的正交收尾轨（如 `packages/lint/src/{root,source}.zig` 整包清零或 `packages/compiler/src/rx/analysis/project/mixed/`）。完成 `stage0 -> stage1 -> stage2 == stage3` 逐字节对照并刷新 `.zig-cache/.cleanup-keep` 固定引导器。
    - **方案 B（继续 Tier 1 自举收敛，Wave 151 再做 Tier 2）**：3 轨互斥推进 `genz/src/zx/{state_value,transform,expressions}`、`rx/analysis/{project/mixed,store}`、`zx/modules/semantic_cache/{entries,native,restoring}` 或 `packages/lint/src/`。
- **执行纪律**：所有构建/测试/冒烟一律经 `python3 scripts/run_bounded.py --timeout <N> -- <cmd>` 且 `export ZXC_RESIDENT_GENERATOR=0`；严禁沙箱运行 `lldb`/`gdb` 与无 `-maxdepth` `find .zig-cache/o`；严格执行 90 分钟 / 3 次压缩硬上限。
