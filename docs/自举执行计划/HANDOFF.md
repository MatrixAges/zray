# 自举执行交接文档（HANDOFF）

> 单文件覆写，不堆叠流水账。每次 `/goal` 会话收口时覆写为最新基线与下一波执行计划。

## 1. 当前最新基线（Wave 148 收口）

- **最新主干基线**：`master@1172a5932`（及随后的文档与规则提交，工作区干净、零后台残余进程）
- **固定 Tier 2 引导器（`stage0`）**：`.zig-cache/verification-tmp/wave146-stage2/bin/zxc-bootstrap`（SHA-256: `7c2ef6b16bc1858bfe7320eb9e1eba162f6cbd688a98bbaa66c5a8851d65874b`，已登记于 `.zig-cache/.cleanup-keep`；本波 `stage1` 于 `packages/compiler/zig-out/bin/zxc-bootstrap` 验证了 `packages/pkgs`、`packages/cli` 与全部目标测试）
- **历史可比基准**：`wave144-stage2` 冷 `main` 中位 `wall=6.768s / cpu=21.076s` → `wave146-stage2` 冷 `main` 中位 `wall=7.706s / cpu=21.407s`（Wave 148 为 Tier 1 快验波，距上次 Tier 2 为 2 波，下次 Tier 2 里程碑波为 Wave 151 或触及 Store/ABI/分配器大改时）
- **任务清单状态**：
    - [docs/todos_diagnosis.md](docs/todos_diagnosis.md)：`Stage 0` `[x]`；`Stage 1` 除延后的 `S1-A3` `ExternalFunctionTable` 跨包侧表与 `S1-B1` `StringInterner` 按需接入外已全部 `[x]`；已进入 `Stage 2`（`W2a` `ZxSlice(T)` 待启）。
    - [docs/todos_self_hosted.md](docs/todos_self_hosted.md)：本波提交 `1172a5932` 净删生产 `.zig` `-1,664L`、`DEL_FILES=10`。

## 2. 本波（Wave 148）已完成交付（提交 `1172a5932`）

- **Track 1（`packages/genz`）**：
    - 迭代读取跟踪（`publishReads` / `read_counter.zig`）迁入 `packages/genz/src/analysis/iteration/literals/{discard,evaluate_model,model}.zx`（稠密 `u64[]`）。
    - `thread_eligible` 迁入 `packages/genz/src/analysis/module/workflow/execute/thread_eligible.zx` 与 `function_bodies.rx`；公开策略查询收口至 `packages/genz/src/analysis/entry/public/policy.zx` 与 `public_policy.zx`。
    - 消除 `.storage = .plain` 硬编码并物理删除 4 个 `.zig`：`zx/functions/requests.zig`、`zx/iteration_value/read_counter.zig`、`zx/state_value/element_emission.zig`、`zx/transform.zig`。
- **Track 2（`packages/compiler/src/rx/analysis`）**：
    - `SourceMap.{init,locateSource,locateNode}` 迁入 `rx/analysis/source_map/{model,locate,measure_node,extent}.zx` + `facade/dispatch_project.rx`。
    - `outside_functions` 绑定迁入 `project/mixed/callees/{bind,const}.zx`，消除 `project/mixed/rx.zig` 中的 `op_switch`。
    - 精简 `mixed.zig`、`store.zig`、`store/initializer.zig`、`ahead.zig`、`prepare.zig`、`signatures.zig`、`source_graph/collect.zig`，并保留 `registry.loadSignatures` 供 `cli/rx/store_types.zig` 使用。
- **Track 3（`packages/compiler/src/zx/modules`）**：
    - `ZXCM` 二进制语义缓存编码与解包迁入 `semantic_cache/binary/{const,model,encode,open}.zx`，编译库上下文摘要迁入 `semantic_cache/fingerprint/compiled_context.zx`，接入 `modules/facade/dispatch_cache.rx`。
    - 物理删除 6 个 `.zig`：`zx/analysis/semantic/remap.zig`、`zx/ir/verified_prefix.zig`、`semantic_cache/binary/{measure,sections,writer}.zig`、`semantic_cache/fingerprint/hash_sink.zig`，并精简 `zx/analysis/types/view.zig`（`-304L`）。
- **稳定性与增量缓存根因修复**：
    - 修复 `packages/cli/src/cli/backend/source/frames/{header,digest,paths,materialize,bundle,model,version}.zx`、`frame.rx`、`host.d.zx`、`translation_digest.zx`，对二进制帧载荷与 digest 改用 `u8[]` 与 `bytes.slice`（彻底消除 `watch_test.ts` 约 25% 间歇 `InvalidRange`）。
    - 修复 `packages/compiler/src/backends/zig/fingerprint/stores.zx` 及调用链改用 `typeKey` 编码存储类型，解决 `<Store>` 嵌套 `.d.zx` 类型变更时增量缓存未失效问题。

