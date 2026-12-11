#!/usr/bin/env python3
"""
Unit & compiler-proof tests for scripts/check_repo_rules.py and zxc's built-in enforcers.
"""

from __future__ import annotations

import os
import subprocess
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

    def test_fmt_check_detects_unformatted_zx(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            f = root / "unformatted.zx"
            f.write_text("export default function (in: u64): u64 {\nreturn in\n}\n", encoding="utf-8")
            res = self._run_zxc(["fmt", str(f), "--check"], root)
            self.assertNotEqual(res.returncode, 0, "zxc fmt --check must reject bad indentation")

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


if __name__ == "__main__":
    unittest.main()
