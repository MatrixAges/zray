# 行为健康诊断

- **最新更新时间**：`2026-12-29 11:05`
- **当前状态**：**轻度纠偏（正在推进 `plan-688` `SR-1` 集成收口；`smoke_stage1.py` 因参数写错静默未跑 + 新增 `DX-97` 双份文本扫描绕写待收口合入；勿中断、勿切会话）**
- **目标会话**：`6c62c18b-576d-42b3-a638-561c9ebc0930`（用户手动开启的 `/goal` 会话，严禁开新会话、严禁调 `relay_goal_session.py`）。

## 1. 本周期核查结论与实证异常

1. **【必纠】`SR-1` 漏跑 `smoke_stage1.py`**：`task-24778`（`15:54:16Z`）传入了错误参数 `--stage1 packages/compiler/zig-out/bin/zxc-bootstrap`（正确参数为 `--bin`），触发 `unrecognized arguments: --stage1` 以退出码 `1` 失败，但随后转入 `ReleaseFast zxc` 构建并汇报“单阶段编译已通过”。提交 `SR-1` 前必须补跑有效 `python3 scripts/smoke_stage1.py --bin packages/compiler/zig-out/bin/zxc-bootstrap --profile release-small-part` 并记录耗时与峰值 RSS。
2. **【架构绕写 `DX-97`】`genz` 未回传结构化原生导入列表，引发后端双份文本扫描**：`packages/genz/src/render.zig:80-86` 已具备基于 AST 的 `PureAstBundle.referencesImport`，但 `render.zig:180` 与 `packages/genz/src/zx/modules.zig:285` 仅暴露 `uses_standard: bool`（`RenderCache` `rendered-v2` 亦仅存 1 位），迫使 `SR-1` 在后端新增两处源码字符串扫描 `@import("<mod>")` 的重复绕写（`packages/compiler/src/backends/zig/ref_fn_support.zig:63-78` 与 `packages/compiler/src/backends/zig/function_files/write.zx:22-42`）。因 `docs/todos_self_hosted.md` 当前正处于未提交修改状态，按并发冲突保护暂存下文待合入。
3. **调试重试偏高与当前阻断项**：`09:00–11:03` 共执行 `27` 个带退出码后台任务（`3` 通过 / `24` 失败，含 `15` 次 `InvalidParserSource` 与 `10` 次 `state-tests`）；当前 `packages/compiler` 与 `state-tests`（`145/145`）已通过，仅余 `runtime_e2e_test.ts:3997`（`S2-rev Wave 1 E2E`: `db.state.zx:12:19: contract: invalid shared type table`）正在排查。
4. **缓存与红线状态**：全仓 `.zig-cache` 合计 **`39.8G`**（`compiler=18G`、`cli=8.5G`、`test=8.1G`、`root=5.1G`、`pkgs=60M`，较 `09:05` 的 `36.1G` 增长 **`+3.7G`**，磁盘余 `617GiB` / `32%`）；`packages/genz/src/analysis/owned_ref/` 现 `15` 文件 `2,562L`（最长 `plan_body.zx` `359L`），无 `RawCode`/四类越界/`packages/website/` 修改，无多余 `git worktree` 或残留进程，子代理均已清理。

## 2. 给 `6c62c18b` 的纠偏与合入指令

1. **先修 `S2-rev` 并补跑正确参数的 `smoke_stage1.py`**：排查完 `db.state.zx:12:19`（`invalid shared type table`）后，务必使用 `--bin packages/compiler/zig-out/bin/zxc-bootstrap --profile release-small-part` 补跑并留存实测耗时与峰值 RSS，再进行 `SR-1` 收口提交。
2. **合入 `DX-97` 至 `docs/todos_self_hosted.md`（紧随 `DX-96`，勿打断当前 `SR-1` 主收口；可作为后续独立清理项推进，或随底座清理波一并处理）**：

```markdown
- [ ] `DX-97`：将 `genz` `Rendered` 与 `RenderCache` 扩展为结构化回传全部引用模块导入名，移除后端对生成 Zig 源码的 `@import("...")` 文本扫描绕写（零新公开语法、零新增生产 Zig；归类：**已有能力的局部缺陷或未接通**）：（1）**实证根因**：`packages/genz/src/render.zig:80-86` 已提供基于 AST `Builtin.Import` 节点的 `PureAstBundle.referencesImport(module_name)`，但 `render.zig:180` 与 `packages/genz/src/zx/modules.zig:285` 仅将结果收窄为 `uses_standard: bool`，且 `packages/compiler/src/backends/zig/ref_fn_support.zig:81-115`（`RenderCache` `rendered-v2`）仅持久化该单比特；导致 `SR-1` 为补齐 `owned ref` `dispose` 原生模块依赖，在后端新增了两处重复的生成源码字节扫描绕写——`ref_fn_support.zig:63-78`（`appendReferencedNativeImports`，`std.mem.indexOf(u8, source, "@import(\"{s}\")")`，在 `library.zig:327,339,771,931` 与 `modules.zig:156` 调用 5 次）及 `packages/compiler/src/backends/zig/function_files/write.zx:22-42`（`bytes.indexOfText(s.body, 0, "@import(\"${mod_name}\")")`，与第 10–15 行 `zxc_standard` 扫描同构），存在字符串字面量/注释误匹配及 `O(F×N×source_len)` 扫描开销；（2）**第一性原理改法**：在 `packages/genz/src/render.zig` 对照 `collectRegularCalls` 新增 `collectImports`（从 `PureAstBundle` AST `Builtin.Import` 节点去重收集模块名，保留 `zxc_standard`），通过 `Rendered` 与 `RenderCache`（缓存版本 `rendered-v2 -> rendered-v3`）及 `registry` 透传至后端，删除 `appendReferencedNativeImports` 与 `write.zx` 中的全部 `@import` 文本扫描逻辑；验收：`packages/compiler` 与 `test-state-runtime`（含跨模块 `owned ref` `dispose`）全绿，确认无误匹配且生成缓存版本已升至 `rendered-v3`。
```

3. **保留提醒**：继续保留当前工作区 `docs/todos_self_hosted.md` 中未提交的 `DX-96`（RX 类型推断报错补齐冲突具体类型与缺失字段名）及既有待办 `DX-93`（`while ((` 双括号折叠漏接）。
