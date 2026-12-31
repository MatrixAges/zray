# Wave 669 — `[x] PW-4`：全仓规范、官网四语种文档与防漂移校验收口

- **结论**：完成 `[x] PW-4`（`PW-1..4` 全量闭环）：同步容器式 `<Provider>...</Provider>`、`capability="cap.method"`、洋葱叠加/截断覆盖、`args={{ ... }}` 与 ZX 第二只读对象参数 `Context` 到指南/规范/设计文档/四语种官网，并在 `doc_examples_drift_test.ts` 新增正反例编译器校验；零生产 `.zig` 变更。
- **验证指标**：`doc_examples_drift_test.ts` **4/4 PASS**（`checked=94`：`zx=61`, `rx=33`, `website={en:12, zh:12, ja:12, ko:12}`, `fail=0`）；`AUDIT=PASS (GATE=diagnosis, FILES_ZIG=0, GOV=0, SEED_NET=+0)`；`REPO_RULES=PASS`（`32/32 OK`）。
- **核心改动**：
    - Track A 同步 `SKILL.md`、`rules/{代码规范,RX开发约定}.md` 与 `docs/{zx_design_doc,rx_design_doc,zx_state_hooks_plan,blood_as_teacher}.md`。
    - Track B 同步官网 `packages/website/content/docs/{en,zh,ja,ko}/{state,reference,zx_reference}.md`（严格遵循前后端/使用者文档隔离规范，四语种结构与可编译示例一致）。
    - Track C 在 `packages/test/tests/ergonomics/doc_examples_drift_test.ts` 新增 `container Provider wrapping layers and ZX Context examples validate against zxc`（覆盖 5 组正例多文件工程与 12 组负例诊断）。
- **Diff 摘要**：3 条互斥子代理轨道并发完成，零 `zig build` 触发，`PW-1..4` 全勾 `[x]`，下一步转入 `[ ] DX-85`（`Plan 670`）。
