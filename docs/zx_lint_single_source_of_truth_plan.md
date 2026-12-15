# 工具链功能与规则单一事实源收敛方案（`H-lint-ssot`）

> **目标读者**：`/goal` 主控与执行者  
> **创建日期**：2026-12-14  
> **用户决策来源（2026-12-14 确认）**：
>
> 1. 所有 zray/ZX/RX 语言、lint、未引用/死代码分析、格式化、文件名/微包装/权限边界等功能和规则限制，必须统一收敛到 `zxc` 自身实现并作为唯一事实源；
> 2. 严禁在 `scripts/check_repo_rules.py`、`audit_wave.py`、`format.mjs` 或任何 Python/Node 外部脚本中平行复刻或代劳 `zxc` 自身功能（双实现必然产生不同步与漂移）；
> 3. 补齐 `zxc` 本体缺口并按 `H-lint-ssot-1` → `H-lint-ssot-4` 逐项移除全部对应外部脚本与平行正则副本，仅保留薄委托调用；
> 4. 格式化 `.zx`/`.rx` 统一由 `zxc format` 完成，正式将 CLI 子命令由 `zxc fmt` 统一更名为 `zxc format` 并移除 `zxc fmt`（同步迁移全部测试、文档与脚本）；
> 5. 合理留在外部脚本的构建/进程编排、非 zray 治理、CI/性能采样脚本以及编译器内部离线代码生成脚本（如 `generate_keywords.py`）均无需 `zxc` 支持。  
>    **登记位置**：[todos_self_hosted.md](todos_self_hosted.md) · [HANDOFF.md](自举执行计划/HANDOFF.md) · [AGENTS.md](../AGENTS.md) · [代码规范](../rules/代码规范.md) · [user_request.log](user_request.log)

---

## 1. 全仓外部脚本越权代劳 `zxc` 功能盘点（11 项全清单）

### 1.1 `scripts/check_repo_rules.py` 中 6 组平行 Python 规则（约 530 行）

| 平行 Python 实现                                                                                                                | Python 源码位置                                         | `zxc` 本体唯一事实源                                                                                  | 现状与同步风险                                                        |
| :------------------------------------------------------------------------------------------------------------------------------ | :------------------------------------------------------ | :---------------------------------------------------------------------------------------------------- | :-------------------------------------------------------------------- |
| **`check_core_barrel_rules`** + `_barrel_*` / `_extract_zx_header_specs` / `BARREL_HEADER_SPEC_RE` / `RX_ATTR_STRING_RE`        | `scripts/check_repo_rules.py:106-110, 639-830`（~200L） | `packages/lint/src/imports/barrel/` + `packages/cli/src/cli/lint/source.zig:81-393`                   | Python 用正则+字符串状态机复刻 6 条 barrel 规则，已出现多处语义漂移   |
| **`check_core_no_comments`** + `_scan_zx_code_comment` / `find_first_zx_comment` / `find_first_rx_comment` / `_locate_line_col` | `scripts/check_repo_rules.py:364-478, 833-852`（~135L） | `packages/lint/src/comments/` + `packages/cli/src/cli/lint/source/comment_diagnostic.zx`              | Python 维护独立的 ZX/RX 词法扫描器，与 `zxc lint --no-comments` 重复  |
| **`check_core_no_byte_strings`** + `_scan_zx_byte_string` / `find_first_zx_byte_string` / `find_first_rx_byte_string`           | `scripts/check_repo_rules.py:480-609`（~130L）          | `zxc` 词法/语法器已在 `H-B2` 彻底移除 `ByteString` 语法                                               | `zxc` 解析已直接拒绝 `b"..."`，Python 扫描器完全冗余                  |
| **`check_core_zx_line_limit`** + `count_physical_lines` / `CORE_MAX_ZX_LINES`                                                   | `scripts/check_repo_rules.py:46, 612-636`（~26L）       | `packages/cli/src/cli/lint/source/length_diagnostic.zx` + `const.zx`（`default_maximum_lines = 360`） | Python 硬编码 `360` 且豁免范围与 `zxc lint` 不一致                    |
| **`check_dzx_declaration_order`**                                                                                               | `scripts/check_repo_rules.py:197-214`（~18L）           | `packages/compiler/src/zx/frontend/parser/native/header/start.zx:36-55`                               | Python 仅用前缀匹配 `export declare function`，既不完整又与前端重复   |
| **`check_store_contract_mixing`** + `RX_STORE_TAG_RE` / `RX_CALL_FN_RE` / `ZX_CONTRACT_RE`                                      | `scripts/check_repo_rules.py:102-104, 284-304`（~21L）  | `zxc build` / `zxc lint --semantic` 编译器语义拒绝                                                    | 编译器自身已拒收且 `S6` 将删除 `<Store>`，Python 正则检查多余且易误判 |

