#!/usr/bin/env python3
"""
Unit & compiler-proof tests for scripts/check_repo_rules.py and zxc's built-in enforcers.
"""

from __future__ import annotations

import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import check_repo_rules as rules

REPO_ROOT = Path(__file__).resolve().parent.parent
ZXC_BIN = REPO_ROOT / "packages" / "cli" / "zig-out" / "bin" / "zxc"


class CommitMessageRuleTests(unittest.TestCase):
    def test_valid_conventional_commit(self) -> None:
        self.assertEqual(
            rules.check_commit_message_text(
                "feat(compiler): migrate parser helpers to ZX\n\nMoves token scan."
            ),
            [],
        )

    def test_rejects_non_ascii_and_wave_numbers(self) -> None:
        errs = rules.check_commit_message_text("feat(compiler): Wave 148 迁移")
        self.assertTrue(any("ASCII" in e for e in errs))
        self.assertTrue(any("Wave" in e for e in errs))

    def test_rejects_chore_for_self_hosting_packages(self) -> None:
        errs = rules.check_commit_message_text(
            "chore(compiler): migrate stuff",
            staged_files=["packages/compiler/src/foo.zx"],
        )
        self.assertTrue(any("chore(" in e for e in errs))


class StaticFileRuleTests(unittest.TestCase):
    def test_file_naming_allows_labels_pascal_case_and_rejects_elsewhere(self) -> None:
        errs = rules.check_file_naming(
            [
                "packages/compiler/src/rx/labels/Module.zig",
                "packages/compiler/src/zx/good_name.zx",
                "packages/compiler/src/zx/BadName.zig",
            ]
        )
        self.assertEqual(len(errs), 1)
        self.assertIn("BadName.zig", errs[0])

    def test_inline_zig_tests_rejected_in_src(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            p = root / "packages/dsl/src/foo.zig"
            p.parent.mkdir(parents=True)
            p.write_text('pub fn x() void {}\ntest "bad" {}\n', encoding="utf-8")
            errs = rules.check_inline_zig_tests(root, ["packages/dsl/src/foo.zig"])
            self.assertEqual(len(errs), 1)

    def test_dzx_declaration_order(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            p = root / "packages/compiler/src/bad.d.zx"
            p.parent.mkdir(parents=True)
            p.write_text(
                "export declare function foo(x: u64): u64\nexport type Late = { a: u64 }\n",
                encoding="utf-8",
            )
            errs = rules.check_dzx_declaration_order(root, ["packages/compiler/src/bad.d.zx"])
            self.assertEqual(len(errs), 1)

    def test_ts_conventions(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            p = root / "packages/website/app/sample.ts"
            p.parent.mkdir(parents=True)
            p.write_text(
                "export class A {\n"
                "  #secret = 1\n"
                "  run(x: any) {\n"
                "    void helper()\n"
                "  }\n"
                "}\n",
                encoding="utf-8",
            )
            errs = rules.check_ts_conventions(root, ["packages/website/app/sample.ts"])
            self.assertEqual(len(errs), 3)

    def test_user_request_log_validation(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            p = root / "docs/user_request.log"
            p.parent.mkdir(parents=True)
            p.write_text('ok plain text\n\n{"text":"wrapped"}\n', encoding="utf-8")
            errs = rules.check_user_request_log(root)
            self.assertEqual(len(errs), 2)
            legacy = root / "docs/user_request.jsonl"
            legacy.write_text('{"text":"legacy"}\n', encoding="utf-8")
            errs = rules.check_user_request_log(root)
            self.assertEqual(len(errs), 3)

    def test_user_docs_boundary(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            p = root / "packages/website/content/guide.md"
            p.parent.mkdir(parents=True)
            p.write_text("See packages/compiler/src/rx/labels/Call.zig\n", encoding="utf-8")
            errs = rules.check_user_docs_boundary(root, ["packages/website/content/guide.md"])
            self.assertEqual(len(errs), 1)

    def test_deprecated_zig_reflection_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            p = root / "packages/dsl/src/sample.zig"
            p.parent.mkdir(parents=True)
            p.write_text("const f = std.meta.fields(T);\n", encoding="utf-8")
            errs = rules.check_deprecated_zig_reflection(root, ["packages/dsl/src/sample.zig"])
            self.assertEqual(len(errs), 1)

    def test_overflow_to_oom_mapping_rejected(self) -> None:
        self.assertEqual(
            len(
                rules.check_overflow_to_oom_diff(
                    "+        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,\n"
                )
            ),
            1,
        )
        self.assertEqual(
            len(rules.check_overflow_to_oom_diff("+        error.Overflow => error.OutOfMemory,\n")),
            1,
        )
        self.assertEqual(
            len(
                rules.check_overflow_to_oom_diff(
                    "+        if (err == error.IntegerOverflow) return error.OutOfMemory;\n"
                )
            ),
            1,
        )
        self.assertEqual(
            rules.check_overflow_to_oom_diff(
                "+        error.IntegerOverflow, error.Overflow => return error.InternalOverflow,\n"
            ),
            [],
        )
        self.assertEqual(
            rules.check_overflow_to_oom_diff(
                "+        if (err == error.OutOfMemory) error.OutOfMemory else if (err == error.Overflow or err == error.IntegerOverflow) error.InternalOverflow\n"
            ),
            [],
        )
        self.assertEqual(
            rules.check_overflow_to_oom_diff("-        error.Overflow => return error.OutOfMemory,\n"),
            [],
        )
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            p = root / "packages/compiler/src/sample.zig"
            p.parent.mkdir(parents=True)
            p.write_text("if (err == error.IntegerOverflow) return error.OutOfMemory;\n", encoding="utf-8")
            self.assertEqual(
                len(rules.check_overflow_to_oom_files(root, ["packages/compiler/src/sample.zig"])),
                1,
            )
            p.write_text("if (err == error.IntegerOverflow) return error.InternalOverflow;\n", encoding="utf-8")
            self.assertEqual(
                rules.check_overflow_to_oom_files(root, ["packages/compiler/src/sample.zig"]),
                [],
            )
            self.assertEqual(
                len(rules.check_overflow_to_oom_diff("+        error.TableFull => return error.OutOfMemory,\n")),
                1,
            )
            p.write_text("error.TableFull => return error.OutOfMemory,\n", encoding="utf-8")
            self.assertEqual(
                len(rules.check_overflow_to_oom_files(root, ["packages/compiler/src/sample.zig"])),
                1,
            )

    def test_store_contract_mixing_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "app/main.rx").parent.mkdir(parents=True)
            (root / "app/main.rx").write_text(
                '<Module><Store from="s" as="s" /><Call fn="calc" in={$in} /><Return value={$ctx.calc} /></Module>\n',
                encoding="utf-8",
            )
            (root / "app/calc.zx").write_text(
                "export default function (in: u64): u64\n    requires (in > 0)\n{\n    return in\n}\n",
                encoding="utf-8",
            )
            errs = rules.check_store_contract_mixing(root, ["app/main.rx", "app/calc.zx"])
            self.assertEqual(len(errs), 1)

    def test_readme_broken_link_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "README.md").write_text("See [Missing](docs/nope.md) and [OK](https://example.com)\n", encoding="utf-8")
            errs = rules.check_readme_local_links(root)
            self.assertEqual(len(errs), 1)

    def test_extra_worktrees_rejected(self) -> None:
        single = "worktree /repo/zxc\nHEAD abc123\nbranch refs/heads/master\n"
        self.assertEqual(rules.parse_extra_worktrees(single), [])
        multi = (
            "worktree /repo/zxc\nHEAD abc123\nbranch refs/heads/master\n\n"
            "worktree /tmp/wt-1\nHEAD abc123\nbranch refs/heads/wt-1\n\n"
            "worktree /tmp/wt-2\nHEAD def456\ndetached\n"
        )
        self.assertEqual(rules.parse_extra_worktrees(multi), ["/tmp/wt-1", "/tmp/wt-2"])


@unittest.skipUnless(ZXC_BIN.is_file(), "zxc binary not built")
class ZxcBuiltInEnforcementProofTests(unittest.TestCase):
    """Proves that language/lint rules deleted from prose are enforced by zxc itself."""

    def _run_zxc(self, args: list[str], cwd: Path) -> subprocess.CompletedProcess[str]:
        env = dict(os.environ, ZXC_RESIDENT_GENERATOR="0")
        return subprocess.run(
            [str(ZXC_BIN)] + args,
            cwd=str(cwd),
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            timeout=30,
        )

    def test_rx_cycle_rejected_by_compiler(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "a.rx").write_text(
                '<Module>\n    <Call module="b" in={$in} />\n    <Return value={$ctx.b} />\n</Module>\n',
                encoding="utf-8",
            )
            (root / "b.rx").write_text(
                '<Module>\n    <Call module="a" in={$in} />\n    <Return value={$ctx.a} />\n</Module>\n',
                encoding="utf-8",
            )
            res = self._run_zxc(["check-rx", "--entry", "a.rx"], root)
            self.assertNotEqual(res.returncode, 0, "RX cycle must be rejected by zxc check-rx")

    def test_index_zx_local_function_rejected_by_lint(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            f = root / "index.zx"
            f.write_text(
                "export default function (in: u64): u64 {\n    return in\n}\n",
                encoding="utf-8",
            )
            res = self._run_zxc(["lint", str(f)], root)
            self.assertNotEqual(res.returncode, 0, "index.zx local impl must be rejected by zxc lint")

    def test_nested_ternary_rejected_by_lint(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            f = root / "bad_ternary.zx"
            f.write_text(
                "export default function (in: u64): u64 {\n"
                "    return in > 10 ? 1 : in > 5 ? 2 : 3\n"
                "}\n",
                encoding="utf-8",
            )
            res = self._run_zxc(["lint", str(f)], root)
            self.assertNotEqual(res.returncode, 0, "nested ternary must be rejected by zxc lint")

    def test_zx_shortcuts_rejected_by_default_lint(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            f = root / "dirty.zx"
            f.write_text(
                "export type Input = {\n"
                "    opt?: u64,\n"
                "    xs: u64[]\n"
                "}\n"
                "\n"
                "export type Output = bool\n"
                "\n"
                "export default function (in: Input): Output {\n"
                "    const next = in.xs.push(1)[0]\n"
                "\n"
                "    return in.opt == null || next.length == 0\n"
                "}\n",
                encoding="utf-8",
            )
            res = self._run_zxc(["lint", str(f)], root)
            self.assertNotEqual(res.returncode, 0, "ZX shortcuts must be rejected by default zxc lint")
            self.assertIn("error[shortcut]:", res.stderr)

    def test_rx_shortcuts_rejected_by_default_lint(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            f = root / "dirty.rx"
            f.write_text(
                "<Module>\n"
                "    <Args in={{ items: u64[] }} out={bool} />\n"
                "\n"
                "    <Return value={$in.items.length == 0} />\n"
                "</Module>\n",
                encoding="utf-8",
            )
            res = self._run_zxc(["lint", str(f)], root)
            self.assertNotEqual(res.returncode, 0, "RX shortcuts must be rejected by default zxc lint")
            self.assertIn("error[shortcut]:", res.stderr)

    def test_no_comments_flag_enforced_by_lint(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            zx_file = root / "commented.zx"
            zx_file.write_text(
                "// header comment\n"
                "export type Input = u64\n\n"
                "export type Output = u64\n\n"
                "export default function (in: Input): Output {\n"
                "    return in\n"
                "}\n",
                encoding="utf-8",
            )
            rx_file = root / "commented.rx"
            rx_file.write_text(
                "<!-- header comment -->\n"
                "<Module>\n"
                "    <Args in={u64} out={u64} />\n\n"
                "    <Return value={$in} />\n"
                "</Module>\n",
                encoding="utf-8",
            )
            for f in (zx_file, rx_file):
                ok_res = self._run_zxc(["lint", str(f)], root)
                self.assertEqual(ok_res.returncode, 0, f"default lint should permit comments: {ok_res.stderr}")
                bad_res = self._run_zxc(["lint", "--no-comments", str(f)], root)
                self.assertNotEqual(bad_res.returncode, 0, "--no-comments must reject comments")
                self.assertIn("style: comments are disallowed", bad_res.stderr)

            clean_zx = root / "strings.zx"
            clean_zx.write_text(
                'export type Input = string\n\n'
                'export type Output = string\n\n'
                "export default function (in: Input): Output {\n"
                '    return `https://example.com /* ok */ ${in}`\n'
                "}\n",
                encoding="utf-8",
            )
            clean_res = self._run_zxc(["lint", "--no-comments", str(clean_zx)], root)
            self.assertEqual(clean_res.returncode, 0, f"comment-like strings must pass --no-comments: {clean_res.stderr}")

    def test_shortcuts_clean_passes_lint_and_fmt_ignores_shortcuts(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            clean = root / "clean.zx"
            clean.write_text(
                "export type Input = {\n"
                "    opt?: u64,\n"
                "    xs: u64[]\n"
                "}\n"
                "\n"
                "export type Output = bool\n"
                "\n"
                "export default function (in: Input): Output {\n"
                "    const next = in.xs.push(1).value\n"
                "\n"
                "    return in.opt.isNull || next.isEmpty\n"
                "}\n",
                encoding="utf-8",
            )
            res = self._run_zxc(["lint", str(clean)], root)
            self.assertEqual(res.returncode, 0, f"clean shortcut file must pass default lint: {res.stderr}")
            self.assertEqual(res.stderr, "")

            legacy_fmt = root / "legacy_fmt.zx"
            legacy_fmt.write_text(
                "export type Input = u64?\n"
                "\n"
                "export type Output = bool\n"
                "\n"
                "export default function (in: Input): Output {\n"
                "    return in == null\n"
                "}\n",
                encoding="utf-8",
            )
            fmt_res = self._run_zxc(["format", "--check", str(legacy_fmt)], root)
            self.assertEqual(fmt_res.returncode, 0, f"zxc format --check must ignore shortcuts: {fmt_res.stderr}")

    def test_semantic_shortcuts_rejected_by_default_semantic_lint(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            f = root / "pair_idx.zx"
            f.write_text(
                "export type Input = {\n"
                "    pair: [u64, u64],\n"
                "    flag: bool\n"
                "}\n"
                "\n"
                "export type Output = u64\n"
                "\n"
                "export default function (in: Input): Output {\n"
                "    return in.flag == true ? in.pair[0] : 0\n"
                "}\n",
                encoding="utf-8",
            )
            res = self._run_zxc(["lint", str(f), "--semantic"], root)
            self.assertNotEqual(res.returncode, 0, "semantic shortcuts must be rejected by zxc lint --semantic")
            self.assertIn("error[shortcut]:", res.stderr)

    def test_call_invalid_out_attr_rejected_by_check_rx(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "step.zx").write_text(
                "export default function (in: u64): u64 {\n    return in\n}\n",
                encoding="utf-8",
            )
            f = root / "bad.rx"
            f.write_text(
                '<Module>\n    <Call fn="step" in={$in} out="x" />\n    <Return value={$ctx.step} />\n</Module>\n',
                encoding="utf-8",
            )
            res = self._run_zxc(["check-rx", "--entry", str(f)], root)
            self.assertNotEqual(res.returncode, 0, "Call.out must be rejected by zxc check-rx")

    def test_format_check_detects_unformatted_zx_and_rejects_legacy_fmt(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            f = root / "unformatted.zx"
            f.write_text("export default function (in: u64): u64 {\nreturn in\n}\n", encoding="utf-8")
            res = self._run_zxc(["format", str(f), "--check"], root)
            self.assertNotEqual(res.returncode, 0, "zxc format --check must reject bad indentation")
            legacy = self._run_zxc(["fmt", str(f)], root)
            self.assertNotEqual(legacy.returncode, 0, "legacy zxc fmt subcommand must be rejected")

    def test_store_rx_calling_contract_zx_rejected_by_build(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "s.store.rx").write_text(
                '<Store name="s" version={1}><Object name="b"><Field name="v" type={u64} value={10} /></Object></Store>\n',
                encoding="utf-8",
            )
            (root / "calc.zx").write_text(
                "export type Input = u64\n\n"
                "export type Output = u64\n\n"
                "export default function (in: Input): Output\n"
                "    requires (in > 0)\n"
                "    ensures (out == in)\n"
                "{\n    return in\n}\n",
                encoding="utf-8",
            )
            (root / "main.rx").write_text(
                '<Module>\n    <Store from="s" as="s" />\n    <Call fn="calc" in={$store.s.b.v} />\n    <Return value={$ctx.calc} />\n</Module>\n',
                encoding="utf-8",
            )
            res = self._run_zxc(["build", "main.rx", "--out", str(root / "out_bin")], root)
            self.assertNotEqual(res.returncode, 0, "zxc build must reject contract verification with Store capabilities")
            self.assertIn("Store capabilities", res.stderr)

    def test_report_unreferenced_merge_and_warning_hook(self) -> None:
        import json

        m1 = {
            "all_files": ["a.zx", "b.zx", "dead.zx", "iface.d.zx"],
            "reachable_files": ["a.zx", "b.zx"],
            "entry_files": ["a.zx"],
            "wildcards": [],
            "referenced": [{"path": "b.zx", "name": "used_in_m1"}],
            "exports": [
                {"path": "a.zx", "kind": "constant", "name": "entry_only", "line": 1, "col": 14, "self_used": False},
                {"path": "b.zx", "kind": "constant", "name": "used_in_m1", "line": 2, "col": 14, "self_used": False},
                {"path": "b.zx", "kind": "constant", "name": "used_in_m2", "line": 3, "col": 14, "self_used": False},
                {"path": "b.zx", "kind": "type", "name": "DeadType", "line": 4, "col": 13, "self_used": False},
                {"path": "b.zx", "kind": "constant", "name": "self_const", "line": 5, "col": 14, "self_used": True},
            ],
        }
        m2 = {
            "all_files": ["c.zx", "b.zx", "dead.zx"],
            "reachable_files": ["c.zx", "b.zx"],
            "entry_files": ["c.zx"],
            "wildcards": [],
            "referenced": [{"path": "b.zx", "name": "used_in_m2"}],
            "exports": [],
        }
        m_cli = {
            "all_files": ["compiler_rules/compiled/alias.zx", "package_rules/lock/item.zx", "arguments/run.zx"],
            "reachable_files": ["compiler_rules/compiled/alias.zx", "arguments/run.zx"],
            "entry_files": ["arguments/run.zx"],
            "wildcards": [],
            "referenced": [],
            "exports": [],
        }
        m_pkgs = {
            "all_files": ["lock/item.zx"],
            "reachable_files": ["lock/item.zx"],
            "entry_files": ["lock/item.zx"],
            "wildcards": [],
            "referenced": [],
            "exports": [],
        }
        m_compiler_alias = {
            "all_files": ["zx/modules/compiled/alias.zx"],
            "reachable_files": [],
            "entry_files": [],
            "wildcards": [],
            "referenced": [],
            "exports": [],
        }
        m_test = {
            "all_files": ["core/u64_map/index.zx", "probe/plan.zx", "fixtures/type_parser/source.rx"],
            "reachable_files": ["core/u64_map/index.zx", "probe/plan.zx"],
            "entry_files": ["core/u64_map/index.zx", "probe/build.rx"],
            "wildcards": ["probe/wild.zx"],
            "referenced": [
                {"path": "core/u64_map/index.zx", "name": "init"},
                {"path": "probe/plan.zx", "name": "Plan"},
            ],
            "exports": [
                {"path": "core/u64_map/index.zx", "kind": "type", "name": "Map", "line": 1, "col": 13, "self_used": False},
                {"path": "fixtures/type_parser/source.rx", "kind": "type", "name": "Dead", "line": 1, "col": 13, "self_used": False},
            ],
        }

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            p1 = root / "m1.json"
            p2 = root / "m2.json"
            p1.write_text(json.dumps(m1), encoding="utf-8")
            p2.write_text(json.dumps(m2), encoding="utf-8")

            merge_res = self._run_zxc(["report-unreferenced", "--reports", str(p1), str(p2), "--json", "--fail-on-findings"], REPO_ROOT)
            self.assertEqual(merge_res.returncode, 1, f"expected exit 1:\n{merge_res.stderr}")
            merged = json.loads(merge_res.stdout)
            self.assertEqual(merged["unreferenced_files"], ["dead.zx"])
            self.assertEqual([d["name"] for d in merged["unreferenced_exports"]], ["DeadType"])

            p_comp = root / "comp.json"
            p_cli = root / "cli.json"
            p_pkgs = root / "pkgs.json"
            p_test = root / "test.json"
            p_comp.write_text(json.dumps(m_compiler_alias), encoding="utf-8")
            p_cli.write_text(json.dumps(m_cli), encoding="utf-8")
            p_pkgs.write_text(json.dumps(m_pkgs), encoding="utf-8")
            p_test.write_text(json.dumps(m_test), encoding="utf-8")

            pkg_res = self._run_zxc(
                [
                    "report-unreferenced",
                    "--reports",
                    str(p_comp),
                    f"cli={p_cli}",
                    f"pkgs={p_pkgs}",
                    f"test={p_test}",
                    "--json",
                    "--fail-on-findings",
                ],
                REPO_ROOT,
            )
            self.assertEqual(pkg_res.returncode, 0, f"expected scope normalization clean exit 0:\n{pkg_res.stdout}\n{pkg_res.stderr}")
            pkg_merged = json.loads(pkg_res.stdout)
            self.assertEqual(pkg_merged["unreferenced_files"], [])
            self.assertEqual(pkg_merged["unreferenced_exports"], [])

            warns = rules.summarize_unreferenced_reports([str(p1)])
            self.assertTrue(any("dead.zx" in w for w in warns))
            self.assertTrue(any("used_in_m2" in w for w in warns))

            clean_p = root / "clean.json"
            clean_p.write_text(
                json.dumps(
                    {
                        "all_files": ["a.zx"],
                        "reachable_files": ["a.zx"],
                        "entry_files": ["a.zx"],
                        "wildcards": [],
                        "referenced": [],
                        "exports": [],
                    }
                ),
                encoding="utf-8",
            )
            fail_res = subprocess.run(
                [sys.executable, str(REPO_ROOT / "scripts" / "check_repo_rules.py"), "--report-unreferenced-json", str(p1)],
                cwd=str(REPO_ROOT),
                text=True,
                capture_output=True,
            )
            self.assertNotEqual(fail_res.returncode, 0, f"expected check_repo_rules fail:\n{fail_res.stderr}")
            self.assertIn("REPO_RULES=FAIL", fail_res.stderr)

            pass_res = subprocess.run(
                [sys.executable, str(REPO_ROOT / "scripts" / "check_repo_rules.py"), "--report-unreferenced-json", str(clean_p)],
                cwd=str(REPO_ROOT),
                text=True,
                capture_output=True,
            )
            self.assertEqual(pass_res.returncode, 0, f"expected check_repo_rules pass:\n{pass_res.stderr}")
            self.assertIn("REPO_RULES=PASS", pass_res.stdout)

            audit_fail = subprocess.run(
                [sys.executable, str(REPO_ROOT / "skills" / "codex-executor" / "scripts" / "audit_wave.py"), "--diagnosis-gate", "--unreferenced-json", str(p1)],
                cwd=str(REPO_ROOT),
                text=True,
                capture_output=True,
            )
            self.assertNotEqual(audit_fail.returncode, 0)
            self.assertIn("unref_repo(", audit_fail.stdout)

            audit_pass = subprocess.run(
                [sys.executable, str(REPO_ROOT / "skills" / "codex-executor" / "scripts" / "audit_wave.py"), "--diagnosis-gate", "--unreferenced-json", str(clean_p)],
                cwd=str(REPO_ROOT),
                text=True,
                capture_output=True,
            )
            self.assertEqual(audit_pass.returncode, 0, f"expected audit_wave pass:\n{audit_pass.stdout}\n{audit_pass.stderr}")
            self.assertIn("unref_repo=0f/0e", audit_pass.stdout)

    def test_zxc_check_report_unreferenced_zx_and_rx(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "pkg.yaml").write_text("name: sample_unref\nversion: 0.1.0\nentry: main.zx\n", encoding="utf-8")
            (root / "dep.zx").write_text(
                "export const used_const: u64 = 1\n\n"
                "export const dead_const: u64 = 2\n\n"
                "export enum DeadEnum { A, B }\n\n"
                "export type Input = u64\n\n"
                "export type Output = u64\n\n"
                "export default function (in: Input): Output {\n"
                "    return in + used_const\n"
                "}\n",
                encoding="utf-8",
            )
            (root / "unused.zx").write_text(
                "export type Dead = u64\n",
                encoding="utf-8",
            )
            (root / "main.zx").write_text(
                "import dep from \"./dep\"\n"
                "import { used_const } from \"./dep\"\n\n"
                "export const main_export: u64 = 3\n\n"
                "export type Input = u64\n\n"
                "export type Output = u64\n\n"
                "export default function (in: Input): Output {\n"
                "    return dep(in) + used_const\n"
                "}\n",
                encoding="utf-8",
            )
            res = self._run_zxc(["check", "main.zx", "--project", "pkg.yaml", "--report-unreferenced"], root)
            self.assertEqual(res.returncode, 0, f"zxc check failed:\n{res.stderr}")
            self.assertIn("unused.zx:1:1: warning[unreferenced-file]", res.stderr)
            self.assertIn("warning[unreferenced-export]: exported constant 'dead_const'", res.stderr)
            self.assertIn("warning[unreferenced-export]: exported enum 'DeadEnum'", res.stderr)
            self.assertNotIn("used_const", res.stderr)
            self.assertNotIn("main_export", res.stderr)
            self.assertNotIn("'Input'", res.stderr)
            self.assertNotIn("'Output'", res.stderr)

            (root / "types.zx").write_text(
                "export type UsedPair = { v: u64 }\n\n"
                "export type DeadPair = { v: u64 }\n",
                encoding="utf-8",
            )
            (root / "flow.rx").write_text(
                "<Module>\n"
                "    <Type from=\"types\" as=\"T\" />\n"
                "    <Args in={T.UsedPair} out={u64} />\n"
                "    <Call fn=\"dep\" in={$in.v} />\n"
                "    <Return value={$ctx.dep} />\n"
                "</Module>\n",
                encoding="utf-8",
            )
            res_rx = self._run_zxc(["check", "flow.rx", "--project", "pkg.yaml", "--report-unreferenced"], root)
            self.assertEqual(res_rx.returncode, 0, f"zxc check rx failed:\n{res_rx.stderr}")
            self.assertIn("unused.zx:1:1: warning[unreferenced-file]", res_rx.stderr)
            self.assertIn("warning[unreferenced-export]: exported type 'DeadPair'", res_rx.stderr)
            self.assertNotIn("UsedPair", res_rx.stderr)

            res_fail = self._run_zxc(["check", "main.zx", "--project", "pkg.yaml", "--report-unreferenced", "--fail-on-findings"], root)
            self.assertEqual(res_fail.returncode, 1, f"expected --fail-on-findings exit 1:\n{res_fail.stderr}")

            (root / "unused.zx").unlink()
            (root / "flow.rx").unlink()
            (root / "types.zx").unlink()
            (root / "dep.zx").write_text(
                "export const used_const: u64 = 1\n\n"
                "export type Input = u64\n\n"
                "export type Output = u64\n\n"
                "export default function (in: Input): Output {\n"
                "    return in + used_const\n"
                "}\n",
                encoding="utf-8",
            )
            res_clean = self._run_zxc(["check", "main.zx", "--project", "pkg.yaml", "--report-unreferenced", "--fail-on-findings"], root)
            self.assertEqual(res_clean.returncode, 0, f"expected clean exit 0:\n{res_clean.stderr}")

    def test_compiler_source_templates_gate(self) -> None:
        import check_repo_rules

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            zx_file = root / "packages/compiler/src/rx/analysis/state_hooks/bad.zx"
            zx_file.parent.mkdir(parents=True, exist_ok=True)
            zx_file.write_text(
                'export default function (in: u64): string {\n    return `export default function (in: u64): u64 { return ${in} }`\n}\n',
                encoding="utf-8",
            )
            zig_tpl = root / "packages/compiler/src/zx/bad_tpl.zig"
            zig_tpl.parent.mkdir(parents=True, exist_ok=True)
            zig_tpl.write_text(
                'const s = "// __ZX_APPLY_TYPES__";\nconst m = "std:synthetic";\n',
                encoding="utf-8",
            )
            zig_parse = root / "packages/compiler/src/rx/analysis/project/bad_parse.zig"
            zig_parse.parent.mkdir(parents=True, exist_ok=True)
            zig_parse.write_text(
                "pub fn f() !void {\n    _ = try frontend.parseModule(alloc, src, path);\n}\n",
                encoding="utf-8",
            )
            test_ok = root / "packages/compiler/src/rx/analysis/foo_test.zig"
            test_ok.write_text(
                'test "ok" {\n    const s = "export default function () {}";\n    _ = frontend.parseModule(a, s, "x");\n}\n',
                encoding="utf-8",
            )
            clean_zx = root / "packages/compiler/src/rx/analysis/state_hooks/clean.zx"
            clean_zx.write_text(
                "export default function (in: u64): u64 {\n    return in\n}\n",
                encoding="utf-8",
            )

            errs = check_repo_rules.check_compiler_source_templates(
                root,
                [
                    "packages/compiler/src/rx/analysis/state_hooks/bad.zx",
                    "packages/compiler/src/zx/bad_tpl.zig",
                    "packages/compiler/src/rx/analysis/project/bad_parse.zig",
                    "packages/compiler/src/rx/analysis/foo_test.zig",
                    "packages/compiler/src/rx/analysis/state_hooks/clean.zx",
                ],
            )
            self.assertEqual(len(errs), 4, f"unexpected gate errors: {errs}")
            self.assertTrue(any("bad.zx:2" in e for e in errs))
            self.assertTrue(any("bad_tpl.zig:1" in e for e in errs))
            self.assertTrue(any("bad_tpl.zig:2" in e for e in errs))
            self.assertTrue(any("bad_parse.zig:2" in e for e in errs))
            self.assertFalse(any("foo_test.zig" in e or "clean.zx" in e for e in errs))

    def test_core_no_comments_gate(self) -> None:
        import check_repo_rules

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            samples = {
                "packages/genz/src/bad_line.zx": "// bad\nexport type X = u64\n",
                "packages/compiler/src/bad_block.zx": "export type X = /* bad */ u64\n",
                "packages/std/interfaces/bad.d.zx": "/// doc\nexport type X = u64\n",
                "packages/cli/src/bad_tpl.zx": "export default function (v: string): string {\n    return `ok ${/* c */ v}`\n}\n",
                "packages/lint/src/bad.rx": "<!-- rx -->\n<Module><Return value={1} /></Module>\n",
                "packages/core/src/bad_expr.rx": "<Module><Return value={/* x */ 1} /></Module>\n",
                "packages/genz/src/clean.zx": (
                    'import bytes from "std:bytes"\n'
                    "export default function (v: string): string {\n"
                    '    const a = "https://example.com /* ok */"\n'
                    '    const b = b"// bytes"\n'
                    "    const s: u8 = '/'\n"
                    "    const t = `// ${v} /* ok */`\n"
                    "    const n = `outer ${`// inner`} end`\n"
                    "    return bytes.isEmpty(b) && s == '/' ? t : a\n"
                    "}\n"
                ),
                "packages/cli/src/clean.rx": '<Module><Call fn="x" in={{ u: "<!-- ok -->", s: `// ${1}` }} /></Module>\n',
                "packages/test/tests/ignored.zx": "// allowed in tests\nexport type X = u64\n",
            }
            for rel, content in samples.items():
                p = root / rel
                p.parent.mkdir(parents=True, exist_ok=True)
                p.write_text(content, encoding="utf-8")

            errs = check_repo_rules.check_core_no_comments(root, list(samples.keys()))
            self.assertEqual(len(errs), 6, f"unexpected gate errors: {errs}")
            for bad in ("bad_line.zx:1:1:", "bad_block.zx:1:17:", "bad.d.zx:1:1:", "bad_tpl.zx:2:18:", "bad.rx:1:1:", "bad_expr.rx:1:24:"):
                self.assertTrue(any(bad in e for e in errs), f"missing {bad} in {errs}")
            self.assertFalse(any("clean.zx" in e or "clean.rx" in e or "ignored.zx" in e for e in errs))

    def test_core_no_byte_strings_gate(self) -> None:
        import check_repo_rules

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            samples = {
                "packages/genz/src/bad.zx": 'export default function (): u8[] {\n    return b"GET "\n}\n',
                "packages/cli/src/bad.rx": '<Module><Call fn="x" in={{ bs: b"ok" }} /></Module>\n',
                "packages/compiler/src/bad_tpl.zx": 'export default function (s: string): u8[] {\n    return `x ${b"ok"}` .bytes\n}\n',
                "packages/genz/src/clean.zx": (
                    "export default function (): u8[] {\n"
                    '    const label = "b\\"quoted\\""\n'
                    '    const ch: u8 = \'"\'\n'
                    '    const sub_id = label.bytes\n'
                    "    const t = `ok ${sub_id.length}`\n"
                    '    const xs: u8[] = "hello"\n'
                    "    return xs.length.isPositive && t.isNotEmpty && ch != 0 ? xs : label.bytes\n"
                    "}\n"
                ),
                "packages/cli/src/clean.rx": '<Module><Call fn="x" in={{ s: "b\\"ok\\"", xs: "hello".bytes }} /></Module>\n',
                "packages/test/tests/ignored.zx": 'export default function (): u8[] {\n    return b"allowed_in_tests"\n}\n',
            }
            for rel, content in samples.items():
                p = root / rel
                p.parent.mkdir(parents=True, exist_ok=True)
                p.write_text(content, encoding="utf-8")

            errs = check_repo_rules.check_core_no_byte_strings(root, list(samples.keys()))
            self.assertEqual(len(errs), 3, f"unexpected gate errors: {errs}")
            for bad in ("bad.zx:2:12:", "bad.rx:1:32:", "bad_tpl.zx:2:17:"):
                self.assertTrue(any(bad in e for e in errs), f"missing {bad} in {errs}")
            self.assertFalse(any("clean.zx" in e or "clean.rx" in e or "ignored.zx" in e for e in errs))

    def test_core_zx_line_limit_gate(self) -> None:
        import check_repo_rules

        def lines_text(n: int) -> str:
            return "".join(f"const v{i}: u64 = {i}\n" for i in range(n))

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            samples = {
                "packages/genz/src/over.zx": lines_text(361),
                "packages/genz/src/exact.zx": lines_text(360),
                "packages/std/interfaces/long.d.zx": lines_text(400),
                "packages/cli/src/long.rx": lines_text(400),
                "packages/test/tests/long.zx": lines_text(400),
            }
            for rel, content in samples.items():
                p = root / rel
                p.parent.mkdir(parents=True, exist_ok=True)
                p.write_text(content, encoding="utf-8")

            errs = check_repo_rules.check_core_zx_line_limit(root, list(samples.keys()))
            self.assertEqual(len(errs), 1, f"unexpected gate errors: {errs}")
            self.assertIn("packages/genz/src/over.zx: length: 361 lines", errs[0])

    def test_core_barrel_rules_gate(self) -> None:
        import check_repo_rules

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            samples = {
                "packages/genz/pkg.yaml": "name: genz\nversion: 1.0.0\nentry: src/main.zx\n",
                "packages/genz/src/util/index.zx": 'export { default as one } from "./one"\nexport { default as two } from "./two"\n',
                "packages/genz/src/util/one.zx": "export default function (): u64 { return 1 }\n",
                "packages/genz/src/util/two.zx": "export default function (): u64 { return 2 }\n",
                "packages/genz/src/bag/a.zx": "export default function (): u64 { return 1 }\n",
                "packages/genz/src/bag/b.zx": "export default function (): u64 { return 2 }\n",
                "packages/genz/src/types/index/index.zx": 'export { default as a } from "./a"\nexport { default as b } from "./b"\n',
                "packages/genz/src/bad_prefer.zx": 'import a from "./bag/a"\nimport b from "./bag/b"\n',
                "packages/genz/src/bad_bypass.zx": 'import one from "./util/one"\n',
                "packages/genz/src/bad_explicit.zx": 'import { a } from "./bag/index"\n',
                "packages/genz/src/bad_self.zx": 'import cur from "./index"\n',
                "packages/genz/src/types/good_sub.zx": 'import { a, b } from "./index"\n',
                "packages/genz/src/util/good_sib.zx": 'import one from "./one"\nimport two from "./two"\n',
                "packages/genz/src/bad_shell/index.zx": 'export { default as one } from "../util/one"\n',
                "packages/genz/src/bad.rx": '<Module><Call fn="index.run" /><Call module="../util/index" /></Module>\n',
                "packages/genz/src/clean.d.zx": 'import a from "./bag/a"\nimport b from "./bag/b"\n',
                "packages/test/src/ignored.zx": 'import a from "./bag/a"\nimport b from "./bag/b"\n',
            }
            for rel, content in samples.items():
                p = root / rel
                p.parent.mkdir(parents=True, exist_ok=True)
                p.write_text(content, encoding="utf-8")

            errs = check_repo_rules.check_core_barrel_rules(root, list(samples.keys()))
            for expected in (
                "bad_prefer.zx:2: prefer-barrel-import",
                "bad_bypass.zx:1: no-barrel-bypass",
                "bad_explicit.zx:1: barrel-explicit-index",
                "bad_self.zx:1: barrel-self-import",
                "bad_shell/index.zx:1: barrel-local-exports-only",
                "bad_shell/index.zx:1: barrel-min-sources",
                "bad.rx:",
            ):
                self.assertTrue(any(expected in e for e in errs), f"missing {expected} in {errs}")
            for clean in ("util/index.zx", "good_sub.zx", "good_sib.zx", "clean.d.zx", "ignored.zx"):
                self.assertFalse(any(clean in e for e in errs), f"unexpected {clean} error in {errs}")


if __name__ == "__main__":
    unittest.main()
