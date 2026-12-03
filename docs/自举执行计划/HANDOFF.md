# DeepThink 与 Carbon 整改及自举接力交接文档（HANDOFF）

## 1. 当前基线与执行模式

- **基线状态**：
    - `docs/deepthink_optimization.md` 已完成，[docs/carbon_diagnosis.md](../carbon_diagnosis.md) **Stage 0 `S0-D`、`S1-B1`、`S1-B2`、`S1-B3` 与 `S1-C2` 全部完结**；**`S3-B1` 完成单趟融合 `json_codec/encode` + CLI `stdin` 流式读入 + WASM `BrkAllocator.big_frees` 反射移除**（仅余 `decodeJson_<T>` 自定义解码及配套 `S0-B` 消费端 UTF-8 清理）；**`S3-C1` 完成 `z3 -in -smt2` 双向常驻管道、256 槽 Blake3 缓存、模块化 Hoare 调用契约与自递归归纳、`Optional`/`TaggedUnion`/`Iteration`（16 步有界 BMC）SMT 编码**（后续微调 `:timeout`/`(get-value)` 并随 Stage 4 后 `SH3-C` 迁至 RX/ZX）。
    - 多级执行清单：**Carbon 整改期间严格对照 [docs/todos_diagnosis.md](../todos_diagnosis.md)**（待 Stage 1–4 全部完结后再切至 [docs/todos_self_hosted.md](../todos_self_hosted.md)）。
- **总目标链路（按 [docs/user_request.jsonl](../user_request.jsonl) 严格顺序推进）**：
    1. **Carbon 诊断整改（[docs/todos_diagnosis.md](../todos_diagnosis.md)）**：严格按前置依赖与并行组，每批次选取 **2–4 条正交、可独立归因的目录轨道**并行推进；遇清单条目与实况不符、过时或边界有误时，**必须先修订清单并在文末 Change Log 登记理由再实施，完成后即时勾选 `[x]`**。
    2. **终局全仓自举迁移（[docs/todos_self_hosted.md](../todos_self_hosted.md)）**：待 `docs/carbon_diagnosis.md` 全部整改通过 Tier-2 三阶段对照刷新引导器后，恢复大波次 Zig → RX/ZX 自举迁移并重新开启 `--wave-gate`。
- **调度模式**：`CODEX_DELEGATION=off`（已关闭 Codex 执行者，启用 Antigravity 原生 **Swarm 编排：3 个子执行者，使用 `neon medium` / `gemini-4-neon-medium`**，详见 [skills/swarm-orchestrator/SKILL.md](../../skills/swarm-orchestrator/SKILL.md)；禁止读取或调用 `skills/codex-executor/` 调度脚本，仅独立复用 `audit_wave.py` 与 `relay_goal_session.py`）。最终集成、构建测试、门禁审计、`HANDOFF.md`、提交推送与会话接力由 Orchestrator 亲自收口。
- **接力节律与硬时间盒**：每会话固定负责 **1 个批次**（单批次硬上限 **90 分钟** 或 **2 次上下文压缩**）。全量提交推送前必须清理所有 `--serve` 与临时缓存目录，通过 `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --check-serve`，再运行 `python3 skills/codex-executor/scripts/relay_goal_session.py` 核验 `RELAY_STATUS=ok` 后立即停止。
- **固定引导器（Stage 0 / 新刷新）**：`.zig-cache/verification-tmp/wave-stage2/bin/zxc-bootstrap`（已内嵌 `std:integer` 新原语与 `expression_map.zig` `mix64` 对齐）
    - SHA-256：`5a64a7ddfd8634bb0cf78dee8cb942e4a74da877f79684300e3fa733f28cfb9b`（`stage1 == stage2 == stage3` 逐字节一致）
    - 已在 `.zig-cache/.cleanup-keep` 登记保留；所有 `zig` / `zxc` / `zxc-bootstrap` 命令前必须显式设置 `export ZXC_RESIDENT_GENERATOR=0`。

---

## 2. 本批次已落地内容与实测验收

### 2.1 本批次实际代码改动（对照 `docs/todos_diagnosis.md`）

