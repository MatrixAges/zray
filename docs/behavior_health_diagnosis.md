# 行为健康诊断

- **最新更新时间**：`2026-12-28 23:05`
- **当前状态**：**健康（`22:18` `match` 内联列表纠偏已由 `6c62c18b` 落实并验证通过；另发现 1 组 `(g)` 编译器/Lint 结构性缺口 `DX-91`，请 `CL-2` 收尾后合入 `docs/todos_self_hosted.md`）**
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`）。

## 1. 上轮纠偏核查结论（已闭环）

- `22:18` 发布的 `match` 分支内联 `condition` 列表规则纠偏已由 `6c62c18b` 于 `22:30`–`22:42` 完整落实（`match_arm_condition.zx` 放行 `node.condition_list == true`、区分多条件列表/单条件拆分提示，并已重编通过 `41/41` 专项与 `10/10` 端到端测试），无需中断当前在途的 `CL-2` 最后一批清理子代理（`2G`/`2H`）。

## 2. 给 `6c62c18b` 的非中断合入指令（`CL-2` 收口后执行）

1. **不要打断当前 `CL-2` 推进**：完成 `2G`/`2H`、文档同步、三阶段不动点与提交后再处理本节待办合入。
2. **因 `docs/todos_self_hosted.md` 当前存在未提交变更，请将下方 `DX-91` 条目完整合入 `docs/todos_self_hosted.md` 的 `DX-*` 章节**（勿写波次编号或流水账；其中第 `(3)` 项涉及可选语法变更，须保留“待用户确认后启动实现”标注）。
3. **顺带留意两项资源与性能趋势**：
    - `w679-stage3` 的 `smoke_stage1` 墙钟为 `10.89–10.94s`（距 `12.0s` 默认红线仅余 `1.06s`，RSS `262–264MB` 已连续 4 波走平）；`CL-2` 结束重编验证后请留意墙钟裕量。
    - 本机 `.zig-cache` 合计约 **`68.6G`**（root `14G`、`compiler` `33G`、`test` `15G`、`cli` `6.6G`，较 `19:03` 的 `53.6G` 增 **`+15.0G`**），收口时按 `skills/build-artifact-cleanup/SKILL.md` 清理不再保留的过期临时构建缓存。

## 3. 待合入 `docs/todos_self_hosted.md` 的新条目（`DX-91`）

- [ ] `DX-91`：收敛 `ExprNode` 丢失括号元数据导致的 Lint 手写字节扫描、`condition/width.zx` 重复副本与 `if (( ... ))` 排版冗余（归类：**已有能力的局部缺陷或未接通 + 过渡桥税/重复代码**；零新增生产 Zig 胶水；前置：`CL-2` 收口后独立推进）：
    - （1）**`ExprNode` 保留显式括号元数据并消除 3 处手写字节扫描**：实证 `packages/compiler/src/zx/frontend/parser/expressions/state/model.zx:103-119` 无 `parenthesized` 标志且 `packages/compiler/src/zx/frontend/parser/expressions/grammar/group_return.zx:11-30` 仅更新 `primary_start` 即丢弃显式圆括号信息，迫使 `packages/lint/src/syntax/style/shortcut/` 内 3 条规则各自手写脆弱字节扫描——`mixed_logical.zx:107-215`（`findOperator`/`hasCloseParen`/`countOpenParens` 均未跳过字符串与注释，且与 `grammar/binary.zx:96-116` 解析期 `Family.LogicalAnd`/`LogicalOr` 报错高度重复）、`multiline_logical.zx:96-208`（`hasMultilineGroupParens` 倒扫 `(` / `)` 未跳过注释）与 `multiline_binary.zx:60-71`（`lastIndexOfScalar(')')`/`indexOfScalar('(')`）。**第一性原理改法**：在 `ExprNode`（并同步 `parse.zig`/`module_result.zig`/lint `syntax/model`）补齐轻量的 `parenthesized: bool`（或外围括号 span），由 3 条规则直接读 AST 判断并评估移除/精简已被解析器阻断的 `mixed_logical.zx` 重复扫描，同时在 `packages/lint/src/syntax/style/shortcut/` 补充含注释括号 `/* ) */` 与字符串内 `&&`/`||` 反例测试。
    - （2）**`condition/width.zx` 单一事实源复用**：实证 `packages/lint/src/syntax/style/shortcut/match_arm_condition.zx:64-84` 的 `textWidth(text: u8[]): u64` 逐字复制了 `packages/lint/src/condition/width.zx:7-27`（因 `packages/lint/src/condition/index.zx` 漏导出 `width`）。**第一性原理改法**：在 `condition/index.zx` 导出 `width`，删除 `match_arm_condition.zx` 私有副本并直接复用。
    - （3）**`const x = (` 折行与 `if (( ... ))` 双括号排版收敛**：当前 `CL-2` diff 在 `306` 个文件新增 `384` 处 `if ((` / `else if ((` 双括号与 `5` 处 `const x =\n    (` 换行。`zxc format` 对 `const x = (\n - ...\n)` 的同行锚点行为应直接检查并修复；而若希望在 `if` / `else if` / `while` 条件位省略内层重复括号（允许 `if (\n - a\n - and b\n)`），**涉及公开语法调整，标注“待用户确认后启动实现”**。