已实证的双实现漂移与 `zxc` 本体缺口：

1. `BARREL_HEADER_SPEC_RE`（`scripts/check_repo_rules.py:106-109`）漏检 `import foo, { bar } from "..."` 与 `export * as ns from "..."`，且面对多行模板/字符串内列首文本存在误报风险。
2. `check_core_zx_line_limit`（`scripts/check_repo_rules.py:625`）豁免 `.d.zx`，而 `zxc lint`（`formatted.rx` → `length_diagnostic.zx`）对所有非 `.rx` 文件（含 `.d.zx`）统一执行 360 行上限校验（当前全仓最长 `.d.zx` 仅 242 行）。
3. `check_dzx_declaration_order` 仅识别 `export declare function`，漏掉 `hook` / `intrinsic` / `capability` / `ref`；同时 `zxc` 前端 `packages/compiler/src/zx/frontend/parser/native/header/start.zx:37-38` 检查了 `functions` / `hooks` / `intrinsics` 但遗漏了 `in.refs.isEmpty`。
4. `zxc lint --semantic` / `--workspace`（`packages/cli/src/cli/lint/semantic.zig:98-106`）仅调用 `Syntax.apply`，未接入 `reportImportDiagnostics`（`packages/cli/src/cli/lint/source.zig:64`），导致与常规 `zxc lint <path>` 行为不一致。
5. `ByteString`（`b"..."`）已在 `H-B2` 物理移除，`check_core_no_byte_strings` 完全冗余。

### 1.2 其余外部脚本越权代劳 `zxc` 功能的 5 类实现

