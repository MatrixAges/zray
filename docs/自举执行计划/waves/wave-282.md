# Wave 282: `rx.TextSource.alias_root` Propagation + `zxc lint` Deep-Relative-Import Warning & Docs Sync

- **Date**: 2026-12-11
- **Promoted Stage0 Generator Used**: `.zig-cache/verification-tmp/w280-stage3/bin/zxc-bootstrap` (`11.27 MB`, SHA-256 `6dd435e5ef7978935ad69254d3daa2562dcfae15aa357d9a90be90b363f7287a`)
- **Wave Type**: Multi-root `.rx` `@/` resolution fix + pure ZX/RX lint rule & docs sync (`docs/zx_package_root_imports_plan.md` §3 step 3 follow-up + §3 step 5)

## 1. Track A — `rx.TextSource.alias_root` Propagation & Tests

- [packages/compiler/src/rx/modules.zig](../../../packages/compiler/src/rx/modules.zig): Added `alias_root: []const u8 = ""` to `rx.TextSource` and propagated `.alias_root = source.alias_root` into `ModuleSource` inputs in `Text.parseModules`.
- [packages/compiler/build/resident/modules.zig](../../../packages/compiler/build/resident/modules.zig): Propagated `.alias_root = source.alias_root` in `fn view`.
- [packages/compiler/build/generate_parser.zig](../../../packages/compiler/build/generate_parser.zig): Populated each `rx.TextSource.alias_root` using `compiler.project.Options.aliasRoot(doc.path, "")` in `prepareInputs`, unblocking multi-root `.rx` `@/` resolution (such as `genz/...` `.rx` files) upon next `stage0` promotion.
- [packages/cli/src/cli/rx/collection.zig](../../../packages/cli/src/cli/rx/collection.zig): Propagated `.alias_root = module.alias_root` in `fn finish`.
- [packages/test/tests/rx/text/modules_test.zig](../../../packages/test/tests/rx/text/modules_test.zig): Added 2 tests verifying package-root `@/` resolution with `.alias_root = "genz"` and rejection of cross-root `@/` escape across distinct `.alias_root` scopes.

## 2. Track B — `zxc lint` `deep-relative-import` Warning & Spec Docs

- **Pure ZX/RX Rule Modules (`packages/lint/src/imports/deep_relative/`)**:
    - [const.zx](../../../packages/lint/src/imports/deep_relative/const.zx): Defined `deep_relative_prefix = "../../../"` and warning message.
    - [collect.zx](../../../packages/lint/src/imports/deep_relative/collect.zx): Audited `header.imports` for `>= 3`-level `../` paths without touching non-import string literals.
    - [entry.rx](../../../packages/lint/src/imports/deep_relative/entry.rx): Wired `parsed_view` + `@/source/style_input` + `collect` for `lint_facade`.
- **Facade & CLI Wiring**:
    - Added `Op.LintDeepImports` (`lint_deep_imports`) in [packages/lint/src/facade/model.zx](../../../packages/lint/src/facade/model.zx) and [facade.rx](../../../packages/lint/src/facade/facade.rx), and `collectDeepRelativeImports` in [packages/lint/src/source.zig](../../../packages/lint/src/source.zig).
    - Emitted non-blocking `warning[deep-relative-import]: ...` diagnostics on `stderr` for `.zx` and `.rx` files under `zxc lint` (`context.options.linting`) in [packages/cli/src/cli/lint/source.zig](../../../packages/cli/src/cli/lint/source.zig) while keeping exit status `0` and leaving `zxc fmt` untouched.
    - Added unit tests for `collectDeepRelativeImports` in [packages/test/tests/ergonomics/shortcut_lint_test.zig](../../../packages/test/tests/ergonomics/shortcut_lint_test.zig).
- **Norm & Skill Sync**: Updated [rules/代码规范.md](../../../rules/代码规范.md), [packages/skills/rx/编码约定.md](../../../packages/skills/rx/编码约定.md), and ticked `[x]` on the norm/lint/skills item in [docs/todos_self_hosted.md](../../todos_self_hosted.md).

## 3. Build, Smoke & Regression Verification

- **`w282-stage1` Build & Smoke (`-Dstage0=w280-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - `scripts/smoke_stage1.py`: **`wall=11.14s, max_rss=249MB, bin=11.27MB` (`STAGE1_SMOKE=PASS`)**.
    - `ZXC_CHECK_OWNERSHIP=1` on `main.json` (`w282-stage1`): **`[ownership-audit] total=0`** (`0` leaks/conflicts).
- **Regression Matrix & CLI E2E Check**:
    - `packages/test` (`test-rx-text`, `test-shortcut-lint`, `test-zx-import-paths`, `test-ownership-contracts`): **`exit 0`** (`14/14` `ZX import paths` passing).
    - `packages/compiler` (`test-rx`, `test`) & `packages/cli` (`build`, `test`, `test-stores`): **`exit 0`**.
    - Fresh `packages/cli/zig-out/bin/zxc lint`: confirmed `warning[deep-relative-import]:` emitted on `../../../foo/helper` (`.zx`) and `../../../bar/run` (`.rx`) with exit code `0`, `zxc fmt --check` clean (no warning), and `collect.zx`/`entry.rx` lint cleanly with empty `stderr`.
