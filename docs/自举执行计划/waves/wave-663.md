# Wave 663 — DX-81 RX 路径精确诊断 + DX-82 跨包路径去重 + AstState `mut` 收尾与 `sameSpan` 复用

- **Conclusion**: `[x] DX-81`、`[x] DX-82`、`genz` `AstState` `mut` 构造收尾、`sameSpan` 去重与双表二进制指标补齐全部落地并验真，同时同步勾选 `todos_self_hosted.md` 总表 `MP-1..6`、`MVS-0..7` 为 `[x]`。
- **Metrics**: `stage1_bin=14.29 MiB (14,983,136 B, stage0=w659-stage3)` | `smoke_stage1(3x)=10.18s/255MB, 10.08s/254MB, 10.14s/254MB` (`11782 modules`, `6550 fn`, `ast_check=PASS`, `STAGE1_SMOKE=PASS`) | `compiler/cli tests & ReleaseFast=PASS` | `test-mp1-paths,test-mp2-prefixes,test-zx-import-order(121/121),test-rx-formatting,test-mut=PASS` | `mp2_prefixes_lint_test=4/4` | `pitfalls_test=39/39` | `inspect_profile_test=6/6` | `barrel_test=8/8` | `4x pkg.yaml zxc lint=PASS` | `unref=0` | `AUDIT=PASS`
- **Changes (`DX-81`)**:
    - 在 `packages/compiler/src/rx/dependency_graph/`（`edge/*`、`model.zx`、`validate.rx`、`diagnostic.zx`）贯穿透传精确 `issue_message` / `issue_messages`，并在 `packages/test/tests/modules/mp2_local_prefixes_test.zig` 补齐 RX 未知前缀与歧义祖先断言。
    - 在 `packages/compiler/src/zx/modules/path/expand/` 抽出内部 `valid_name.zx`、`escapes_prefix.zx`（复用 `bytes.indexOfScalar`）与 `strip_slashes.zx`，消除同级重复。
- **Changes (`DX-82`)**:
    - 将 `normalize_path.zx` 移入 `packages/lint/src/source/` 并经 barrel 导出 `normalizePath` 给 `packages/compiler/src/zx/frontend/syntax/xml/rewrite_paths.zx` 复用。
    - 将 `packages/cli/src/cli/lint/policy/`（新增 `select_target.zx`）与 `packages/cli/src/cli/inspect/` 统一收敛到 `compiler_rules/path`（`expand` / `expandLocal`）与 `@manifest/input/ops`（`parsePackageManifest`），删除 3 个重复 `.zx` 实现并修复空段与 key 校验漂移。
- **Changes (`AstState mut` & Dedup & Doc)**:
    - 将 `push_pointer`、`push_thread_pair`、`commit_statement_rows` 及调用方 `resolve_signature`、`append_statements`、`emit_body` 改为 `mut state: AstState` 原地写（`finish_declarations` 保持 RX 边界值返回，零 `copy(in.ast)`）；抽取 `packages/lint/src/semantic/generator/source/index.zx` 供 `pitfalls/source/*.zx` 11 处共用 `sameText` 替代重复 `sameSpan`；在 `docs/blood_as_teacher.md` 补齐 BVR 与各子系统二进制体积和符号数。
- **Diff**: 见 `plan-663.md`、`wave-663.md`、`todos_self_hosted.md`、`blood_as_teacher.md`、`compiler`/`lint`/`cli`/`genz`/`test` 净精简并零新增越界（以本波最终提交与 `audit_wave.py` 输出为准）。