| 代劳类别                                       | 外部脚本位置                                                                                                                                                                                                                    | 现存缺陷与同步漂移                                                                                                                                                                                                                                                                                   | 收敛归宿                                                                                                                                                                                                                           |
| :--------------------------------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | :--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **跨清单 / 工作区未引用检测**                  | `scripts/report_unreferenced.py`（414L：`merge_reports`、`_remap_package_path`、`build_test_entries_manifest`、`format_findings`）+ `skills/codex-executor/scripts/audit_wave.py:225-282` `check_unreferenced_new_rxzx`（~60L） | `lint_options.zx:21-23` 限制 `--report-unreferenced` 仅可用于单项目 `zxc check`；Python 重复拼接与 `unreferenced.zig` 相同的诊断模板，且 `audit_wave.py` 甚至用纯文本子串 `tok in content` 猜测是否未引用                                                                                            | `zxc lint --workspace --report-unreferenced` + `zxc`/`zxc-bootstrap` 原生多清单并集报告；物理 `git rm scripts/report_unreferenced.py` 并删除 `check_unreferenced_new_rxzx`                                                         |
| **纯转发微包装检测（`micro-wrapper`）**        | `skills/codex-executor/scripts/audit_wave.py:285-304` `check_micro_wrappers`（~20L）                                                                                                                                            | 仅靠 `<= 6` 有效行和关键字子串猜测纯转发模块，脱离 AST 极易误判或漏判                                                                                                                                                                                                                                | 移入 `zxc lint` 基于 ZX AST 实现，删除 `check_micro_wrappers`                                                                                                                                                                      |
| **`.zx`/`.rx` 文件名 `snake_case` 与后缀校验** | `scripts/check_repo_rules.py:48, 174-184` `SNAKE_SRC_RE` / `check_file_naming`                                                                                                                                                  | `packages/lint/src/naming/` 只查内部标识符不查文件名；**已实证漂移**：`audit_wave.py:235, 372` 已支持 `.state.zx`，而 `check_repo_rules.py:48` 仍漏掉 `.state.zx`，`S6` 首个 `*.state.zx` 会被直接误杀                                                                                               | `.zx`/`.rx` 文件名规则进 `zxc lint`（含 `.state.zx`），`check_file_naming` 收窄为仅检 `.zig`                                                                                                                                       |
| **`.zx`/`.rx` 格式化包装与钩子**               | `scripts/format.mjs:42-55` + `package.json:28-30`                                                                                                                                                                               | `format.mjs:43` 写死 `if (file.endsWith('.zx')) continue` 导致 `pre-commit` / `pnpm format` 对 `.zx` 完全静默失效；对 `.rx` 找过时 `zig-out/bin/zxc` 并逐文件串行执行再手动写回                                                                                                                      | 正式将 CLI 子命令由 `zxc fmt` 更名为 `zxc format`（移除 `zxc fmt`），从 `format.mjs` 删除所有 `.rx`/`.zx` 分支（仅留 `gpu-code-spacer` 格式化 `.zig`/`.zon`），`package.json` 对 `*.{zx,rx}` 直接调 `zxc format --write`/`--check` |
| **受限能力与越界逃生口子检查**                 | `scripts/check_repo_rules.py:58-72` + `skills/codex-executor/scripts/audit_wave.py:54-79`                                                                                                                                       | 双份脚本各自维护 `BAD_MEM_RE`、`BAD_ZIG_IMP_RE`、`STD_OPAQUE_RE` 正则；当前核心包 RX/ZX 中 `from "zig:"`（0）、`std` `mutable_opaque`（0，且 `S3` 已退役）、`memory.write*`/手动 arena（0），仅 `genz/.../uniqueness/function/{levels/read,updates/pending/load}.zx` 剩 2 处 `memory.loadAtomicCell` | 规则进 `zxc lint` / 编译器（2 处存量临时白名单随 `SH-0` 撤除），物理删除两份脚本中的全部越界正则                                                                                                                                   |

---

## 2. 单一事实源宪法与清晰职责边界

> **永久红线**：凡属 zray/ZX/RX 语言语法、类型、语义、格式化、lint、死代码/未引用分析或包能力边界，**一律仅在 `zxc` 自身实现并作为唯一事实源运行**；严禁在 Python / Node / Shell 外部脚本中平行复刻或文本猜测。合理留在外部脚本的工程治理、构建/进程编排、CI/性能脚本与编译器内部离线代码生成脚本均无需 `zxc` 支持。

