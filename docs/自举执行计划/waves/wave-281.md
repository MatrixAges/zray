# Wave 281: Multi-Package Intra-Package `@/` Import Rewrite (`lint`, `cli`, `compiler`, `genz` `.zx`) + `cli` Manifest `alias_root`

- **Date**: 2026-12-11
- **Promoted Stage0 Generator Used**: `.zig-cache/verification-tmp/w280-stage3/bin/zxc-bootstrap` (`11.27 MB`, SHA-256 `6dd435e5ef7978935ad69254d3daa2562dcfae15aa357d9a90be90b363f7287a`)
- **Wave Type**: Pure mechanical import-path rewrite (`PROD_ZIG +0/-0 NET=0`, `MAX_SINGLE=+0`, `SEED_NET=+0`, `unref=0`)

## 1. Scope, Pilot & Rewrite Census

- **`packages/cli/build/source.json`**: Added `"alias_root": ""` to the 34 CLI-owned sub-roots with non-empty `"prefix"` (leaving `arguments` unprefixed and keeping external copied roots `compiler_path`, `core`, `package_rules`, `genz`, `compiler_rules`, `memory`, and `lint_rules` scoped to their own package prefixes).
- **Mechanical Rewrite Coverage (`>= 3`-level intra-package `../` -> `@/<pkg_rel_path>`, 100% forward+backward equivalence self-check passed, `0` unresolved, `0` non-import deep literals, formatted with `zxc fmt --write`)**:
    - `packages/lint/src` (pilot): **`4`** files (`3` `.zx`, `1` `.rx`), **`4`** rewrites; `28` cross-package imports to `compiler` preserved.
    - `packages/cli/src` (pilot): **`116`** files (`75` `.zx`, `41` `.rx`), **`208`** rewrites; `116` external-root imports preserved.
    - `packages/compiler/src`: **`1,106`** files (`949` `.zx`, `157` `.rx`), **`2,106`** rewrites; `131` cross-package imports (`65` `genz`, `24` `core`, `42` `lint`) preserved.
    - `packages/genz/src` (`.zx` only): **`1,734`** files (`1,734` `.zx`, `0` `.rx`), **`7,157`** rewrites; `19` cross-package imports (`core`) preserved.
    - **Total rewritten**: **`9,475`** `@/` imports across **`2,960`** `.zx`/`.rx` source files (plus `packages/cli/build/source.json`), leaving `0–2`-level `./`/`../`/`../../` and cross-package imports untouched.

## 2. Explicit Deferral: `genz` `.rx` (`182` Files / `385` Imports)

- Expanding the rewrite to `packages/genz/src/**/*.rx` uncovered a `stage0` (`w280-stage3`) gap in the bootstrap `.rx` resident pipeline:
    - `genz/analysis/gateway/storage/build.rx` (`module="@/printer/render"`) failed with `Referenced module file is not registered` (`error: InvalidParserModule`).
    - **Root cause**: `rx.TextSource` ([packages/compiler/src/rx/modules.zig](../../../packages/compiler/src/rx/modules.zig)) only carries `{ path, source, packages }` and lacks `alias_root`, so [packages/compiler/build/generate_parser.zig](../../../packages/compiler/build/generate_parser.zig) and [packages/compiler/build/resident/modules.zig](../../../packages/compiler/build/resident/modules.zig) pass `alias_root = ""` to `rx.validateModulePaths` (`cli`/`compiler` `.rx` worked because their `alias_root` is `""`, and `lint` only had `fn="@/..."` in `entry.rx`, whereas `genz` `.rx` requires `alias_root = "genz"`).
- Per `docs/zx_package_root_imports_plan.md` §3 step 3 and the pure-wave invariant, all `182` modified `.rx` files (`385` imports) under `packages/genz/src` were reverted cleanly to await a focused `rx.TextSource.alias_root` compiler fix + `stage0` promotion wave.

## 3. 6-Manifest Zero-Diff Parity & Verification

- **6-Manifest Generated Zig Byte Parity vs Pre-Edit `w280-stage3` Baseline (`diff -rq -x .zxc-inputs -x .zxc-files`, plus sorted `.zxc-files` hash-set equality check)**:
    - `packages/compiler` `main.json`: `4,242` generated -> `0` `.zig` diffs, `0` `.zxc-files` set diffs (`4,301` entries), `[ownership-audit] total=0`
    - `packages/compiler` `execution.json`: `3,979` generated -> `0` `.zig` diffs, `0` `.zxc-files` set diffs (`3,994` entries), `[ownership-audit] total=0`
    - `packages/compiler` `io.json`: `152` generated -> `0` `.zig` diffs, `0` `.zxc-files` set diffs (`278` entries), `[ownership-audit] total=0`
    - `packages/compiler` `host.json`: `159` generated -> `0` `.zig` diffs, `0` `.zxc-files` set diffs (`290` entries), `[ownership-audit] total=0`
    - `packages/pkgs`: `105` generated -> `0` `.zig` diffs, `0` `.zxc-files` set diffs (`237` entries)
    - `packages/cli`: `1,808` generated -> `0` `.zig` diffs, `0` `.zxc-files` set diffs (`1,959` entries)
- **`w281-stage1` Build & Smoke (`-Dstage0=w280-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - SHA-256 `6dd435e5ef7978935ad69254d3daa2562dcfae15aa357d9a90be90b363f7287a` (bit-identical to `w280-stage3`).
    - `scripts/smoke_stage1.py`: **`wall=10.49s, max_rss=250MB, bin=11.27MB` (`STAGE1_SMOKE=PASS`)**.
- **Focused Regression Suites & Formatting Check (`-Dstage0=w280-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`)**:
    - `packages/test` (`test-zx-import-paths`, `test-ownership-contracts`, `test-module-graphs`): **`exit 0`** (`14/14` `ZX import paths` passing)
    - `packages/compiler` (`test-rx`, `test`): **`exit 0`**
    - `packages/cli` (`test`, `test-stores`): **`exit 0`**
    - `packages/pkgs` (`zig build`): **`exit 0`**
    - `zxc fmt --check` across all `2,960` modified `.zx`/`.rx` files: **`0` errors**.
