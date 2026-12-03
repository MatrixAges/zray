# DeepThink 与 Carbon 整改及自举接力交接文档（HANDOFF）

## 1. 当前基线与执行模式

- **基线状态**：`docs/deepthink_optimization.md` 全部整改与 Tier-2 清缓存全量验收已完成（`d6eca0b6d` / `ab30a0909`），**`docs/carbon_diagnosis.md` 阶段 0（Stage 0：零 ABI 破坏的 P0 正确性漏洞与构建守护止血）已在本波全部完成并通过验证**。
- **总目标链路（按 [docs/user_request.jsonl](../user_request.jsonl) 严格顺序推进）**：
    1. **DeepThink 整改（[docs/deepthink_optimization.md](../deepthink_optimization.md)）**：**已完成**（`packages/{compiler,genz}/src/*.store.rx = 0`、`packages/{compiler,genz,core,lint}/src/*seed*.zig = 0`、`entries.zig = 25` 入口、`addSubtree = 0`、冷 `main` 峰值 RSS `~540.7 MiB <= 550 MiB`；后续各波严禁破坏上述不变量）。
    2. **Carbon 诊断整改（[docs/carbon_diagnosis.md](../carbon_diagnosis.md) §9.2–§9.3）**：**Stage 0 已完成**；下一波起按拓扑顺序推进 **Stage 1 → Stage 2 → Stage 3 → Stage 4**（若某阶段跨度大可按子系统拆为多个独立可交付波次，严守三阶段自编译安全）。
    3. **继续大波次 Zig → RX/ZX 自举迁移**：待 `docs/carbon_diagnosis.md` 全部整改完成并通过 Tier-2 三阶段逐字节对照刷新引导器后，恢复大波次核心自举迁移与 `audit_wave.py --base HEAD --wave-gate --check-serve`（`AUDIT=PASS POW=PASS`）门禁，直至终局自举完结。
- **调度模式**：`CODEX_DELEGATION=on`、`CODEX_SPEED_TIER=ultrafast`、`CODEX_CONCURRENT=6`（按 [ORCHESTRATOR.md](../../skills/codex-executor/ORCHESTRATOR.md) / [SKILL.md](../../skills/codex-executor/SKILL.md) / [RULES.md](../../skills/codex-executor/RULES.md) 委托本机 Codex 执行；禁止调用 `swarm`）。
- **接力节律**：每会话固定负责 **1 波**；完成本波验收、覆写更新本 `HANDOFF.md`、全量提交推送、清理临时产物并确认工作区干净且 `0` `--serve` 残留后，执行 `python3 skills/codex-executor/scripts/relay_goal_session.py` 自动开启下一 `/goal` 会话并立即停止。
- **固定引导器（Stage 0）**：`.zig-cache/verification-tmp/deepthink-final-stage2/bin/zxc-bootstrap`
    - SHA-256：`d75f59a40eff08cdbe465b07c36f0b2e63bf76b244087f2fbc77c7464278a94f`
    - 已在 `.zig-cache/.cleanup-keep` 登记保留（在涉及生成 ABI 变更的里程碑波通过三阶段逐字节一致性校验前保持不变；运行任何构建/测试命令前必须显式设置 `export ZXC_RESIDENT_GENERATOR=0`）。

---

## 2. Carbon Stage 0 完成项与验收记录

### 2.1 本波落地内容（跨 `packages/{core,std,compiler,genz,cli,napi}`）

1. **底座数据结构、对齐与跨分区错误 ABI 修复（`packages/core`、`packages/std`）**：
    - `core/src/integer/map/remove.zx`：无墓碑后移删除，消除墓碑累积导致的 $O(N)$ 探测退化；删除未引用的 `core/src/refinement.zig`（`-208` 行）。
    - `core/src/memory/arena.zig`：统一 `.@"16"` 对齐并加固慢路径跨块推进；`rows.zig` 补齐受检算术与 `stride == 0` 保护；`atomic_rows.zig` 读内存序加固为 `.acquire`；`columns.zig` `own()` 补齐深层切片克隆与 OOM 逆序回滚。
    - `core/src/memory/column_transfer.zig` + `genz/src/node/import_payloads.zig`：移除 `LengthSlot` 私有布局耦合改为 `length: *usize` 与 `alignedItems`，并将 `StorageOps.grow` 函数指针签名从 `std.mem.Allocator.Error!void` 改为 `bool`（消除跨 `-Dgenerated-partitions` `.o` 编译单元传递 Zig 错误集标签导致 `OutOfMemory` 被误解码为 `IndexOutOfBounds` 的 ABI 缺陷）。
    - `core/src/utf8.zig` + `std/src/bytes/fast.zig` + `std/src/encoding.zig` + `std/src/fs/directories.zig`：补齐 32B SIMD UTF-8 有效性/码点边界校验并在构造边界闭合；`std/src/child_process/batch.zig` 改为流式并发读取消除管道缓冲死锁。