| 职责域                                                           | 归属方                                                                                                                                                                                                 | 覆盖内容                                                                                                                                                                                                                                                                                                                             |
| :--------------------------------------------------------------- | :----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | :----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **zray/ZX/RX 语言、Lint、格式化与分析（唯一事实源）**            | **`zxc` 本体**（`packages/{compiler,lint,cli}`）                                                                                                                                                       | 全部 `.zx`/`.d.zx`/`.rx` 词法与语法（`b"..."` 拒绝、`.d.zx` 声明顺序）、`zxc format` 格式化（替代 `zxc fmt`）、注释禁令（`--no-comments`）、360 行上限、6 条 barrel 规则、文件名 `snake_case` 与复后缀、`micro-wrapper`、越界能力/逃生口子、快捷属性/生成器/管道/拓宽/所有权、工作区与多清单 `--report-unreferenced`、Store+契约冲突 |
| **进程看门狗与构建编排（无需 `zxc` 支持）**                      | **`scripts/{run_bounded,smoke_stage1,verify_tier1,clean_build_artifacts}.py`**                                                                                                                         | 硬超时与进程组回收、全局 `flock`、12 GB RSS 看门狗、stage1 耗时/RSS/体积红线、Tier 1 分批调用、`zig-out`/`.zig-cache` 清理                                                                                                                                                                                                           |
| **Git / 文档 / 进程卫生（无需 `zxc` 支持）**                     | **`scripts/check_repo_rules.py`**                                                                                                                                                                      | `check_commit_message_text`、`check_user_request_log`、`check_user_docs_boundary`、`check_readme_local_links`、`check_no_extra_worktrees`、`check_serve_procs`、`git diff --check`                                                                                                                                                   |
| **非 zray 语言规范与内部源码卫生（无需 `zxc` 支持）**            | **`scripts/check_repo_rules.py`** + **`scripts/format.mjs`**                                                                                                                                           | Zig 内嵌 `test` / `std.meta.fields` / `Overflow->OOM` / `.zig` 文件命名、`format.mjs` 仅处理 `.zig`/`.zon`、TS 规范、编译器内部禁止源码拼接模板（`check_compiler_source_templates`）                                                                                                                                                 |
| **自举波 PoW 与防退化统计（无需 `zxc` 支持）**                   | **`skills/codex-executor/scripts/audit_wave.py`**                                                                                                                                                      | 仅保留行数统计、删 Zig 文件数、`*seed*.zig` 冻结、`pub fn commit(` / 操作码 `switch` / `entries.zig` 防增长、受保护目录检查，**零 zray 规则逻辑**                                                                                                                                                                                    |
| **CI 打包、性能采样、会话接力与离线代码生成（无需 `zxc` 支持）** | **`.github/scripts/*`**、`skills/compiler-performance/scripts/*`、`skills/codex-executor/scripts/{relay_goal_session.py,run_codex.sh}`、`packages/compiler/src/zx/frontend/lexer/generate_keywords.py` | CI 打包验证、性能基准/采样、会话接力脚本与编译器内部离线关键字 DFA 生成脚本，合理保留为外部脚本                                                                                                                                                                                                                                      |
| **zray 仓规执行入口**                                            | **`scripts/check_repo_rules.py` / `audit_wave.py` 薄委托**                                                                                                                                             | 直接调用 `zxc lint` 与 `zxc` / `zxc-bootstrap` 原生未引用报告并依据退出码判定                                                                                                                                                                                                                                                        |

---

## 3. 四阶段目标架构与改造细则（`H-lint-ssot-1` → `H-lint-ssot-4`）

### 3.1 `H-lint-ssot-1`：`zxc lint` 规则补齐与全模式统一

1. **Barrel 检查全模式统一**：
    - 抽离 `packages/cli/src/cli/lint/source.zig` 中 `reportImportDiagnostics`（含 `reportZxFilesystemBarrelIssues` 与 `.rx` 属性规则）为共享入口（如独立 `packages/cli/src/cli/lint/barrel.zig`），接入 `packages/cli/src/cli/lint/semantic.zig`，使 `zxc lint --semantic` 与 `--workspace` 在语法检查通过后同样执行 barrel 检查并在违例时返回退出码 1。
    - 在 `packages/test/tests/semantic_lint/barrel_test.ts` 补齐 `--semantic` 与 `--workspace` 正反例（含入口、间接可达子模块违例与只读快照不变性验证）。
2. **`.d.zx` 一致性补齐**：
    - 在 `packages/compiler/src/zx/frontend/parser/native/header/start.zx` 中将 `before_decls` 补齐 `in.refs.isEmpty`，完整覆盖 `function` / `hook` / `intrinsic` / `capability` / `ref` 全部 5 类声明；在 `packages/test/tests/semantic_lint/comments_test.ts` 补充 `.d.zx` 含注释被 `--no-comments` 拒绝的显式回归用例；统一 `.d.zx` 与 `.zx` 共享 360 行上限（与 `formatted.rx` / `length_diagnostic.zx` 现状一致）。
