# DeepThink 与 Carbon 整改及自举接力交接文档（HANDOFF）

## 1. 当前基线与执行模式

- **基线状态**：
    - `docs/deepthink_optimization.md` 已完成，[docs/carbon_diagnosis.md](../carbon_diagnosis.md) **Stage 0（`S0-A`..`S0-D`）全部完结**；**Stage 1 `S1-A1`、`S1-B2`、`S1-B3`、`S1-C2` 完结**；**Stage 3 `S3-B1`、`S3-C2` 完结**、`S3-C1` 主体完结（余 `:timeout`/`(get-value)`）、`S3-B2` `tagged_union` 与同步零拷贝主体完结（余异步 pin/`napi_ref`/`AsyncJob`/`napi_deferred`）。
    - 多级执行清单：**Carbon 整改期间严格对照 [docs/todos_diagnosis.md](../todos_diagnosis.md)**（待 Stage 1–4 全部完结后再切至 [docs/todos_self_hosted.md](../todos_self_hosted.md)）。
- **总目标链路（按 [docs/user_request.jsonl](../user_request.jsonl) 严格顺序推进）**：
    1. **Carbon 诊断整改（[docs/todos_diagnosis.md](../todos_diagnosis.md)）**：严格按前置依赖与并行组，每批次选取 **2–4 条正交、可独立归因的目录轨道**并行推进；遇清单条目与实况不符、过时或边界有误时，**必须先修订清单并在文末 Change Log 登记理由再实施，完成后即时勾选 `[x]`**。
    2. **终局全仓自举迁移（[docs/todos_self_hosted.md](../todos_self_hosted.md)）**：待 `docs/carbon_diagnosis.md` 全部整改通过 Tier-2 三阶段对照刷新引导器后，恢复大波次 Zig → RX/ZX 自举迁移并重新开启 `--wave-gate`。
- **调度模式**：`CODEX_DELEGATION=off`（已关闭 Codex 执行者，启用 Antigravity 原生 **Swarm 编排：3 个子执行者，使用 `neon medium` / `gemini-4-neon-medium`**，详见 [skills/swarm-orchestrator/SKILL.md](../../skills/swarm-orchestrator/SKILL.md)；禁止读取或调用 `skills/codex-executor/` 调度脚本，仅独立复用 `audit_wave.py` 与 `relay_goal_session.py`）。最终集成、构建测试、门禁审计、`HANDOFF.md`、提交推送与会话接力由 Orchestrator 亲自收口。
- **接力节律与硬时间盒**：每会话固定负责 **1 个批次**（单批次硬上限 **90 分钟** 或 **2 次上下文压缩**）。全量提交推送前必须清理所有 `--serve` 与临时缓存目录，通过 `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --check-serve`，再运行 `python3 skills/codex-executor/scripts/relay_goal_session.py` 核验 `RELAY_STATUS=ok` 后立即停止。
- **固定引导器（本批刷新，已内嵌 AST 64 桶分片、`decodeJson_<T>` 与 `blake3` 多 chunk 校验修复）**：`.zig-cache/verification-tmp/wave-stage2/bin/zxc-bootstrap`
    - SHA-256：`ea4a6db81a21f16993a0ee1fd386eb108afafb65ddaf79db341c0f87cc536e6e`（`S1 == S2` 逐字节一致，且此前编译链 `stage2 == stage3` 为 `a08316cd42a9601f45ffecdc8e0f7cc3df2e4c1f920f2a7185685bc62dda333c`）
    - 已在 `.zig-cache/.cleanup-keep` 登记保留；所有 `zig` / `zxc` / `zxc-bootstrap` 命令前必须显式设置 `export ZXC_RESIDENT_GENERATOR=0`。

---

## 2. 本批次已落地内容与实测验收

### 2.1 本批次实际代码改动（对照 `docs/todos_diagnosis.md`）

1. **`S1-A1` 全面完结（Gateway 主干回归修复 + AST 直出 64 桶类型分片 + 消除文本扫描）**：
    - [x] `packages/compiler/src/rx/analysis/gateway/routes/write.zx` 与 `packages/compiler/src/backends/zig/{library.zig,gateway/}`：修复 `<Group prefix="/api/">` 尾斜杠裁剪与 `public_<hash>` Zig 模块名 vs 逻辑导出名映射，修复主干既有 `test-gateway` 与 `test-application-json-gateway` 两项回归。
    - [x] `packages/compiler/src/backends/zig/output/type_shards/`：改为经 `AstBundle -> extractRawSource -> TypeShardsPrepare` 直接从 AST 生成 64 桶类型分片，物理删除 `head_sources.zx`、`source/{parse,bounds,dependencies}.zx`、`lex/identifier_name.zx` 5 个文本词法重解析模块，保留极薄 `types.zig` 兼容导出入口。
    - [x] `packages/compiler/src/backends/zig/modules.zig` + `partition/`：彻底消除 `"zxc_module_"` 文本扫描，直填结构化 `variants`/`inline_names`/`imports`，物理删除 `partition/scanning/` 9 文件与 `append_scan_batch.zx`/`support_batch.zx`。
