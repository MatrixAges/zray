# Wave 485: `G2-4` 三阶段不动点晋升新 `stage0` 与全冷 `zray -> bin` 实测

**结论**：完成 `G2-4` Tier 2 三阶段洁净缓存自举与新 `stage0` 晋升——修复 [group.zx](../../../packages/compiler/src/backends/zig/partition/demand/group.zx) 3 处 `values.concat(values)` 自拼接所有权冲突后，以统一洁净空缓存完成 `stage1` → `stage2` → `stage3` 全流程，`stage2 == stage3` 逐字节 SHA-256 完全一致并晋升 `w485-stage3` 为新 `stage0`（`12.89 MB` / `13,514,368 B` <= `13.00 MB`），同步补齐自举与 `calc` 样例端到端全冷实测与 Tier 2 全套 12/12 回归验证。

- **Stage0**: `.zig-cache/verification-tmp/w485-stage3/bin/zxc-bootstrap`（`12.89 MB` / `13,514,368 B`，SHA-256 `b0802064b3c0153758e1fc54d0224ddb93cb7322ba84547f51b922fb80a2aecb`，`stage2 == stage3` 逐字节一致）
- **Cold / Smoke**: `boot_cold=99.80s / 1173.5 MiB`（`w485-stage3` 洁净空缓存全冷编译）；`cold=11.94s / 310.5 MiB`（`calc.rx`+`calc.zx`+`helper.zx` 空 `ZXC_CACHE_DIR` & `ZIG_GLOBAL_CACHE_DIR` `--no-cache`，输出 `167272 B` 且实跑通过）；`STAGE1_SMOKE=PASS`（`stage3`: `wall=10.93s`、`max_rss=333MB`、`bin=12.89MB`）
- **Verify**: `verify_tier1.py` **12/12**（`472.8s`）；`test-generators-cursor` **41/41**；`test-generators` **27/27**；`packages/cli` 产物 `19319120 B`（`18.42 MB`）；`zxc lint` 0 错；`npm run test:rules` **49/49**；`REPO_RULES=PASS`；`AUDIT=PASS POW=EXEMPT(diagnosis)`；磁盘清理回收 `+59.71 GiB`（可用 `707.15 GiB`）

## 核心改动

- **修复唯一余留自拼接冲突并晋升新 `stage0`**：将 [group.zx](../../../packages/compiler/src/backends/zig/partition/demand/group.zx) 3 处 `values.concat(values)` 补齐显式 `copy(values)` 以对齐自别名唯一性校验；更新 `.cleanup-keep` 指向 `w485-stage3`，勾选 [todos_self_hosted.md](../../todos_self_hosted.md) `[x] G2-4` 并刷新 `HANDOFF.md`。
- **Diff**: 1 处编译器 `.zx` 源码修复（+3/-3 行）与本波归档文档，零 Zig 增删，零 `--serve` 或 worktree 残留。