3. **`.zx`/`.rx` 文件名 `snake_case` 与合法后缀进 `zxc lint`**：
    - 在 `zxc lint` 文件入口校验 `.zx`/`.rx` 文件名符合 `snake_case` 且仅允许 `.d.zx`、`.state.zx`、`.store.rx`、`.gateway.rx`、`.entry.rx`（豁免 `labels/` 目录 PascalCase 文件名），补齐单测与 CLI E2E 测试。
4. **`micro-wrapper` 纯转发检测进 `zxc lint`**：
    - 基于 ZX AST 检测默认导出函数体仅为单条无分支/无循环透传 `return fn(...)` 的纯转发模块（豁免 `index.zx`、`model.zx`、`const.zx`、`types.zx`、`.d.zx`、`*.state.zx`），在全仓 7 核心包实测零误报后上线并补充正反例测试。
5. **越界逃生口子与受限能力规则进 `zxc lint` / 编译器**：
    - 在 `zxc lint`（与编译器语义校验对齐）拦截非特权包 `from "zig:"`、RX `<Call fn="memory.*">`、ZX 直接内存写/手动 arena/原子原语（`memory.write*`/`copyBytes`/`fill*`/`selectAllocator`/`resetArena*`/`releaseArena`/`rewindScratch*`/`bytes.loadAtomic` 等）及 `packages/std` 暴露底层原子原语（`mutable_opaque` 已由 `S3` 编译器彻底拒收）。
    - 对现存最后 2 处 `packages/genz/src/analysis/uniqueness/function/{levels/read,updates/pending/load}.zx` 中的 `memory.loadAtomicCell` 设临时显式路径白名单，待 `SH-0` 清零后彻底撤除白名单。

### 3.2 `H-lint-ssot-2`：跨工作区 / 多清单未引用检测进 `zxc`，移除外部脚本

1. **工作区与多清单原生合并未引用报告**：
    - 放开 `packages/cli/src/arguments/lint_options.zx:21-23` 对 `--report-unreferenced` 的限制，支持 `zxc lint --workspace --report-unreferenced` 在多个 workspace 成员间合并计算可达图并集与导出引用。
    - 在 `zxc` / `zxc-bootstrap` 提供原生多清单并集未引用模式（支持传入多个 `--manifest`、包内路径归一化、`--json` 输出与 `--fail-on-findings` 阻断退出码，唯一复用 `packages/compiler/src/zx/modules/unreferenced.zig` 诊断格式），支撑 `FS-5` 前多清单自举仓全量 `unref == 0` 门禁。
2. **物理删除 `scripts/report_unreferenced.py` 与 `audit_wave.py` 文本猜测**：
    - `git rm scripts/report_unreferenced.py`。
    - 删除 `skills/codex-executor/scripts/audit_wave.py` 中的 `check_unreferenced_new_rxzx`（~60L 纯文本扫描猜测）与 `check_micro_wrappers`（~20L）。
    - 更新 `scripts/check_repo_rules.py` 与 `audit_wave.py` 的 `--report-unreferenced-bin` / `--unreferenced-bin`，改为直接调用 `zxc` / `zxc-bootstrap` 原生多清单命令并依据退出码判定。
3. **补齐 E2E 回归测试**：覆盖工作区跨成员引用消歧、孤立文件/导出检测与 `--fail-on-findings` 退出码。

### 3.3 `H-lint-ssot-3`：统一更名为 `zxc format`（移除 `zxc fmt`），移除 `scripts/format.mjs` 对 `.zx`/`.rx` 的代劳