1. **`S1-C2` 全面完结（底座哈希表与 16 核 / Jump Consistent Hash）**：
    - [x] `packages/std/{interfaces/integer.d.zx,src/integer.zig}`：新增并发纯值原语 `xorBits`、`shiftRight`、`mix64`（SplitMix64）与 `h2Tag`。
    - [x] `packages/core/src/{integer/map,u64_map}` + `packages/genz/src/zx/expression_map.zig`：统一升级为 1B H2 控制字节 + `mix64` + 1 周期位掩码 `andBits(h, mask)` + `bytes.repeat` 批量零初始化与无墓碑后移删除（`u64_map` 移除 `tombstones`/`slot_tombstone` 并更新 `test-u64-map`；`integer/map` 保留 `State` 接口兼容 30+ 调用点；同步更新 `expression_map.zig` `hashKey` 为 `mix64` + `7/8` 负载）。
    - [x] `packages/core/src/bytes/index/`：升级为幂次容量、`andBits` 与单次探测 `probe`（`7/8` 负载扩容）。
    - [x] `packages/compiler/src/backends/zig/{modules.zig,partition/layout/owners.zx}`：线程数上限提升至 `@min(count, zx.parallel.width(), 16)`；分区布局改用二级目录 Jump Consistent Hash。
    - [x] `packages/compiler/build/parser.zig` Debug `-fno-llvm` 核验：实测 Zig `0.17.1` 自托管编译含 `std` 模块在 `std/math.zig:560:5` 报 `error: unimplemented mul_with_overflow`（且 `-Odebug` 链接 SEGV），保留 `x86_64` 门控并登记 Change Log。
2. **`S3-B1` 推进（单趟融合 `json_codec/encode` + CLI/WASM 加固，余 `decodeJson_<T>`）**：
    - [x] `packages/genz/src/analysis/host/json_codec/` & `{cli,wasm,gateway/invoke}`：落地编译期按 `TypeId` 静态生成融合单趟 `encodeJson_<T>`（合并静态键名、内联 `isFinite`、SIMD 转义、`List(u8)` 输出 JSON 数值数组，同步更新 `packages/test/tests/runtime/stdio/run_test.ts:43`）并物理删除 `json_output/`；WASM 输入切换为 `.{}` 借用解析。
    - [x] `packages/cli/src/cli/rx/execution/backend/target.zx` & `packages/genz/src/analysis/host/cli/input/`：支持 `"-"` 与 0 参数非空 `stdin` 流式读取（空 `stdin` + 0 参数保留 `ExpectedJsonInput`）；`target.zx` 改为前缀匹配 `wasm32`/`wasm64`；实测 `start.zx` 移除 `-rdynamic` 在 Zig `0.17.1` 下报 `zxc_alloc: undefined`，保留 `-rdynamic`。
    - [x] `packages/genz/src/analysis/host/wasm/allocation_begin.zx`：删除 `std.heap.BrkAllocator.big_frees` 私有反射与 `allocation_limits.zx`（配合 `allocation_check.zx` `max_allocation_bytes` 软上限校验）。
    - [ ] `S0-B` 消费端清理推进微调（`std/src/url/parser/root.zig` `-2` 行与 `std/src/process.zig` 切至 SIMD `fast.isValidUtf8`；因 `test-standard-resources` 直接以非法 UTF-8 调用 `std` 并在 `decodeJson_<T>` 尚未取代 `std.json.parseFromSlice` 前需保留边界校验，`S0-B` 后两项留待 `decodeJson_<T>` 同波收口）。
3. **`S3-C1` 主体落地（常驻 `z3 -in` + 模块化 Hoare + 扩展类型 SMT）**：
    - [x] `packages/compiler/src/verification/solver/{pipe,session,cache}.zig` + `resolve.rx` / `save_artifacts.rx` / `publication/`：落地常驻 `z3 -in -smt2` 双向管道 + `(reset)`/`(push 1)`/`(pop 1)` + `:memory_max_size 2048` + 256 槽 Blake3 缓存，未传 `--out` 时零临时文件。
    - [x] `packages/compiler/src/verification/execution/{call/modular,extended,iteration,optional,skolem,terms,unions}.zig` + `graph/`：落地模块化 Hoare 调用契约推理（含自递归归纳）、`Scope`、`Optional(T)`/`TaggedUnion`（位宽标签 + ITE）与 `Iteration`（16 步有界 BMC）SMT 编码，新增 `packages/test/tests/verification/verify_test.ts` 6 个扩展场景。

### 2.2 本批次实测验收（`export ZXC_RESIDENT_GENERATOR=0`）

- **静态与门禁审计**：
    - `zig ast-check`（17 个变更/新增 `.zig`）：PASS
    - `zxc fmt --check` & `zxc lint`（56 个变更/新增 `.rx`/`.zx`）：PASS
    - `audit_wave.py --base HEAD --check-serve` & `git diff --check`：`AUDIT=PASS`（`MAX_SINGLE=+50 <= 50`、`SEED_NET=+0`、`unref=0`、4 条架构防退化硬门禁全 `0`、`prot_empty=True`、`diff_check=ok`、`serve_procs=0`）
