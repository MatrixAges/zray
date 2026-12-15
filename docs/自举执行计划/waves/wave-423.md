# Wave 423 (`H-lint-ssot-4`: Remove Parallel Python zray Rules & Converge to Thin `zxc` Delegation)

**结论**：完成 `H-lint-ssot-4` 暨全系列单一事实源收敛——彻底清空 `scripts/check_repo_rules.py` 中的 6 组平行 Python zray 规则实现（净删 ~530 行）与两脚本中重复的越界正则，统一收敛为直调 `zxc lint ... --no-comments` 的薄委托 `check_zxc_lint`，迁移全部单元测试为 `zxc` 原生实证与委托校验并清理过时规范表述。

- **Verify**：`git grep` 确认 `scripts/` 与 `skills/` 零残留平行规则/越界正则；`pnpm run test:rules` 全绿；`check_repo_rules.py --files --base HEAD --check-serve`（含 8 核心目录 `zxc lint --no-comments`）返回 `REPO_RULES=PASS`；`check_repo_rules.py --base HEAD --check-serve` 增量通过；`audit_wave.py --base HEAD --diagnosis-gate --check-serve` 返回 `AUDIT=PASS`；`pnpm run format:check` 零差异通过。

## 核心改动

1. **`check_repo_rules.py` 瘦身与薄委托（`scripts/check_repo_rules.py`）**：新增 `CORE_LINT_TARGETS`、`--zxc-bin` / `--skip-zxc-lint` 与 `check_zxc_lint`（`--files` 覆盖全 8 核心目录，纯 `--base` 增量仅扫变动 `.zx`/`.rx` 文件，缺 `zxc` 默认硬阻断）；收窄 `check_file_naming` 至仅检 `.zig`；物理删除 6 组平行 Python 规则（`.d.zx` 声明序、Store+契约混用、无注释、禁 `b"..."`、360 行上限、6 条 barrel）及 `BAD_MEM_RE` / `BAD_ZIG_IMP_RE` / `STD_OPAQUE_RE`。
2. **清理 `audit_wave.py`、迁移测试并收尾文档**：移除 `audit_wave.py` 重复的越界正则扫描；重写 `test_repo_rules.py` 删除 6 个 Python 规则单测并扩充 `ZxcBuiltInEnforcementProofTests` 与 `CheckZxcLintDelegationTests`；同步更新 `rules/代码规范.md`、`skills/zray-constraints/SKILL.md` 与 `skills/codex-executor/RULES.md`，勾选 `[x] H-lint-ssot-4` 及总任务。