1. **CLI 与诊断/帮助信息统一更名**：将 `packages/cli/src/arguments/const.zx:1` 中 `command_format` 从 `"fmt"` 改为 `"format"`（不再保留 `zxc fmt` 别名）；同步更新 `packages/cli/src/package/command/const.zx`、`packages/cli/src/cli/configuration/format_status.zx`、`packages/compiler/src/root.zig`、`packages/lint/src/source/first_edit.zx`、`packages/lint/src/syntax/style/header.zx` 中的用法与提示文案（避免误改 Zig 标准库 `std.fmt` 或 `genz` 代码生成中的 `"fmt"` 标识符）。
2. **瘦身 `scripts/format.mjs` 并直连 `zxc format`**：从 `scripts/format.mjs` 删除全部 `.rx`/`.zx` 相关分支（包括静默跳过 `.zx` 的 `if (file.endsWith('.zx')) continue`、`rxFiles()`、`--rx` 标志与 `execFileSync(zxc, ...)`），仅保留 `gpu-code-spacer` 格式化 `.zig`/`.zon`；更新 `package.json` 的 `lint-staged`（`*.{zx,rx}`）与 `format*` 脚本直接调用 `zxc format --write` / `zxc format --check`（设置 `ZXC_RESIDENT_GENERATOR=0`，默认定位 `packages/cli/zig-out/bin/zxc` 或 PATH `zxc`），修复 `.git/hooks/pre-commit` 对 `.zx` 长期失效的隐患；同步更新离线脚本 `packages/compiler/src/zx/frontend/lexer/generate_keywords.py:34` 中的调用参数为 `format`。
3. **迁移全部测试**：将 `packages/test/src/shared/zx_source.ts`、`packages/test/tests/formatting/**`、`packages/test/tests/semantic_lint/{barrel,comments,options,workspace}_test.ts` 与 `scripts/test_repo_rules.py` 中的 `fmt` 参数统一迁为 `format`，并补测断言旧 `zxc fmt` 不再被识别为格式化子命令。
4. **原子同步全部用户与内部文档**：在 `H-lint-ssot-3` 落地同一波内同步更新 `packages/website/content/docs/{en,zh,ja,ko}/{cli,getting_started,reference,troubleshooting,validation}.md`、`packages/skills/rx/编码约定.md`、`packages/{cli,compiler,lint}/README.md`、`packages/compiler/src/rx/README.md`、`AGENTS.md`、`rules/代码规范.md`、`skills/swarm-orchestrator/SKILL.md`、`skills/zray-constraints/SKILL.md` 与 `skills/codex-executor/{ORCHESTRATOR,RULES,SKILL,references/wave-scheduling}.md`（落地前既有二进制仍执行 `zxc fmt`，故不在方案准备期提前改写现有工作指引）。

### 3.4 `H-lint-ssot-4`：清空 `check_repo_rules.py` 与 `audit_wave.py` 全部平行 Python zray 规则并收敛为薄委托

1. **新增 `check_zxc_lint` 薄委托**：
    - 定义 `CORE_LINT_TARGETS = ("packages/cli/src", "packages/compiler/src", "packages/core/src", "packages/core/interfaces", "packages/genz/src", "packages/lint/src", "packages/pkgs/src", "packages/std/interfaces")`。
    - 新增 `--zxc-bin <path>`（默认定位 `packages/cli/zig-out/bin/zxc`，支持 `ZXC_BIN` 环境变量覆盖）与 `--skip-zxc-lint`（仅限纯文档/无构建产物场景显式跳过）。
    - 执行 `<zxc_bin> lint <targets...> --no-comments`（强制 `ZXC_RESIDENT_GENERATOR=0`，有界超时 `120s`，严禁传 `--max-lines`）：`--files` 全量模式跑全部 `CORE_LINT_TARGETS`（实测约 16s，取代收口重复手跑）；纯 `--base <ref>` 增量模式仅检查变动/未跟踪且落入 `CORE_LINT_TARGETS` 的 `.zx`/`.d.zx`/`.rx` 文件（亚秒级）；未找到 `zxc` 且未传 `--skip-zxc-lint` 时硬阻断报错退出。