- **三阶段自编译对照（`ReleaseSmall -Dgenerated-partitions=4`）**：
    - transitional `wave-stage1a` → `wave-stage1` → `wave-stage2` → `wave-stage3`：`stage1 == stage2 == stage3` SHA-256 逐字节一致（`5a64a7ddfd8634bb0cf78dee8cb942e4a74da877f79684300e3fa733f28cfb9b`）
- **包级与定向测试回归**：
    - `packages/compiler` `zig build test -Doptimize=ReleaseSafe -Dstage0=...wave-stage2... -Dgenerated-partitions=4`：PASS
    - `packages/cli` `zig build install test -Doptimize=ReleaseSafe -Dstage0=...wave-stage2... -Dgenerated-partitions=4`：PASS
    - `packages/test` `ReleaseSmall` 全 14 个非 gateway 靶向套件（`test-u64-map`, `test-bytes-index`, `test-types-sharding`, `test-semantic-cache`, `test-app-protocol`, `test-json-enum`, `test-json-integer`, `test-wasm-protocol`, `test-process-stdio`, `test-standard-resources`, `test-verification`, `test-verification-resources`, `test-enum-verification`, `test-public-verification`）：**`313/313 steps succeeded; 2852/2852 tests passed`**（其中 `Verification CLI: 31 scenarios`, `test-enum-verification` 74, `test-public-verification` 8, `test-json-integer` 96, `test-json-enum` 32, `test-app-protocol` 28, `test-process-stdio` 50, `test-wasm-protocol` 489, `HTTP applications` 70）
    - **已知主干遗留阻塞（与本批无关，已核实提交）**：`ReleaseSafe` 编译大型 Zig 测试（如 `semantic_cache`/`child_input`/`verification_resources`）在 Zig `0.17.1` `-Osafe -fstrip` 触发编译器 SEGV（`ReleaseSmall` 全绿）；`test-gateway` 与 `test-application-json-gateway` 暴露主干既有回归（`4d8234176` `gateway/routes/write.zx` 写入未裁剪父级斜杠致 `/api//v1//items/` 与重复路由漏检，以及 `198860f6b` 后 `gateway` 服务导入名 `"basic/echo.rx"` 未对齐 `public_<hash>` 模块名）。

---

## 3. 下一会话执行指令（严格对照 `docs/todos_diagnosis.md`）

1. **Swarm 编排模式**：`CODEX_DELEGATION=off`，先读 `skills/swarm-orchestrator/SKILL.md`，用 `swarm(action="models", all=true)` 确认 `gemini-4-neon-medium`，拉起 **3 个 `neon medium` 子执行者**按互不重叠目录并行推进。
2. **建议下一批次选轨（控制在 3 条正交轨道，闭环 Stage 1 核心 + 收口 `W3b`/`W3c`）**：
    - **轨道 1（闭合 `S1-A1`：`Canonical Layout` + AST 直出 64 桶分片 + 删除 `types.zig`/`parse.zx` & `partition/scanning/` 余留 + 附带修复 `gateway/routes/write.zx` 与 `gateway` `public_<hash>` 导入映射回归）**：覆盖 `packages/genz/src/{zx/types.zig,analysis/names,analysis/types}`、`packages/compiler/src/backends/zig/{output*,modules.zig,partition/scanning,gateway}` 与 `rx/analysis/gateway/routes/write.zx`（收口走 Tier 2 `stage1 -> stage2 == stage3` 核验并刷新固定引导器）。
    - **轨道 2（闭合 `S3-B1` 余项 `decodeJson_<T>` + `S0-B` 余项 + `S3-B2` Node N-API `tagged_union`/零拷贝部分）**：覆盖 `packages/genz/src/analysis/host/{json_codec,cli,wasm,node}`, `packages/napi`, 与 `packages/std/src/{files,process,encoding,http,url,querystring}`（严格与轨道 1/3 零文件重叠）。
    - **轨道 3（推进 `S3-C2`：`HardwareGraphBuilder` 替代 SMT 文本重解析 + Verilog 安全除法/Skid Buffer/FSM，或补 `S1-B1` `StringInterner` 接入词法/字段名）**：完全正交于轨道 1/2。
3. **验证与交棒**：
    - 所有 `zig`/`zxc`/`zxc-bootstrap` 命令强制 `export ZXC_RESIDENT_GENERATOR=0`；提交前必过 `audit_wave.py --base HEAD --check-serve`（`AUDIT=PASS`，`MAX_SINGLE <= +50`，`SEED_NET <= 0`，`serve_procs=0`）与 `git diff --check`。
    - 全量提交推送（英文 conventional `feat(...)` commit，严禁含 `Wave`/`wave`），确认工作区干净且无未推送提交后，运行 `python3 skills/codex-executor/scripts/relay_goal_session.py`，核验 `RELAY_STATUS=ok` 与 `NEW_CONVERSATION_ID` 后立即停止。
