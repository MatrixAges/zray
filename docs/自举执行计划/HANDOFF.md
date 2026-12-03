# DeepThink 收口基线与 Carbon 整改交接文档（HANDOFF）

## 1. 当前基线与执行模式

- **基线提交**：`d6eca0b6d`（紧随 `f0147fa8e`，已推送至 `origin/master`；`docs/deepthink_optimization.md` 全部整改与 Tier-2 清缓存全量收口验收已完成）
- **调度模式**：`CODEX_DELEGATION=on`、`CODEX_SPEED_TIER=ultrafast`、`CODEX_CONCURRENT=6`（按 [ORCHESTRATOR.md](../../skills/codex-executor/ORCHESTRATOR.md) / [SKILL.md](../../skills/codex-executor/SKILL.md) / [RULES.md](../../skills/codex-executor/RULES.md) 全权委托本机 Codex 执行；禁止调用 `swarm`）。
- **接力节律**：每会话固定负责 **1 波**（完成全量验证、覆写本交接文档、全量提交推送、清理临时产物并确认 `0` `--serve` 残留后，执行 `python3 skills/codex-executor/scripts/relay_goal_session.py` 并立即停止）。
- **固定引导器（Stage 0）**：`.zig-cache/verification-tmp/deepthink-final-stage2/bin/zxc-bootstrap`
    - SHA-256：`d75f59a40eff08cdbe465b07c36f0b2e63bf76b244087f2fbc77c7464278a94f`
    - 已在 `.zig-cache/.cleanup-keep` 登记并保留（连同历史 `.zig-cache/verification-tmp/wave142/stage2/bin/zxc-bootstrap`）；`.zig-cache/verification-tmp/` 下其余 52 个临时目录已清理。

---

## 2. DeepThink 收口全量验收实测记录（基于 `d6eca0b6d`）

- **结构审计清单**：
    - `packages/{compiler,genz}/src/*.store.rx`：`0`
    - `packages/{compiler,genz,core,lint}/src/*seed*.zig`：`0`
    - `packages/compiler/build/entries.zig`：共 `25` 个登记入口（含 writer 行共 `26` 处 `.path =` 文本匹配）；`packages/compiler/build.zig` 中 `addSubtree`：`0`
    - 残留 `zxc-bootstrap --serve` 守护进程：`0`（始终强制 `export ZXC_RESIDENT_GENERATOR=0`）
- **清缓存三阶段自编译与逐字节对照（`deepthink-final-stage1 -> stage2 -> stage3`）**：
    - `stage1` / `stage2` `collections.json` 单清单冒烟均通过（`infer 65ms/64ms`、`emit 10ms`、`write 10ms`）
    - `stage2` vs `stage3` 全量 `out/` 与 `--standard-abi` 零差异（`OUT_DIFF_RC=0` / `PARITY_EXACT_ZERO_DIFF`）：`collections` `325` 文件、`growth` `737` 文件、`host` `1,282` 文件、`execution` `36,207` 文件、`main --partitions 4` `31,404` 文件 + `standard_abi.zig`
- **冷种子构建（`-Dstage0=""`）**：
    - `bootstrap-stage bootstrap-lexer`：`SEED_EXIT=0`；`collections.json` 冒烟：`SEED_SMOKE_EXIT=0`（`infer 98ms, emit 11ms, write 10ms`）
- **性能与内存基线（`/usr/bin/time -l`，`deepthink-final-stage2` 运行 `main.json --partitions 4`）**：
    - Cold Round 1：`6.26s real`（`12.38s user`, `5.68s sys`），Max RSS **`566,870,016 B`（`540.61 MiB`）**（`infer 1401ms, emit 3359ms, write 1171ms`）
    - Cold Round 2：`6.32s real`（`12.36s user`, `5.75s sys`），Max RSS **`567,001,088 B`（`540.73 MiB`）**（`infer 1409ms, emit 3373ms, write 1189ms`）
    - Cold Round 3：`6.30s real`（`12.38s user`, `5.66s sys`），Max RSS **`566,919,168 B`（`540.66 MiB`）**（`infer 1411ms, emit 3373ms, write 1157ms`）
    - Warm Snapshot Hit：`0.06s real`（`0.01s user`, `0.03s sys`），Max RSS `14,696,448 B`（`14.02 MiB`）
    - 结论：3 轮冷构建 Max RSS 全部稳定在 **`~540.7 MiB <= 550 MiB`**。