2. **形式化验证 Soundness、Zig Printer 转义与 ANF 单次求值（`packages/compiler`、`packages/genz`）**：
    - `verification/execution/program/walk_body.rx`：修复非 `void` 落空路径漏检；`verification/solver/*` 惰性化反例证据 JSON 构造；`verification/root.zig` 修复 `runBlock` / `Expression.execute` 循环内复用栈局部缓冲导致 `$in.reply` 悬垂覆写 `.smt2` 项的缺陷，并在 `contracts/*`、`execution/parallel/*`、`execution/expression/*` 全链路透传刷新后的 `table` / `definitions`。
    - `genz/src/printer/*`：补齐 Zig 全保留字与任意位宽整数原语类型（`i0..u65535`、`c_int` 等）安全转义。
    - `genz/src/analysis/state/conversion/*`：落地复合操作数 ANF 临时绑定（`bind_operand.zx` / `absent_origin.zx` / `operand_rows.zx`），消除重复展开副作用并处理缺省 `zx_origin`。
3. **并发唯一性、常驻守护进程、原子缓存与宿主加固（`packages/genz`、`packages/compiler`、`packages/cli`、`packages/napi`）**：
    - `genz/src/zx/*` 与 `cli/src/*`：将并发路径中的 `page_allocator` 统一切换至 `workspace` / `smp_allocator`；`uniqueness` `Level = packed struct(u8)` 使用 `.release` 内存序并增加 `in_ring` 入队去重。
    - `compiler/build/resident/*`：补齐 `.lock` `flock` 单例锁、`SO_RCVTIMEO`/`SO_SNDTIMEO` 套接字超时（`socket_io.zig`）、唤醒管道与 `active` 双态超时看门狗；`backends/zig/cache.zig` 升级为 256 分片子目录原子临时文件 `rename`。
    - `napi/src/*`：补齐 `UnsupportedNodeType` 诊断与 `smp_allocator` 切换。

### 2.2 本波最终编辑后实测验收结果

- **代码静态检查与门禁审计**：
    - `zig ast-check`：`67` 个非删除 `.zig` 文件全部通过（`AST_CHECK_OK=67`）
    - `zxc fmt --check` & `zxc lint`：`44` 个 `.zx`/`.rx` + `3` 个 `.d.zx` 全部通过（`FMT_LINT_OK=44`、`DZX_FMT_LINT_OK=3`）
    - `git diff --check`：零空白/格式异常
    - `python3 skills/codex-executor/scripts/audit_wave.py --base HEAD --check-serve`：`AUDIT=PASS GATE=pass`、`MAX_SINGLE=+50 (CAP<=50)`、`SEED_NET=+0`、`unref=0`、`micro_wrap=0`、`ptrCast=-1`、`bad_mem=0`、`zig_imp=0`、`std_opaque=0`、`commit_fn=+0`、`cg_store=+0`、`op_switch=+0`、`entries=+0`、`prot_empty=True`、`serve_procs=0`
- **自编译与各包构建测试（`export ZXC_RESIDENT_GENERATOR=0`，`-Dgenerated-partitions=4`）**：
    - `packages/compiler` `bootstrap-stage`（`deepthink-final-stage2 -> stage1-c0`）：`24/24 steps succeeded`
    - `packages/compiler` `zig build test -Doptimize=ReleaseSafe`：`28/28 steps succeeded; 379/379 tests passed`
    - `packages/compiler` `bootstrap-stage`（`stage1-c0 -> stage2-c0`）：`24/24 steps succeeded`
    - `packages/pkgs` `zig build -Doptimize=ReleaseSafe -Dstage0=stage2-c0`：`7/7 steps succeeded`
    - `packages/cli` `zig build` & `zig build test`（`-Doptimize=ReleaseSafe -Dstage0=stage1-c0`）：构建 `69/69 steps succeeded`；测试 `99/99 steps succeeded; 35/35 tests passed`
    - `packages/test`（`-Doptimize=ReleaseSmall -Dstage0=stage1-c0 -j2`）：
        - `test-native-declarations test-child-input test-process-context test-verification-resources test-native-references-exports test-function-analysis`：`154/154 steps succeeded; 266/266 tests passed`
        - `test-standard-resources`：`276/276 steps succeeded; 2961/2961 tests passed`
    - `packages/test`（`-Doptimize=ReleaseSafe -Dstage0=stage1-c0 -j2`）：
        - `test-verification test-public-verification test-enum-verification test-url-host test-url-parser test-url-idna test-url-primitives test-url-nfc test-url-punycode test-url-api-resources test-url-file test-standard-fs test-child-process test-process-stdio test-http`：`186/186 steps succeeded; 2651/2651 tests passed`
        - `test-napi-protocol test-napi-bindings test-u64-map test-bytes-index test-tagged-union test-typed-try test-rx-state-app test-rx-store-paths test-persistent-cache`：`199/199 steps succeeded`（含 `561` N-API protocol、`91` N-API async、`64` N-API bindings、`8` RX native Store、`16` RX Store paths、`5` persistent cache 全部通过）
    - **已知工具链注意事项**：Zig `0.17.1` macOS 在 `-Odebug` / `-Osafe` 下编译直接链接完整 `compiler` 模块的 `packages/test` 测试目标（如 `compile-child-input`、`compile-process-context`、`test-native-declarations`）会触发 Zig 编译器自身线程 SEGV，此类目标统一使用 `-Doptimize=ReleaseSmall` 验证。

