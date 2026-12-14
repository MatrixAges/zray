# HANDOFF

## Pinned Stage0

- **Binary**: `.zig-cache/verification-tmp/w386-stage3/bin/zxc-bootstrap` (`12.72 MB`, `13,341,360 B`)
- **SHA-256**: `ce0e2b50417a1b702185c4f23e299cd6fa16b94959966c2ce23da5b90db455fc`
- **Mode**: 手动 `/goal` 会话（不调 `relay_goal_session.py`）；每波开工前先核对 [behavior_health_diagnosis.md](../behavior_health_diagnosis.md)。

## Latest Completed Wave

- [wave-391.md](waves/wave-391.md)：完成 `S3` 收口（局部原子 `useRef<T>`、`AtomicSlot(T)` 与退役用户层 `opaque`/`mutable_opaque`）与 `T-clean-1`（结构化 `expression_program` / IR 替代 `createRef` 与 `useRef` 的 ZX 源码模板，物理删除 `synth_ref_init.zx`/`std:synthetic` 与 `__lref_*`）；`smoke=9.57s/276MB/11.80MB`、`Tier 1 12/12`、`test-state-runtime 21/21`、4 清单 `ownership=PASS`、`unref 0f/0e`、`AUDIT=PASS`（`format.mjs` 后 `MAX_SINGLE=+50`）。

## Next Queue

1. **T-clean-2 & T-clean-3（[todos_self_hosted.md](../../todos_self_hosted.md)，紧接推进，严禁混波）**：
    - **`T-clean-2`**：将 `createAdapter`（`initialState`/`extra_type`、CRUD reducers、selectors）、`build_wrapped_arg.zx` 与 `build_entry_wrapper.zx` 全部改为结构化 AST/IR 构造并物理删除对应模板文件与 `__zx_adapter_entity`。
    - **`T-clean-3`**：消除 `rx/analysis/state_hooks/` 全套 ZX 源码文本切片改写器（`emit*.zx` / `apply_source*.zx` / `rewrite_*.zx` / `probeTxnType`），改为 `zx/analysis` 原生 AST→IR 语义降级，并在 `check_repo_rules.py` 启用全仓零源码模板硬门禁。
2. **H-clean（代码卫生与 `b"..."` 退役，见 [zx_code_hygiene_retire_b_comments_lines_plan.md](../../zx_code_hygiene_retire_b_comments_lines_plan.md)）**：`H-C`（`zxc lint` 禁注释与 404 文件清零）→ `H-B`（清零 2,220 处 `b"..."` 与退役 `ByteString` + 晋升 `stage0`）→ `H-L`（清零超 240 行 `.zx` 文件）。
3. **S2-rev（紧接 `H-clean`，早于 `S4/S5/S6`，严格分两波完成）**：
    - **第一波**：编译器支持 `export declare capability` Effect Module 直调、放开普通 ZX 辅助模块与 `if`/`loop` 内调用、`<Provider>` 按 effect 行静态单态化，补正反例与 E2E 并同步恢复 `calc.zx`/`boot_cold` E2E 基线后 Tier 2 晋升 `stage0`。
    - **第二波**：全仓迁移并删除无参能力 `use*` hooks，同时梳理精简 `S3` 新增冗余 `.zig`，再次 Tier 2 晋升 `stage0`。
4. **S4 → S5 → S6**：按 [todos_self_hosted.md](../../todos_self_hosted.md) 与修订后的直调规范依次推进。