- **全套回归验证（`-Dstage0=deepthink-final-stage2 -Doptimize=ReleaseSafe -Dgenerated-partitions=4`）**：
    - `packages/compiler`（`zig build test test-rx test-frontend`）：`30/30` steps succeeded，`379/379` tests passed（含 `test-frontend` `320` pass）
    - `packages/cli`：`zig build test`（`99/99` steps，`35/35` tests passed）、`zig build` (`ReleaseSafe` `69/69` steps)、`zig build` (`ReleaseSmall` `69/69` steps)
    - `packages/pkgs`：`zig build` (`ReleaseSafe` `7/7` steps succeeded)
    - `packages/test`（`test-rx-memory-state test-types-sharding test-tagged-union test-scalar-wrapper test-typed-try test-bytes-index test-u64-map test-deep-state-updates test-state-threading test-rx-store-paths test-rx-state-app`）：`244/244` steps succeeded，`177/177` tests passed

---

## 3. 下一阶段总路线（按 `docs/user_request.jsonl` 优先级依次推进）

1. **第一优先级：完整执行 [carbon_diagnosis.md](../carbon_diagnosis.md) 整改（Stage 0 → Stage 1 → Stage 2 → Stage 3 → Stage 4 / P0 → P1 → P2）**
    - 严守三阶段自编译拓扑安全，先做零 ABI 破坏的 P0/Stage 0 止血，再逐波推进编译流水线去瓶颈（P1/Stage 1）、值布局与中端 IR 优化（P1/Stage 2）、生产级多目标宿主与 `<Store>` 三纪元无锁回收（P0/Stage 3）、以及语言原语与生态工具链收口（P2/Stage 4）。
2. **第二优先级：恢复大波次 Zig → RX/ZX 自举迁移**
    - 当 `docs/carbon_diagnosis.md` 全部事项落地并完成全量回归验收后，继续推进大波次核心自举迁移，并恢复 `audit_wave.py --base HEAD --wave-gate --check-serve`（`AUDIT=PASS POW=PASS`）工作量证明门禁。

---

## 4. 新会话首波执行计划（Carbon 整改 Stage 0 — P0 正确性与构建守护止血）

请先核对 `docs/carbon_diagnosis.md` 中 Stage 0 / P0 相关章节（第 9.2、9.3 节及对应正文章节），核实每一项当前在 `HEAD d6eca0b6d` 是否仍存在（切勿重复改动 DeepThink 已修复项如 `state_value`/`types_sharding` 既有约束），然后将以下正交工作面拆成 3–5 个并发 Codex worker（`CODEX_SPEED_TIER=ultrafast`）：

1. **Worker 1（底座表、内存对齐与字符串/URL/进程边界，P0 底座与契约）**：
    - `core/integer/map`：消除墓碑退化 $O(N)$（无墓碑后移删除或等价高负载方案）。
    - `ScratchArena` `.@"16"` 对齐、`column_transfer`/`rows`/`columns.own` 未定义行为排查与修复。
    - `string` 构造端 UTF-8 校验闭合、`std:url` `xn--` Punycode 分支、`spawnBatchSync` 管道缓冲溢出风险收口。
2. **Worker 2（形式化验证 Soundness 与 Zig Printer/ANF 止血，P0 验证与生成）**：
    - `verification/scalar/divide.zx` 有符号 `INT_MIN % -1` 溢出与 `walk_body.rx` 非 `void` 落空断言漏洞修复。
    - `printer/keyword.zx` Zig 全保留字/原语类型名安全转义补齐。
    - `state_value/conversion`（`genz`）重复展开 Bug 的 ANF 临时绑定止血（单次求值 + 常量折叠 `zx_origin == null`）。
3. **Worker 3（CLI 启动、`--serve` 守护与构建缓存健壮性，P0 构建守护）**：
    - `packages/cli/src/main.zig` `smp_allocator` 线程安全检查、`resident/service` `--serve` `flock` 单例锁 / 套接字超时 / 双态超时看门狗加固（保留 `ZXC_RESIDENT_GENERATOR=0` 非驻留契约）、`backends/zig/cache.zig` 原子 `rename` 目录健壮性与 N-API `tagged_union` 崩溃检查。
    - `packages/genz` 中尚未对齐的并行 Worker 内存序与局部临时 arena 修复（先核对哪些已在 DeepThink Wave 中处理，仅补齐遗漏项）。

**验收与交棒要求**：

- 首波属于 Stage 0（零 ABI 破坏 Bug 修复），验证以受影响测试套件 + `packages/compiler` / `packages/cli` / `packages/test` 关联测试 + `stage1` 生成与冒烟（必要时做 Tier 1 `stage2` 对比）为主；同步通过 `audit_wave.py --base HEAD --check-serve`（`AUDIT=PASS`，`serve_procs=0`）。
- 完成后：覆写 `HANDOFF.md`（规划 Carbon Stage 1 流水线去瓶颈 / 下一波未完成 P0-P1 项）、全量提交推送（Git commit message 严禁出现 `Wave`/`wave` 字样）、运行 `relay_goal_session.py` 自动开启下一 Clean 会话并立即停止。
