# Self-Hosting & Carbon Rectification Execution Handoff

> **Updated**: 2026-12-10 (after Wave 244 = P0 Strict Annotation-Free Lifecycle Model Step B Pilot 3i: eliminated 10 `host/node` / `growth` / `gateway` stale-state reads, cleaned `allocator/wrapped_type.zx`, `artifact/roots/*`, `regular_calls/scan.zx`, `iteration/environment.zx`, `vm/step_scope.zx`, `edge/scan.zx`, and `publication/record.zx` `$in.owner` cascade (`19/20` edited `.zx` files + `publish_members.zx` -> `0`; `reference/scan.zx` cleared `arm_frame_budget`); `w244-stage1` `smoke_stage1.py` **`6.34s / 246 MB / 10.92 MB`** [`STAGE1_SMOKE=PASS`, Run 1 `7.41s / 246 MB`]; 4-manifest `ZXC_CHECK_OWNERSHIP=1` total dropped `171 -> 153` [`main 74->59`, `execution 97->94`, `io 0`, `host 0`; **`-18`** this wave, **`-654 (-81.0%)`** vs `807` baseline]; `packages/compiler` [`test-rx test`], `packages/test` [`test-ownership-contracts test-stores`], and `packages/cli` [`test`] all exited `0`, `REPO_RULES=PASS`, `AUDIT=PASS`; Tier 1 wave retains promoted **`w235-stage2`** on `.zig-cache/.cleanup-keep` line 1)
> **Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w235-stage2/bin/zxc-bootstrap` (`w235-stage2`, `11.03 MB` / `11,568,496 B`, SHA-256 `cc9c6a819d3c3a795b0794832e1f320546a7ce6c21d980cff6a966f5cafc4351`, bitwise `stage2 == stage3` fixpoint verified)
> **Execution Mode**: `CODEX_DELEGATION=off` (Antigravity native coordinator + bounded verification via `scripts/run_bounded.py`; manually started `/goal` session has no 45–60m / 120m / 4-compaction / 1200-step limits and must NOT call `relay_goal_session.py`).

## 1. Current Completion State

- `docs/todos_diagnosis.md`: **ALL STAGES COMPLETE (`100% [x]`)**.
- **`docs/zx_namespace_consolidation_plan.md` (Phase 1 & Phase 2 Complete; Phase 3 Optional/Deferred)**:
    - **`[x]` Phase 1 / Tier 1A (Wave 233)** & **`[x]` Phase 1 / Tier 1B (Wave 234)**: Top-level runtime `zx.*` namespace & `<3-char>_<8-b36>` hashed artifact naming.
    - **`[x]` Phase 2 (Wave 235)**: Store `Request.zx` & `Adapter.zx` internal protocol consolidation.
    - **`[ ]` Phase 3 (Optional / Deferred)**: Tier 3a (`@"zx.constants"` -> `zx.constants`) & Tier 3b file-private helpers.
- `docs/todos_self_hosted.md`:
    - **P0 Strict Annotation-Free Ownership & Lifecycle Model**:
        - **`[x]` Mechanism 1 (Step A Pilots 1–2e-4 + `.omit([...])`)**
        - **`[x]` Mechanism 4 (Step B Pilot 2 / Wave 231 + Wave 232 CLI/census wiring)**: `compiler.loop_copy.analyzeOwnershipConflicts`/`formatConflict`, `zxc check --check-ownership`, and `ZXC_CHECK_OWNERSHIP=1|strict`.
        - **`[ ]` Mechanism 3 (Step A Pilots 3a–3c done; Pilot 3d remaining `ListOperation` loop temporaries)**.
        - **`[~]` Step B Pilot 3 (In Progress — Pilots 3a–3i done, `-81.0%` from baseline, down to `153`)**:
            - Pilot 3a (`Wave 236`): `arm_pool` ancestor subsumption + sliding fallback and `loop_copy` `resolve_slot_expr` / `peel_root` (`807 -> 779`).
            - Pilot 3b (`Wave 237`): 6 `retain*.zx` migrated to explicit `copy(...)` + 5 ownership/reuse fixes (`init_state`, `walk`, `match_return`, `group`, `publish`) dropped census **`779 -> 675`** (`-132` vs baseline).
            - Pilot 3c (`Wave 238`): 9 read-only `.splice(..., [])[1]` chains switched to zero-copy `.slice(...)` + 2 shared-empty-list cleanups dropped census **`675 -> 508`** (`-299` vs baseline).
            - Pilot 3d (`Wave 239`): Canonical container `listType` matching on `!in.context.contents` (`written`) call flow in `uniqueness/flow/body/invocation.zx` dropped census **`508 -> 373`** (`-135` this wave, `-434` vs `807` baseline).
            - Pilot 3e (`Wave 240`): Cleaned 13 `.zx` files (`fingerprint/{block,write_step}`, `commands`, `contracts/{render,initial}`, `visit_input`, `keys`, `plan`, `{map,arena}_runtime/wrapper`, `choice`, `shell_commit`, `normalize_recursive`), driving `host -> 0`, `list.{concat,sort,splice} -> 0`, and total **`373 -> 325`** (`-48`, `-59.7%` vs `807` baseline). Reverted `arena/parameters.zx` after isolating an OOM allocation-failure SEGV (`0x1034c76f9`).
            - Pilot 3f (`Wave 241`): Broke leaf cascades (`base_index`/`prepare`, `normalize`, `fields/sort`, `constants/initialize`, `value_name`, `pop_cursor` + `advance.rx`) and cleared top `.zx` hotspots (`default_val`, `skolem`, `ops/{binary,optional_binary}`, `vm/{step_iter,push_union_arm,step_iter_next}`, `write/table`, `expression_shape`, `dag/binary`, `object_open`) — 18 files all to `0`, dropping total **`325 -> 244`** (`-81`, `-69.8%` vs `807` baseline).
            - Pilot 3g (`Wave 242`): Linearized 8 optional AST/Store/VM chains, broke `types/index/update` cascade (`resolving/host.rx -> 0`), and cleaned 10 builder/VM/codec `.zx` modules — 19 files all to `0`, dropping total **`244 -> 195`** (`-49`, `-75.8%` vs `807` baseline).
            - Pilot 3h (`Wave 243`): Decoupled RX state handoffs (`buffer.rx 3->0`), cleared 13 multi-conflict `.zx` modules (`placeholder`, `dispatch`, `driver`, `keys`, `projection`, `prepare`, `invoke`, `emit_owned`, `plan`, `in_place`, `emit_node`), and fixed `bridge.zig` `@setEvalBranchQuota` for `exportAs` (`PROD_ZIG NET=+1`), dropping total **`195 -> 171`** (`-24`, **`-636` / `-78.8%`** vs `807` baseline; `execution 97 < 100`).
            - Pilot 3i (`Wave 244`): Eliminated 10 `host/node` / `growth` / `gateway` stale-state reads, cleared `allocator/wrapped_type`, `artifact/roots/*`, `regular_calls/scan`, `iteration/environment`, `vm/step_scope`, `edge/scan`, and `publication/record` `$in.owner` cascade (`19/20` edited `.zx` files + `publish_members.zx` -> `0`; `reference/scan.zx` cleared `arm_frame_budget`; `PROD_ZIG NET=0`), dropping total **`171 -> 153`** (`-18`, **`-654` / `-81.0%`** vs `807` baseline; smoke RSS `264 -> 246 MB`).
            - Pilot 3j (Next): Clean the remaining top `.zx` cluster (`reference/scan.zx` `4`, `statements.zx` `3`, `traversal/advance.zx` `3`, `lower/binary.zx` `3`, plus remaining `1`-conflict `.zx` files), decouple remaining `.rx` `$in` / `$in.source` / `$in.frames` cascades (`run.rx` `5`, `next_action.rx` `5`, `analyze_module.rx` `4`, `fulfill_call_body.rx` `4`, `finish.rx` `3`, `declarations.rx` `3`, `apply_seq.rx` `3`, `workflow/execute/advance.rx` `3`, and `2`-conflict `.rx` files), and root-cause `arena/parameters.zx` OOM SEGV (`0x1034c76f9`), then drive census to `0` before promoting implicit COW to hard compile error & retiring `zx_weaken`.
    - **Queued Feature Plans Registered in `docs/todos_self_hosted.md`** (start only after P0 Step B finishes): `docs/zx_ergonomics_and_builtin_properties_plan.md`, `docs/zx_integer_widening_plan.md`, & `docs/zx_private_helpers_and_walk_plan.md`.
    - Checked `[x]` in `SH2-E`: `packages/genz/src/zx/{loop_copy,string_append,map_runtime}.zig`.
    - Checked `[x]` in `SH4-D` & `SH4-E`: `packages/compiler/src/rx/analysis/inference/` is **100% `.zig`-free**.

## 2. Wave 244 Summary & Verified Metrics

- **Scope (`PROD_ZIG NET=0`, 20 `.zx` files)**:
    - `publication/record.zx` (`copyNames(owner.namespace)` broke `publish_members.zx` cascade `->0`), `rx/dependency_graph/edge/scan.zx` (non-optional `TreeStep`), `rx/dependency_graph/reference/scan.zx` (cleared `arm_frame_budget`; 4 `facts`/`events` conflicts left for next wave), `artifact/roots/{body,function,native}_root.zx`, `regular_calls/scan.zx`, `iteration/environment.zx`, `vm/step_scope.zx` (all `->0`).
    - `allocator/wrapped_type.zx`, `host/node/task/execute_request.zx`, `self_binding.zx`, `context/cleanup.zx`, `context/close.zx`, `task/complete/{queue,prepare}.zx`, `enqueue/input.zx`, `runner/finalize.zx`, `growth/declarations/slice_type.zx`, `gateway/http/head_headers.zx` (all `->0`).
- **Verified Smoke, Census & Tests (`w244-stage1`, Tier 1 fast-iteration wave)**:
    - `smoke_stage1.py` (`main.json`): Run 1 **`7.41s / 246 MB / 10.92 MB`**, Run 2 **`6.34s / 246 MB / 10.92 MB`** (`STAGE1_SMOKE=PASS`).
    - `ZXC_CHECK_OWNERSHIP=1`: Total **`153`** (`main 59`, `execution 94`, `io 0`, `host 0`; `-18` vs W243, **`-654 (-81.0%)`** vs `807` baseline). OPS: `mutating call 136`, `list.push 8`, `list update 8`, `list.pop 1`. Reasons: `subsequent_ref 92`, `borrowed_input 28`, `shared_storage 28`, `loop_capture 5`.
    - Targeted tests (`-Dstage0=w244-stage1`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`): `packages/compiler` (`test-rx test`), `packages/test` (`test-ownership-contracts test-stores`), and `packages/cli` (`test`) all passed (exit `0`); `REPO_RULES=PASS`, `AUDIT=PASS`.

## 3. Next Wave Priority (Wave 245)

1. **P0 Strict Annotation-Free Lifecycle Model — Step B Pilot 3j (Remaining Multi-Conflict `.zx` Files, `.rx` `$in` / `$in.frames` Cascades & `arena/parameters.zx` OOM Root-Cause)**:
    - Target remaining top `.zx` files (`reference/scan.zx` `4`, `statements.zx` `3`, `traversal/advance.zx` `3`, `lower/binary.zx` `3`, plus remaining `1`-conflict `.zx` files) and `.rx` cascades (`run.rx` `5`, `next_action.rx` `5`, `analyze_module.rx` `4`, `fulfill_call_body.rx` `4`, `finish.rx` `3`, `declarations.rx` `3`, `apply_seq.rx` `3`, `workflow/execute/advance.rx` `3`, plus `2`-conflict `.rx` files).
    - Root-cause `arena/parameters.zx` (`4`) OOM SEGV (`0x1034c76f9`) in isolation before landing.

## 4. 后续排期 / Next Stage Queue

- **`docs/zx_ergonomics_and_builtin_properties_plan.md`**（ZX/RX 表达力优化、零成本内建快捷属性、灵活换行、`zxc lint` 快捷属性检测与全仓存量改造 — **严禁在当前 ABI/Ownership/性能波中提前夹带本方案新功能，必须待当前计划全部完成并验收收口后立即完整阅读该方案并严格按分波顺序顺延推进**）：
    - **Wave A（零新 IR 核心波）**：实现二元组 `.value`/`.part`、数组/字符串/元组 `.first`~`.sixth`/`.last`/`.last(n)`（默认方案 A：1-based 倒数单元素 `T?`）、`pick`/`omit` 连续参数兼容期、零新 IR 核心快捷属性（含 `.isNull`/`.isNotNull` 流敏感收窄），以及 E5 函数参数/对象/数组灵活换行规则（单项不换行、`≤3` 项且不超 90 列不换行、`≥4` 项纵向多行；注意 `tag_input.zx` 的 XML 标签多行标记迁移）。
    - **Wave B（内建一元原语波 + 晋升引导器）**：引入统一内建一元原语补齐剩余零成本属性（`.toU64`/`.tryU32`/位指令/浮点数学/字符串 `.bytes`/`.trimmed`/`.isBlank`/枚举 `.ordinal`/`.name` 等），过 `smoke_stage1.py` 默认红线并执行 Tier 2 三阶段固定点自编译，晋升新 `stage2` 引导器作为 `stage0`。
    - **Wave C（`pick`/`omit` 收口 + E6 快捷属性 Lint 上线 + 规范更新）**：基于新 `stage0` 完成全仓 `.pick([...])`/`.omit([...])` 连续参数切换并移除旧数组兼容，落地 E6 语法级 + 语义级快捷属性 lint 检测规则（严守零误报边界），同步更新 `packages/skills/rx/编码约定.md`、`rules/RX开发约定.md`、`rules/代码规范.md`。
    - **Wave D1 / D2（全仓存量代码分包改造 + 默认硬门禁清零）**：分包改造现有源码使用新快捷属性、清理多余 `std:*` 导入、统一 `zxc fmt --write` 落地新灵活换行，最终将快捷属性 lint 升为 `zxc lint` 默认硬门禁并全仓清零告警。
    - 全程遵守 `WAY.md` 先试点再扩面与 `AGENTS.md` 全部验收门禁（`smoke_stage1.py`、`audit_wave.py`、`check_repo_rules.py`、相关测试套件与交接文档同步更新）。
- **`docs/zx_integer_widening_plan.md`**（ZX 整数无损隐式拓宽：`u8/u16/u32 → u64`、`u32/i32 → i64` 等在 coercion 位置与二元运算中自动拓宽，新增单一 `UnaryOperator.Widen` + genz 结构化 `@as` 生成，类型驱动 `redundant-widen` 语义 lint 清理存量约 5,800 处 `integers.widen*` 并最终退役 `std:integer` 拓宽函数；变窄保持显式 `integers.narrow*` — 已登记至 `todos_self_hosted.md`「语言能力补齐专项」，**由 `/goal` 主控按该方案 §6/§7 自行排期**）：
    - **排期建议**：当前 P0 Step B 收口 → ergonomics Wave A → 本方案 Phase 1 试点 + Phase 2 二元统一（两个 Tier 1 功能波）→ 与 ergonomics Wave B **合并同一次 Tier 2** 晋升新 `stage0` → ergonomics Wave C → 本方案语义 lint + 分包存量清理与 ergonomics Wave D1/D2 同步推进。
    - **启动前须先修订** `docs/zx_ergonomics_and_builtin_properties_plan.md` 中被本方案取代的条目（`.toU64`/`.toI64`、`IntWiden*`、`integers.widen*` → `.toU64` 存量改造，详见本方案 §7）。
    - **硬约束**：新 `stage0` 晋升前自举源码（`compiler`/`genz`/`core`/`lint`/`cli`）严禁使用隐式拓宽；存量清理严禁正则硬删（算术内部 `widen` 改变运算位宽，须由类型驱动判定）；严禁与 P0 Ownership / ABI / 性能波混入同一未提交工作树。
- **`docs/zx_private_helpers_and_walk_plan.md`**（用户 2026-12-10 拍板：保留“短 helper 留在所属文件内”规范并**允许 ZX 不导出的文件内私有纯函数**（文件内调用无环）；**不改零递归宪法**，新增内建结构化遍历原语 `walk`，由编译器合成显式栈（B-1 零新 IR，复用 `loop` 的 Iteration IR）取代全仓 495 个 `Phase`/`Action` 手写帧栈状态机 — 已登记至 `todos_self_hosted.md`「语言能力补齐专项」，**由 `/goal` 主控按该方案 §2/§5 自行排期**）：
    - **排期建议**：整数拓宽 Phase 1/2 之后依次做 A-1 私有函数、B-1 `walk`（各占一个 Tier 1 功能波）→ 与 ergonomics Wave B、整数拓宽**合并同一次 Tier 2** 晋升新 `stage0` → A-2/B-2 各自单目录试点（推荐 `rx/analysis/program/statements/traversal` 与 `zx/analysis/analyzer/statements/traversal`）→ 逐目录扩面。
    - **硬约束**：新 `stage0` 晋升前自举源码严禁使用这两项能力；私有函数存量吸收只限模块图入度 = 1 的单一消费者 helper，严禁机械拼文件；`walk` 迁移按完整状态机目录端到端删除旧帧栈、枚举与文件，不留双轨，`ZXC_CHECK_OWNERSHIP` 计数不得增加；落地后同步修订 `zx_design_doc.md` §3.1/§14.4/§15、`deepthink_optimization.md` 宪法措辞（“一文件一公开函数”）与 skills 文档。
- **`docs/zx_union_switch_literals_find_plan.md`**（用户 2026-12-10 确认的三项低风险语言能力补齐，不新增 RX 标签/属性：**C1** RX `Switch on` 标签联合 + 沿用 `Case value={联合.变体}` + `$in.变体名` 流敏感收窄访问载荷（不引入 `as`）+ RX 值白名单放行 `联合.变体(值)` 构造，消除约 430 个 `unwrap_*`/`wrap_*`/`request_op` 胶水文件；**C2** 字符字面量 `'a'`（`u8`）、字节串字面量 `b"..."`、包含式区间模式、`switch case` 常量模式、string → `u8[]` 零拷贝视图；**C3** `find`/`findIndex`/`indexOf`/`includes`；**Part D** 推广已有能力（点路径展开、string `==`、`scalar_*` 常量）— 已登记至 `todos_self_hosted.md`「语言能力补齐专项」，**由 `/goal` 主控按该方案 §6 自行排期**）：
    - **排期建议**：整数拓宽 Phase 1/2 之后、私有函数 A-1 之前，依次做 C1 → C2 → C3（各占一个 Tier 1 功能波）→ 并入合并 Tier 2 晋升新 `stage0` → 按目录错开推进存量迁移（C1 先试点 `genz/src/analysis/facade/dispatch_lowering.rx`）；Part D 使用现有能力，可随对应包改造顺带进行。
    - **硬约束**：C1–C3 在新 `stage0` 晋升前严禁用于自举源码；存量改写一律由语义 lint 识别 + span 级结构化改写，严禁正则；C2 区间模式落地时同步修订 `zx_match设计.md`（取代“不采纳区间”旧结论）。
    - **C3 增补（用户 2026-12-10 选定方案 A）**：新增 `xs.append(v)` → `[T[], u32]`（返回追加前长度作为新行 id，溢出抛 `TableFull`，严禁宿主重映射为 OOM），晋升后由语义 lint 将 515 处 `integers.narrow(xs.length)` + 追加配对改写为 `append`。
- **`docs/zx_low_hanging_cleanup_plan.md`**（用户 2026-12-10 确认的低垂果实清理，**不需要新 `stage0`**，可在任意两波之间插入；与 P0 / ABI / 性能波分离）：
    - **波 1（机械清理）**：F2 删除 25 组 26 个内容完全相同的重复文件；F3 清理 31 处字面量转换 `integers.narrow(0)` 等与 27 处窄宽来回转换；G1 用已有的 `.with(i, v)` 替换约 75 处 `splice(i, 1, [v])[0]`；G2 `std:bytes` 新增 `readU16` 与原生端序读取，去掉 6 个列/行读取热点里的运行时 `os.endianness() == "LE"` 字符串比较。
    - **波 2（单独归因）**：F1 用内建 `Map`/`Set` 替换 24 个模块私有的线性探测哈希表（保留 `core` 共享驻留池）；先试点 `hardware/construction/dag` 与 `pkgs/workspace/edges`，`genz/uniqueness` 热路径表最后单独测性能，如果更慢就保留并写明理由。
    - **波 3（2026-12-10 第三轮审计增补，构建层/宿主/工具）**：H1 模块说明符注册表改为“前缀约定 + 例外表”（`source_packages.zig` 212 条中 195 条恒等映射，预计删约 195 行生产 Zig；生成器若需新增前缀回退解析，则删条目要等新 `stage0`）；H3 把 57 处宿主 `IntegerOverflow → OutOfMemory` 改为独立错误，并在 `check_repo_rules.py` 中禁止新增；H4 基于编译器模块图输出存量未引用文件/导出符号报告（先 warning，清零后把 `unref` 扩展到全量）；H5 冗余布尔写法（34 处 `== true/false`、4 处 `? true : false`，只针对非可选 `bool`）并入波 1。
- **`docs/zx_package_root_imports_plan.md`**（第三轮审计 H2，用户 2026-12-10 确认：用包根别名 `@/` 替代 ≥3 层相对导入，`genz` 6,748 处、`compiler` 1,494 处、`cli` 202 处、`lint` 10 处；先确认多包自举构建中 `@/` 是否等于当前包源码根，不是就补齐，此时自举源码使用 `@/` 要等新 `stage0` 晋升）：
    - **排期建议**：**排在私有函数吸收 A-2、`walk` 迁移 B-2、低垂清理 F2 重复文件合并之前**，减少后续搬迁文件时的连锁 import 改写；按 `genz` → `compiler` → `cli` → `lint` 分包机械改写，生成物逐字节不变。