2. **物理删除全部平行 Python 规则与双份越界正则**：
    - 删除 `scripts/check_repo_rules.py` 中 6 组平行规则实现（~530L：`check_core_barrel_rules`、`check_core_no_comments`、`check_core_no_byte_strings`、`check_core_zx_line_limit`、`check_dzx_declaration_order`、`check_store_contract_mixing` 及全部配套正则/扫描辅助和 `CORE_NO_COMMENT_PREFIXES`）。
    - 将 `check_repo_rules.py` 的 `check_file_naming` 收窄为仅校验 `.zig` 源文件。
    - 删除 `scripts/check_repo_rules.py`（L58-72, 870-900）与 `skills/codex-executor/scripts/audit_wave.py`（L54-79, 471-535）中双份重复的 `BAD_MEM_RE`、`BAD_ZIG_IMP_RE`、`STD_OPAQUE_RE` 正则及引用。
3. **迁移单元测试与清理过时文档**：
    - 删除 `scripts/test_repo_rules.py` 中针对已删 Python 函数的 6 个单元测试，将覆盖转移/补强至 `ZxcBuiltInEnforcementProofTests`（实测 `zxc lint` 拒绝 `.d.zx` 后置类型、`b"..."`、>360 行、注释含 `.d.zx`/`.rx`、6 条 barrel 规则含 `--semantic`、文件名违规、`micro-wrapper`、越界逃生、Store+契约冲突）及 `check_zxc_lint` 薄委托测试（命中失败、干净通过、缺二进制阻断、`--skip-zxc-lint` 显式放行）。
    - 清理 `rules/代码规范.md`、`skills/zray-constraints/SKILL.md`（修正过时的“`zxc lint` 仅支持单文件”描述）与 `skills/swarm-orchestrator/SKILL.md`。

---

## 4. 分阶段排期与依赖

- **排期定位**：上述 4 阶段均无需新 `stage0`，全部作为独立清理收敛波推进（与 `S4`/`S5`/`S6` 及性能/ABI 波严格分离）；建议紧接当前在途 `S4a` 之后、`S4b` 之前顺序执行：
    - `H-lint-ssot-1` → `H-lint-ssot-2` → `H-lint-ssot-3` → `H-lint-ssot-4`（其中 `H-lint-ssot-3` 高度独立，可按波容量与 `H-lint-ssot-2` 或 `H-lint-ssot-4` 灵活合并）。

---

## 5. 验收标准清单

1. **`H-lint-ssot-1`**：`zxc lint`、`zxc lint <dir>`、`zxc lint --semantic`、`zxc lint --workspace` 由同一套实现执行 barrel（6 条）、`--no-comments`（含 `.d.zx`/`.rx`）、360 行上限、`.d.zx` 声明顺序（含 `ref`）、`.zx`/`.rx` 文件名（含 `.state.zx`）、AST `micro-wrapper` 与越界逃生口子规则；`test-semantic-lint`、`test-shortcut-lint` 与 `cli test` 全绿。
2. **`H-lint-ssot-2`**：`zxc lint --workspace --report-unreferenced` 与原生多清单并集报告全绿；`scripts/report_unreferenced.py` 已物理删除；`audit_wave.py` 已移除 `check_unreferenced_new_rxzx` 与 `check_micro_wrappers`。
3. **`H-lint-ssot-3`**：CLI 已统一切换为 `zxc format` 并移除 `zxc fmt`（含回归测试断言）；`scripts/format.mjs` 零 `.zx`/`.rx` 分支；`pnpm run format:check` 与 `pre-commit` 对 `.zx`/`.rx` 直接通过 `zxc format` 执行并全绿；全仓测试、用户文档与内部规范无残留 `zxc fmt` 调用。
4. **`H-lint-ssot-4`**：`scripts/check_repo_rules.py` 与 `audit_wave.py` 零 zray 规则/越界正则副本；`python3 -m unittest scripts/test_repo_rules.py` 全绿；`python3 scripts/check_repo_rules.py --files --base HEAD --check-serve` 返回 `REPO_RULES=PASS`；`audit_wave.py --base HEAD --diagnosis-gate --check-serve` 返回 `AUDIT=PASS`。
