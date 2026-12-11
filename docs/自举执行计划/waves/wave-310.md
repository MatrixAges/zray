# Wave 310: RX Eager Index Resolution Fix + Merged Tier 2 Clean-Cache `stage0` Promotion (`w310-stage3`)

- **Date**: 2026-12-11
- **Previous Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w298-stage3/bin/zxc-bootstrap` (`11.33 MB` / `11,880,416 B`, SHA-256 `70ac70cf6c29582ccaf8e3462424d3e8e9c96c55154c32628abb4066e09f57cd`)
- **New Promoted Stage0 Generator**: `.zig-cache/verification-tmp/w310-stage3/bin/zxc-bootstrap` (`w310-stage3`, **`11.38 MB`** / `11,929,680 B`, SHA-256 **`ebba8e0d3a0fffbf862a2a15333f4502592ea591db982bdb4a0d21f988568814`**, clean-cache `stage1 == stage2 == stage3` bit-identical fixpoint verified)
- **Wave Type**: RX inference bugfix + clean-cache Tier 2 promotion (`PROD_ZIG +0/-0 NET=0`, `MAX_SINGLE=+0`, `SEED_NET=+0`, `unref=0`, `unref_repo=0f/0e`), baking in Waves 299–310 (`rx.TextSource.alias_root`, `zx_package_root_imports_plan` 100% `[x]`, `zx_integer_widening_plan` 100% `[x]` + physical deletion of `std:integer.widen*`, `core`/`lint`/`genz` shortcut migration Waves 308–309, and RX eager index resolution)

## 1. RX Eager Index Resolution Fix & Regression Tests

- Added pure read-only helper [eager_index.zx](../../../packages/compiler/src/rx/analysis/inference/expr/comp/eager_index.zx) (`EagerIndexKind.{Defer, ExistingNode, KnownType}`) and wired it into [eval_comp.rx](../../../packages/compiler/src/rx/analysis/inference/expr/eval_comp.rx) `<Case value={M.FrameKind.IndexDone}>`.
- Previously, every `expr[i]` access deferred to `finish_index` (`Kind.Unknown`), so trailing builtin shortcut accesses such as `$in[3].isNotNull` or `$in[0].field.isNotNull` hit `fields/access.zx` (`AppendMember` -> `Kind.Object`) and conflicted with optional complete types (`ConcreteObjectMismatch`). Eager resolution now immediately returns the known/sequence element node when the receiver already has non-`Unknown`/`Sequence` shape, while deferring `Wait`/`MissingLiteral`/`OutOfBounds`/`Invalid` to `finish_index` + `index/replay.zx` so error diagnostics and spans stay unchanged.
- Added runtime and negative E2E coverage (`"RX: eager index resolution with builtin shortcut properties"`) in [builtin_properties_test.zig](../../../packages/test/tests/ergonomics/builtin_properties_test.zig) (`$in[1].isNotNull`, `$in[0].opt.isNotNull`/`.orZero`, dynamic list indexing `$in[0].arr[i].{isNull,isNotNull,orZero}`, `$in[0].text[0].isNotZero`, and out-of-bounds `$in[5]` rejection).
- Pilot verification (`w310-pilot`): `smoke_stage1.py` **`wall=10.89s, max_rss=250MB, bin=11.38MB`** (`STAGE1_SMOKE=PASS`), `packages/compiler` (`test-rx test`), and `packages/test` (`test-ergonomics`, `test-rx-inference` on `w310-pilot`) passed cleanly.

## 2. Clean-Cache 3-Stage Fixpoint & 6-Manifest Byte Parity

- **Isolated Clean-Cache Stages (`-Doptimize=ReleaseSmall -Dgenerated-partitions=4`, wiped empty `ZIG_GLOBAL_CACHE_DIR` & `--cache-dir` per stage)**:
    - `w310-stage1` (built from `w298-stage3`): `101.03s real`, `1,052,409,856 B` (`~1003.7 MiB`) `max_rss`, `11,929,680 B`, SHA-256 `ebba8e0d3a0fffbf862a2a15333f4502592ea591db982bdb4a0d21f988568814` (liveness smoke `10.28s / 251MB / 11.38MB`, `STAGE1_SMOKE=PASS`).
    - `w310-stage2` (built from `w310-stage1`): `101.64s real`, `1,050,230,784 B` (`~1001.6 MiB`) `max_rss`, `11,929,680 B`, SHA-256 `ebba8e0d3a0fffbf862a2a15333f4502592ea591db982bdb4a0d21f988568814`.
    - `w310-stage3` (built from `w310-stage2`): **`102.88s real`**, **`1,046,642,688 B` (`~998.2 MiB`) `max_rss`**, `11,929,680 B`, SHA-256 **`ebba8e0d3a0fffbf862a2a15333f4502592ea591db982bdb4a0d21f988568814`** (`STAGE2_EQ_STAGE3=PASS` bitwise exact convergence across all 3 stages).
- **6-Manifest Byte Parity (`w310-stage2 == w310-stage3`, `diff -rq -x .zxc-inputs` exit `0`)**:
    - `packages/compiler` `main.json`: `4,890` `.zig` files (`PARITY_main=PASS`, `0` diffs, `[ownership-audit] total=0`)
    - `packages/compiler` `execution.json`: `4,386` `.zig` files (`PARITY_execution=PASS`, `0` diffs, `[ownership-audit] total=0`)
    - `packages/compiler` `io.json`: `276` `.zig` files (`PARITY_io=PASS`, `0` diffs, `[ownership-audit] total=0`)
    - `packages/compiler` `host.json`: `283` `.zig` files (`PARITY_host=PASS`, `0` diffs, `[ownership-audit] total=0`)
    - `packages/cli` `manifest.json`: `1,951` `.zig` files (`PARITY_cli=PASS`, `0` diffs, `[ownership-audit] total=0`)
    - `packages/pkgs` `manifest.json`: `235` `.zig` files (`PARITY_pkgs=PASS`, `0` diffs, `[ownership-audit] total=0`)
- **7-Manifest Zero-Unreferenced Proof (`w310-stage3`, `--fail-on-findings` exit `0`)**:
    - **`UNREFERENCED_SUMMARY: manifests=7 files=0 exports=0 reachable=12459/12514`**

## 3. Smoke & End-to-End `zray -> bin` Cold Benchmarks + Tier 2 Matrix

- **3× Cold `smoke_stage1.py` (`w310-stage3`, default redlines `<=1200MB / <=12s / <=13MB`)**:
    - Run 1: `wall=9.99s, max_rss=250MB, bin=11.38MB` (`infer 5048ms, emit 4058ms, write 288ms`), `STAGE1_SMOKE=PASS`
    - Run 2: `wall=9.93s, max_rss=250MB, bin=11.38MB` (`infer 5016ms, emit 4034ms, write 282ms`), `STAGE1_SMOKE=PASS`
    - Run 3: `wall=9.96s, max_rss=249MB, bin=11.38MB` (`infer 5020ms, emit 4053ms, write 272ms`), `STAGE1_SMOKE=PASS`
- **End-to-End `zray -> bin` Benchmarks**:
    - Self-hosted clean-cache `zig build bootstrap-stage`: `101.03–102.88s real` / `998.2–1003.7 MiB` `max_rss`.
    - User CLI `zxc build calc.zx` (`helper.zx` + `calc.zx`, `--mode app --optimize small`, freshly built `cli`):
        - 3× `B1` cold (`--no-cache`, empty `ZIG_GLOBAL_CACHE_DIR` & `.zxc`): **`1.56s / 309.9 MiB`**, **`1.40s / 311.6 MiB`**, **`1.41s / 312.2 MiB`** (`167,272 B` binary, output `42`); first cached build (`0.70s / 168.2 MiB`, output `42`).
- **Full Tier 2 Regression Matrix (`-Dstage0=w310-stage3`)**:
    - `packages/compiler` (`test-rx`, `test`), `packages/cli` (`test`, `test-stores`, `install`), `packages/pkgs` (`zig build`): all **`exit 0`**.
    - `packages/test` **28 targets** (`test-ownership-contracts`, `test-zx-import-paths`, `test-walk`, `test-private-functions`, `test-collections-find-append`, `test-literals-patterns`, `test-rx-union-switch`, `test-rx-inference`, `test-ergonomics`, `test-shortcut-lint`, `test-integer-widening`, `test-tagged-union`, `test-rx-attribute-runtime`, `test-loop-string-copy`, `test-map-set`, `test-rx-state-app`, `test-module-graphs`, `test-verification`, `test-function-effects`, `test-types-sharding`, `test-bytes-index`, `test-u64-map`, `test-standard-runtime`, `test-midend-opt`, `test-semantic-lint`, `test-rx-store-paths`, `test-rx-watch` in `ReleaseSmall`, plus `test-arena` in `ReleaseSafe`): **`28/28` passed (`exit 0`)**.
    - `scripts/test_repo_rules.py`: **`22/22 OK`**.
    - Promoted `w310-stage3` in `.zig-cache/.cleanup-keep`, ran `clean_build_artifacts.py --apply`, and passed live `REPO_RULES=PASS` + `AUDIT=PASS` (`PROD_ZIG NET=0`, `unref_repo=0f/0e`).
