# Wave 304: Final `packages/cli/src` Redundant-Widen Zeroing (`0` Repo-Wide!), `redundant-widen` Default Hard Gate & `编码约定.md` Sync

- **Date**: 2026-12-11
- **Promoted Stage0 Generator Used**: `.zig-cache/verification-tmp/w298-stage3/bin/zxc-bootstrap` (`11.33 MB` / `11,880,416 B`, SHA-256 `70ac70cf6c29582ccaf8e3462424d3e8e9c96c55154c32628abb4066e09f57cd`)
- **Wave Type**: Integer widening self-hosted cleanup Part 4 (`packages/cli/src` zeroing + CLI default hard gate + user spec doc; `PROD_ZIG` CLI gate additions well within `MAX_SINGLE <= 50`, `SEED_NET=+0`, `unref=0`, `unref_repo=0f/0e`)

## 1. `packages/cli/src` Zeroing & Global 6-Manifest Result

1. **`packages/cli/src` Final Unwrap**:
    - Unwrapped all remaining **`31`** redundant `integers.widen*` spans across **`23`** `.zx` files under `packages/cli/src`, pruned **`9`** unused `std:integer` imports, formatted with `zxc fmt --write` (`zxc fmt --check` exit `0`).
2. **Global 6-Manifest `redundant-widen == 0` Proof (`collect_widen_report.py` with `w304-stage1`)**:
    - **`pkgs`**: `0` files / `0` spans
    - **`lint`**: `0` files / `0` spans
    - **`core`**: `0` files / `0` spans
    - **`genz`**: `0` files / `0` spans
    - **`compiler`**: `0` files / `0` spans
    - **`cli`**: `23` files / `31` spans -> **`0` files / `0` spans**
    - **`WIDEN_CENSUS_TOTAL: spans=0 files=0`** (cumulative Waves 301–304 cleared all `1,301` files / `2,801` redundant spans and pruned `505` unused `std:integer` imports!).
3. **Remaining Non-Redundant `std:integer.widen*` Calls Audit (Deferred to Wave 305+)**:
    - `3,159` non-test calls remain across `packages/{cli,compiler,core,genz,lint,pkgs}/src` (plus `21` in `packages/test`): `const_bind` (`2,204`, e.g., `const id = integers.widen(x)` -> `const id: u64 = x`), `arith` (`269`, mixed arithmetic / literals), `loop_init_field` (`125`), `match_arm` (`65`), and `other` (`496`) — these intentionally lack expected `u64`/`i64` types until typed bindings or `widen*` removal migrate them cleanly before deleting the 4 functions from `packages/std`.

## 2. Default-On `redundant-widen` Hard Gate & `编码约定.md` Sync

1. **Default Hard Gate in `zxc check` & `zxc lint --semantic`**:
    - [packages/cli/src/cli/shortcuts.zig](../../../packages/cli/src/cli/shortcuts.zig): Updated `reportRedundantWiden` with `fail_on_findings: bool` to emit `error[redundant-widen]: ...` (when hard-enforced) or `warning[redundant-widen]: ...` (under syntax-only `--warn-redundant-widen`) and return finding count.
    - [packages/cli/src/cli/loop_copy.zig](../../../packages/cli/src/cli/loop_copy.zig): Enabled `fail_redundant_widen = true` by default in `runCheck` (`zxc check`), threaded `fail_redundant_widen` into `reportProgram` / `inspectFile` / `reportForSource` (skipping `.gateway.rx`/`.store.rx` schema-only files), and kept `reportForInputs` (`zxc lint`) non-blocking under `--warn-redundant-widen`.
    - [packages/cli/src/main.zig](../../../packages/cli/src/main.zig): Invoked `reportForSource` on successful `zxc lint <file> --semantic` runs with `fail_redundant_widen = options.semantic_lint` and exited `1` on findings.
2. **CLI E2E Hard-Gate Verification (`CLI_E2E_REDUNDANT_WIDEN_GATE=PASS`)**:
    - `zxc check bad.zx` & `zxc lint bad.zx --semantic`: exited `1` with `error[redundant-widen]: ...`.
    - `zxc check ok.zx` & `zxc lint ok.zx --semantic` (`integers.widen(in.a) + integers.widen(in.b)`): exited `0` with empty `stderr`.
    - `zxc lint bad.zx --warn-redundant-widen`: exited `0` with `warning[redundant-widen]: ...`.
3. **User Spec Sync**: Updated [packages/skills/rx/编码约定.md](../../../packages/skills/rx/编码约定.md#L199) documenting automatic lossless widening, explicit `integers.narrow*` for narrowing/signedness changes, and coercion-site width rules without internal implementation details.

## 3. Verification

- **`w304-stage1` Build & `smoke_stage1.py` (`-Dstage0=w298-stage3`, `-Doptimize=ReleaseSmall -Dgenerated-partitions=4`, `ZXC_RESIDENT_GENERATOR=0`)**:
    - **`wall=10.06s, max_rss=253MB, bin=11.33MB`** (`infer=4940ms, emit=4240ms, write=296ms`, `9,858` modules, **`STAGE1_SMOKE=PASS`**).
- **6-Manifest Ownership Audit (`w304-stage1`, `ZXC_CHECK_OWNERSHIP=1`)**:
    - `main`, `execution`, `io`, `host`, `cli`, `pkgs`: all **`[ownership-audit] total=0`**.
- **7-Manifest Unreferenced Hard Gate (`report_unreferenced.py --bin w304-stage1 --fail-on-findings`)**:
    - **`UNREFERENCED_SUMMARY: manifests=7 files=0 exports=0 reachable=12459/12514`** (`exit 0`).
- **Regression Suites & Repo Gates**:
    - `packages/compiler` (`test-rx`, `test`), `packages/cli` (`test`, `test-stores`, `install`), `packages/pkgs` (`zig build`): **`exit 0`**.
    - `packages/test` **10 suites** (`test-integer-widening`, `test-shortcut-lint`, `test-ownership-contracts`, `test-rx-inference`, `test-module-graphs`, `test-semantic-lint` [`project` `13/13`, `options` `5/5`, `rx` `18/18`, `workspace` `15/15`, `compiled` `16/16`], `test-zx-import-paths` `14/14`, `test-rx-store-paths` `16/16`, `test-rx-watch` `1/1`, and `test-arena` [`ReleaseSafe`]): **`10/10` passed (`exit 0`)**.
    - `scripts/test_repo_rules.py`: **`22/22 OK`**.
    - Live hard gates: `scripts/check_repo_rules.py --files --base HEAD --check-serve --report-unreferenced-json <final.json>` (`REPO_RULES=PASS`) and `skills/codex-executor/scripts/audit_wave.py --base HEAD --diagnosis-gate --check-serve --unreferenced-json <final.json>` (`AUDIT=PASS`, `MAX_SINGLE <= 50`, `unref_repo=0f/0e`).