2. **`S3-B1` 与 Stage 0 `S0-B` 全面完结（单趟零拷贝 `decodeJson_<T>` + UTF-8 收口 + `blake3` 边界修复）**：
    - [x] `packages/genz/src/analysis/host/json_codec/decode{,.zx,/}`：落地静态特化单趟零拷贝 `decodeJson_<T>`（无转义切片零拷贝借用、未知字段跳过、合法 UTF-8 与 `\uXXXX` 代理对校验、`List(u8)` 按 JSON 数值数组解码），全面接入 `cli/input/json.zx`、`wasm/input_parse.zx` 与 `gateway/invoke/input/parse_input.zx`。
    - [x] `packages/std/src/url/{host/root,file/from_path,file/to_path,search_params/stringify}.zig`：统一切至 32B SIMD `fast.isValidUtf8`（经核查 `std/src/encoding.zig` `encodeUtf8` 实已是零拷贝 `return text;` 且 `allocation_test.zig:35` 直接测 `Operation.utf8_encode` 拒非法 UTF-8 报 `error.InvalidUtf8`，故保留 SIMD 校验契约）。
    - [x] **关键漏洞修复**：`packages/std/src/crypto/blake3.zig` `restore()` 在多 chunk 子树边界未立即合并 `cv_stack` 时放行合法区间 `[@popCount(counter)+1, @popCount(counter)+@ctz(counter)]`，根治 `partition-objects` 在特定输入长度下偶发 `error: InvalidState` 故障。
3. **`S3-B2` 主体落地（Node N-API `tagged_union` 与同步零拷贝快路径）**：
    - [x] `packages/napi/src/{declarations,read,write,value,api}.zig` & `packages/genz/src/analysis/host/node/`：补齐 `tagged_union` `.d.ts` 与 `{ tag, value }` 双向编解码、`std.heap.c_allocator` 切换、`AddonContext.sync_arena`（`retain_with_limit = 128 << 10`）、同步 `Uint8Array` 零拷贝借用（`readBorrowed`）、`napi_define_properties` 批量属性定义、32 位 `i32`/`u32` 直通与 256B 栈短串快路径，并扩充 `packages/test/tests/targets/{napi,napi_bindings}/`。
    - [ ] 待续余项：预缓存属性/标签 `napi_ref`、预创建异步资源名、单块嵌入 `AsyncJob`、异步 `ArrayBuffer` pin、原生 `napi_deferred` Promise。
4. **`S3-C2` 全面完结（Hash-Consed 硬件图直降 + 工业级 Verilog RTL）**：
    - [x] `packages/compiler/src/backends/hardware/`：落地 100% ZX/RX `HardwareGraphBuilder` 与 `WideInt`（多字 limbs 1..256 位常量、常量折叠、代数化简与 Hash-Consed CSE），物理删除 `hardware/terms/**`、`from_smt.zx` 及旧 `construction/` 共 51 个 SMT 文本重解析文件，并在 `verification/root.zig` 彻底断开文本桥接。
    - [x] `packages/compiler/src/backends/verilog/`：补齐除零安全除数钳位、有符号宽位取余显式切片、故障时钟门控、可选模块命名空间化（默认兼容 `zxc_kernel`/`zxc_core`）、可选 2 寄存器 AXI4-Stream Skid Buffer（默认维持 1 拍握手契约）与 64 位 radix-4 除法 FSM，扩充 `packages/test/tests/hardware/resources_test.zig`。

### 2.2 本批次实测验收（`export ZXC_RESIDENT_GENERATOR=0`）

- **静态与门禁审计**：
    - `zig ast-check`、全量变更 `.rx`/`.zx` `zxc fmt --check` & `zxc lint --max-lines 0`：PASS（注：新增 17 个代码生成 AST `.zx` 文件超过 240 行，按 `AGENTS.md` §5.2 豁免编译器内部文件行数限制）
    - `audit_wave.py --base HEAD --check-serve` & `git diff --check`：`AUDIT=PASS`（`MAX_SINGLE=+47 (packages/genz/src/zx/modules.zig) <= 50`、`SEED_NET=+0`、`EFF_RX_ZX=+2137`、`new_files=28`、`unref=0`、4 条架构防退化硬门禁全 `0`、`prot_empty=True`、`diff_check=ok`、`serve_procs=0`）