## 3. 本波（Wave 148）验收实测

- **仓库规则与工作量门禁**：
    - `python3 scripts/check_repo_rules.py --files --base HEAD~1 --check-serve` → `REPO_RULES=PASS`；`python3 -m unittest discover -s scripts -p 'test_*.py' -v` → 18/18 OK。
    - `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD~1 --wave-gate --check-serve` → **`AUDIT=PASS POW=PASS GATE=wave`**：
        - `PROD_ZIG`: `+556 -2220 NET=-1664 RATIO=0.2505 DEL_FILES=10`
        - `MAX_SINGLE`: `+23`（`packages/compiler/src/zx/modules/semantic_cache/binary/reader.zig`）| `SEED_NET`: `+0`
        - `EFF_RX_ZX`: `+876`（`new_files=11, unref=0, micro_wrap=0`）
        - `GOV`: `ptrCast=-1`, `bad_mem=0`, `zig_imp=0`, `std_opaque=0`, `commit_fn=+0`, `cg_store=+0`, `op_switch=-3`, `entries=+0`, `prot_empty=True`, `diff_check=ok`, `serve_procs=0`
- **构建与回归测试（`ZXC_RESIDENT_GENERATOR=0`，`stage1` 基于 `wave146-stage2`，`-Dgenerated-partitions=4`）**：
    - `packages/compiler`：`zig build bootstrap-stage -Doptimize=ReleaseSmall` + `zig build test -Doptimize=ReleaseSafe` → **PASS**
    - `packages/pkgs`：`zig build -Doptimize=ReleaseSmall` → **PASS**
    - `packages/cli`：`zig build -Doptimize=ReleaseSmall` + `zig build test -Doptimize=ReleaseSmall` → **PASS**
    - `node packages/test/tests/rx/cli/store_paths_test.ts ./packages/cli/zig-out/bin/zxc` → **16/16 PASS**
    - `packages/test`（`-Doptimize=ReleaseSmall -Dgenerated-partitions=4 -Dstage0=<STAGE1>`）：33 个目标套件全部 **PASS**；`watch_test.ts` 连续 6/6（Stage0）+ 4/4（Stage1）+ 格式复验后 1/1 全绿。

## 4. 已知平台约束与预存测试项

- **Zig `0.17.1` macOS aarch64 编译器限制**：`packages/test` 在 `-Odebug` / `-Osafe` 下编译触发 `zig` 编译器自身 SEGV（`STAGE0` 与 `STAGE1` 均复现），需使用 `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`（`packages/compiler` `zig build test -Doptimize=ReleaseSafe` 正常）。
- **4 项预存旧测试（非本波引入）**：
    - `test-function-analysis`：`buffer_fixture.zig:63` 调用已删 `slots.member`
    - `test-type-query`：`resources_test.zig:30` / `propagation_test.zig:22` 调用已删 `types.containsList`
    - `test-type-resolution`：`names_test.zig` 调用已改名 `NameCache.put`
    - `test-frontend`：6692/6693 通过，仅 `enum_missing_default` 期望 `.parse` 而实现位于 `.analyze`

## 5. 下一波（Wave 149）建议执行计划

- **模式**：`CODEX_DELEGATION=off`，原生 Antigravity `swarm`（3 个 `Gemini 4 Neon (Medium)` worker，`workspace="share"`，单波硬上限 **90 分钟或 3 次压缩**）。
- **验证档位**：**Tier 1 快验**（固定 `stage0` 仍为 `.zig-cache/verification-tmp/wave146-stage2/bin/zxc-bootstrap`，距上次 Tier 2 为 3 波；若启动 `W2a` 则切 Tier 2）。
- **推荐三轨完全互斥选区**：
    - **Track 1（`packages/genz/src/zx/`）**：继续吸收 `zx/state_value/{root,conversion}.zig`、`zx/transform/execution.zig`、`zx/expressions/evaluate.zig`、`zx/functions/body.zig`、`zx/invocation/execute.zig`，或启动 `SH0-A` 清零仅剩 2 处 `mutable_opaque`。
    - **Track 2（`packages/compiler/src/rx/analysis/`）**：继续吸收 `project/mixed/{ahead,reuse,rx,zx,state}.zig`、`store/{initializer,references,registry}.zig`，或推进 `flow_compile/traversal.zig` / `project/constraints/watchlist*`。
    - **Track 3（`packages/compiler/src/zx/{modules,analysis}/` 或 `packages/lint/src/`）**：推进 `semantic_cache/{entries,native,restoring/run}.zig`、`parse_cache.zig`，或推进 `SH1-B` `packages/lint/src/{root,source}.zig` 整包清零。
