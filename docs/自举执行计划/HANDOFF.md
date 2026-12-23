# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w575-stage3/bin/zxc-bootstrap` (`14.27 MB`, `14,961,776 B`, `-Dgenerated-partitions=4` 默认；完成 `DX-36` 循环入口误清 `.cap = 0` 根治与返回别名 `Prepared.Facts` 一次性缓存，3× 空闲隔离 `smoke_stage1.py` `wall=11.42–11.51s`、`max_rss=426–427 MB`)
- **SHA-256**: `25350856946bb3117006117d49c2c24c66f60fb326f80eb792cbf3c15e902a8d`
- **Mode**: 手动 `/goal` 会话（严禁自动开新会话、严禁调 `relay_goal_session.py`）；`CODEX_DELEGATION=on`（`CODEX_SPEED_TIER=default`、`CODEX_CONCURRENT=6`，经轻量 `codex-worker` 壳代理转发 `skills/codex-executor/scripts/run_codex.sh` 并发推进严格互斥 `--owns` 轨道，主控亲自串行构建、验证与提交）；遵循先做计划再执行、第一性原理完善 `genz`/编译器、编译器优化与业务迁移严格分提交（`AR-31`）、全仓 ≥94%（≤6% 误差）单独隔离性能对齐与按完整模块/子系统验收提交原则；所有新写 ZX/RX 内建属性必须使用 `snake_case`；严禁放宽 `smoke_stage1.py` `12.0s / 1200MB` 红线。

## Latest Completed Wave

- [wave-576.md](waves/wave-576.md)：完成 `TG-1` + `TG-2` + `TG-3`（清零 10+ 个死测试/废弃构建脚本与 400L 旧常量，补实 `dx46`/`request_hooks`/`context_provider`/`integer_widening` 运行时与分析断言，消除无 `tmp/` 静默跳过并内置 JSON/UTF/RapidHash/zsimd 黄金向量，根 `build.zig` 去重并接入 `packages/simd`，修复 `test-dx123` 与 `check-catalogs` 193/193 一致性，URL 发布库链接测试从 5,435 次降至 36 次，去重 `gateway_test.zig`）；全部定向与单测套件、`test_repo_rules.py` (33/33)、`unref == 0`、`AUDIT=PASS`、`REPO_RULES=PASS`。

## Next Queue

1. **优先收口 `TG-4` + `TG-5`（免 `stage0`）与 `DX-35`**：
    - `TG-4`：规则与验证脚本去重收口（`check_repo_rules.py` 单一事实源、替换虚假 `POW=PASS`、修复 `verify_tier1.py`/`smoke_stage1.py`、`test_repo_rules.py` 与 `test_probe_zig_self_hosted.py` 瘦身）；
    - `TG-5`：扩展 `doc_examples_drift_test.ts` 覆盖官网文档 `packages/website/content/` 与依赖型 RX 块、补齐 GitHub PR CI 测试与格式校验、迁出 `verify_standalone.ts` 夹具、`package.json` `format:zray:check` 覆盖 `packages/test`；
    - `DX-35`：编译器强制禁止 `import type` 导入的枚举/标签联合作为值或模式使用，并清理全仓存量违规。
2. **语言表达与工具链速赢里程碑**：
    - `BT-1..4`（8 条 Blood 借鉴语义/防错 `zxc lint` 规则、自观测 CLI、基准回执、零分配预算开关）；
    - `EX-1..3`（`const expression` 列表语法 + 3 阶段晋升 `stage0` + 折行二元 Lint）。
3. **硬件布局/性能与 BIR 里程碑**：
    - `BT-5..25`（每项硬件与性能改造均经 `skills/blood-as-teacher/scripts/run_bench.py` 与 `run_subsystems.py --group BT-XX --assert-target` 过线）；
    - `BIR-0..4` 与 `GBIR-0..5`（`BIRv1`、`bir_verify`、早截断缓存与可选 GPU 微型模型闭环）。
4. **其余编译器架构整改与全量自举收口直至 `docs/todos_self_hosted.md` 100% 清零**：
    - `AR-1..3` → `AR-8`、`AR-16`+`AR-6`、`AR-24`、`AR-28`、`AR-10`/`18`/`19`/`22`/`25`/`26`、`AR-9`/`13`/`14`；
    - `SH-2.2` / `SH-2.3`（+ `AR-20`/`21`/`23`）→ `SH-3.1..3.3` → `SH-4.1/4.3/4.4` → `SH-5.1..5.3` + `FS-4` → `SH-6` → `FS-5` → `GW-6` CI 复验 + `CB-3`。