- **自编译对照（`ReleaseSmall -Dgenerated-partitions=4`）**：
    - 三阶段对照：`stage2 == stage3` 逐字节一致（`a08316cd...`）；随后合入 `blake3.zig` 修复并刷新 `wave-stage2` 确认 `S1 == S2` 逐字节一致（`ea4a6db81a21f16993a0ee1fd386eb108afafb65ddaf79db341c0f87cc536e6e`）。
- **包级与全套件测试回归（全部于最终源改动 `blake3.zig` 之后实测通过）**：
    - `packages/compiler` `zig build test -Doptimize=ReleaseSafe -Dgenerated-partitions=4`：**`28/28 steps succeeded; 379/379 tests passed`**
    - `packages/cli` `zig build install test -Doptimize=ReleaseSafe -Dgenerated-partitions=4`：**`105/105 steps succeeded; 35/35 tests passed`**
    - `packages/test` `ReleaseSmall -Dgenerated-partitions=4` 18 项回归套件（`test-gateway`, `test-application-json-gateway`, `test-types-sharding`, `test-hardware-resources`, `test-verification`, `test-verification-resources`, `test-standard-resources`, `test-url-api`, `test-url-api-resources`, `test-application-json`, `test-application-json-output`, `test-process-stdio`, `test-wasm-protocol`, `test-app-protocol`, `test-json-integer`, `test-json-enum`, `test-napi-protocol`, `test-napi-bindings`）：**`380/380 steps succeeded; 9100/9100 tests passed`**（`0 fail, 0 skipped`）

---

## 3. 下一会话执行指令（严格对照 `docs/todos_diagnosis.md`）

1. **Swarm 编排模式**：`CODEX_DELEGATION=off`，先读 `skills/swarm-orchestrator/SKILL.md`，用 `swarm(action="models", all=true)` 确认 `gemini-4-neon-medium`，拉起 **3 个 `neon medium` 子执行者**按互不重叠 `--owns` 目录并行推进。
2. **建议下一批次选轨（3 条完全正交轨道，继续收口 Stage 1 与平行无依赖收尾项）**：
    - **轨道 1（推进 `S1-C3` + `S1-B1` 余项）**：`zx/frontend/parser/**` 收敛为 16B `CompactNode` + `extra_data`、补 `.d.zx` 自举解析并物理删除 `packages/compiler/src/zx/frontend/parser.zig`（1,426 行），接入 `core/src/bytes/intern.zig` `StringInterner`，落地 `rx/analysis/project/prepare.zig` `ParsedRxAttrs` 与 `rx/schema.zig` 单次批量校验（OWNS: `packages/compiler/src/{zx/frontend,rx/{schema.zig,analysis/project/prepare.zig}}`, `packages/core/src/bytes/intern*`）。
    - **轨道 2（推进 `S1-C1` + `S1-A2` 延后收口）**：`backends/zig/library.zig` 原生多符号强类型 `pub fn` 导出与逐步淘汰 `facade.rx`/`core/src/facade.zig`，并收口 `genz/src/zx/expression_map.zig` `DenseExprMap` `Table` 门面清理（OWNS: `packages/compiler/src/backends/zig/library*`, `packages/compiler/build/entries.zig`, `packages/core/src/facade.zig`, `packages/genz/src/zx/expression_map.zig`）。
    - **轨道 3（收口 `S3-B2` 异步余项 + 独立标准库/工具链加速二选一，例如 `S3-B2` 异步 N-API + `S4-C2` `packages/std` 零碎片升级，或 `S4-D2`/`S4-D3`）**：严格与轨道 1/2 零文件重叠（OWNS: `packages/napi`, `packages/genz/src/analysis/host/node`, `packages/std/src/{url,querystring,path,zlib,crypto}` 或 `packages/pkgs`/`packages/test`）。
3. **验证与交棒**：
    - 所有 `zig`/`zxc`/`zxc-bootstrap` 命令强制 `export ZXC_RESIDENT_GENERATOR=0`；提交前必过 `audit_wave.py --base HEAD --check-serve`（`AUDIT=PASS`，`MAX_SINGLE <= +50`，`SEED_NET <= 0`，`serve_procs=0`）与 `git diff --check`。
    - 全量提交推送（英文 conventional `feat(...)` commit，严禁含 `Wave`/`wave`），确认工作区干净且无未推送提交后，运行 `python3 skills/codex-executor/scripts/relay_goal_session.py`，核验 `RELAY_STATUS=ok` 与 `NEW_CONVERSATION_ID` 后立即停止。