---

## 3. 下一会话执行计划：Carbon 整改 Stage 1（编译流水线去瓶颈，P1）

请新会话首先阅读 [docs/carbon_diagnosis.md](../carbon_diagnosis.md) **§9.3「2. 阶段 1：编译流水线去瓶颈」** 及对应正文章节（核对当前源码实况，确认哪些子项已在 DeepThink 阶段部分落地、哪些仍待根治，避免重复造轮子），按子系统正交边界拆分为 3–5 个并发 Codex worker（`CODEX_SPEED_TIER=ultrafast`）推进：

1. **轨道 A — 多符号原生库导出与 64 桶 AST 直出类型分片（`compiler/src/backends/zig/library.zig` + 类型分片管线）**：
    - 在 `library.zig` 支持单库直接生成多符号 `pub fn` 导出，逐步淘汰 50 字段巨型门面请求/响应包装结构体（注意保持 `stage0 -> stage1 -> stage2` 跨阶段引导兼容：若改变 bootstrap 门面调用协议，须保留过渡适配或分两步切换引导器）。
    - 核查当前 `types.zig` / `type_shards` 生成链路：用 Canonical Layout 去重 + 64 桶 AST 直出按需导入替代生成后再文本重解析的 `type_shards/source/parse.zx` 与全量重导出总表。
2. **轨道 B — `genz` 节点存储直连、稠密世代映射与单缓冲流式 `Printer`（`packages/genz`）**：
    - 消除 `Storage.append` / `appendDirect` 逐节点新建 `ArenaAllocator` + 跨门面往返的低效路径，改为预留容量直连写入；
    - 引入 `DenseExprMap` 世代数组替代热路径稀疏表重复清零/分配；
    - 将 `Printer` 升级为单缓冲流式输出（减少 `chunks: [][]const u8` 二次切片测量与拼接开销）。
3. **轨道 C — 前端驻留哈希索引、零拷贝只读 `.splice`、RX 合一加速与 `ZXCM` 二进制语义缓存（`packages/compiler`、`packages/genz`）**：
    - 为 `TypeTable` 建立结构哈希桶索引 + `StringInterner` 标识符驻留，消除 $O(T^2)$ 线性查重；
    - 在 `genz` 中将仅读取切片结果（`.splice(start, count, [])[1]`）降级为零拷贝子切片视图，避免整列克隆；
    - 将 RX 类型合一并查集升级为路径折半（Path Halving）+ 轮次戳（Epoch）环检测 + Watchlist；
    - 推进 8B 对齐 `ZXCM` 二进制语义缓存并放开带库场景的语义缓存复用。

### 验收与交棒要求

- 若 Stage 1 内容跨度超过单波舒适容量，优先在本波完整闭环其中 **2–3 个端到端高收益子系统**（严禁半成品留置），并在更新 `HANDOFF.md` 时精确列出 Stage 1 已完成子项与剩余子项（或进入 Stage 2）。
- 若本波改动影响生成 Zig ABI / 分区协议，必须跑通 `stage0 -> stage1 -> stage2 -> stage3`（`stage2 == stage3`）后再切换 `.zig-cache/.cleanup-keep` 中的固定引导器；否则保持 `deepthink-final-stage2` 引导器并完成 `stage1` / `stage2` 自编译与关联包回归测试。
- 收口必过 `audit_wave.py --base HEAD --check-serve`（`AUDIT=PASS`，`MAX_SINGLE <= +50`，`SEED_NET <= 0`，`serve_procs=0`）与 `git diff --check`，全量提交推送（英文 conventional commit，**严禁出现 `Wave`/`wave` 字样**），调用 `python3 skills/codex-executor/scripts/relay_goal_session.py` 核验 `RELAY_STATUS=ok` 后立即停止。
