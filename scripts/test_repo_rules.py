#!/usr/bin/env python3
"""
Python repository rules and audit integration tests.
"""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

REPO_ROOT = Path(__file__).resolve().parent.parent
AUDIT = REPO_ROOT / "skills/codex-executor/scripts/audit_wave.py"
sys.path.insert(0, str(REPO_ROOT / "scripts"))

import check_repo_rules as rules  # noqa: E402
import smoke_stage1  # noqa: E402


class SmokeRssTests(unittest.TestCase):
    def history(self, *records: str) -> list[tuple[int, float]]:
        with tempfile.TemporaryDirectory() as tmp:
            waves = Path(tmp)
            for wid, record in enumerate(records, 1):
                (waves / f"wave-{wid}.md").write_text(record, encoding="utf-8")

            return smoke_stage1.load_rss_history(waves)

    def test_explicit_rss_formats(self):
        history = self.history(
            "max_rss=271 / 269 / 268 MB",
            "`smoke_stage1.py`: wall 10.56s (avg 10.57s), `max_rss 270 / 268 / 269 MB`",
            "smoke_stage1: 250MB; max_rss: 254.5 MiB",
        )
        self.assertEqual(history, [(1, 808 / 3), (2, 269.0), (3, 254.5)])

    def test_compact_rss_samples(self):
        history = self.history(
            "3x idle `smoke_stage1.py`: **`9.97s / 251MB`**, **`10.03s / 252MB`**, "
            "**`10.09s / 253MB`** (direct vs `w645-stage3` `10.23–10.32s / 253–255MB`: `-2MB` RSS);",
            "`smoke_stage1`: `10.05s / 254.5MB`",
            "smoke_stage1.py: `251 / 252 MiB`, `255MB`",
            "`smoke_stage1(3x)=10.39s/277MB, 10.35s/277MB, 10.35s/268MB` (`11804 modules`)",
        )
        self.assertEqual(history, [(1, 252.0), (2, 254.5), (3, 758 / 3), (4, 274.0)])

    def test_only_primary_smoke_measurements_count(self):
        history = self.history(
            "`14.15 MiB` 3x idle `smoke_stage1.py`: `10.1s/254MiB`, -2MB, +4MB; bench 18MB",
            "smoke_stage1: -12.5MB, +24MB\nother 123MB",
            "bench 15.5 MiB",
            "smoke_stage1.py: 11.22s / 425MB / 12.97MB",
            "smoke_stage1.py: 540 MB -> 528 MB",
            "smoke_stage1: 502 MB to 239–243 MB\nsmoke_stage1 -> 7.34s / 243MB, 6.58s / 239MB",
        )
        self.assertEqual(history, [(1, 254.0), (4, 425.0), (6, 241.0)])

    def test_full_sample_set_takes_precedence_over_summary_low(self):
        history = self.history(
            "`smoke_stage1` wall time to `10.17–10.20s` / `264 MB` (15w RSS low).\n"
            "3x idle `smoke_stage1.py`: `10.17s / 264MB`, `10.20s / 264MB`, `10.20s / 267MB`"
        )
        self.assertEqual(history, [(1, 265.0)])

    def test_spike_requires_both_thresholds(self):
        _, breach = smoke_stage1.evaluate_rss_curve(276.0, [(1, 250.0)])
        self.assertIn("rss_curve_spike", breach)

        self.assertIsNone(smoke_stage1.evaluate_rss_curve(275.0, [(1, 250.0)])[1])
        self.assertIsNone(smoke_stage1.evaluate_rss_curve(432.0, [(1, 400.0)])[1])

    def test_climb_requires_three_steps_of_at_least_three_mb(self):
        history = [(1, 250.0), (2, 253.0), (3, 256.0)]
        _, breach = smoke_stage1.evaluate_rss_curve(259.0, history)
        self.assertIn("rss_curve_monotonic_climb", breach)
        self.assertIsNone(smoke_stage1.evaluate_rss_curve(258.9, history)[1])

    def test_classify_wave_profile_variants_and_pitfalls(self):
        w665_style = (
            "- **Metrics**: `stage2==stage3=14.41 MiB (15,114,448 B, -Dgenerated-partitions=0 "
            "single-partition, stage0=w659-stage3)` | `zxc_fast=31,157,360 B` | "
            "`smoke_stage1(3x, single-partition)=10.29s/255MB, 10.24s/254MB, 10.30s/255MB`"
        )
        w668_style = (
            "- **Conclusion**: 单分区 `ReleaseSmall` 三阶段自编译 `w668-stage1`，并通过新版 `ReleaseFast` 主程序重编\n"
            "- **Metrics**: `stage1==stage2==stage3=14.49 MiB (15,196,560 B, -Doptimize=ReleaseSmall "
            "-Dgenerated-partitions=0)` | `zxc_fast=31,272,432 B` | "
            "`smoke_stage1(3x, ReleaseSmall)=10.91s/256MB, 10.58s/256MB, 10.69s/256MB`"
        )
        w654_style = (
            "- **Metrics**: Monolithic ReleaseSmall `w654-stage2 == w654-stage3` bit-exact **`14,950,224 B`** "
            "(`14.26 MiB`); default root `./zig-out/bin/zxc` (`ReleaseFast`, default 4 partitions) **`30,807,968 B`**; "
            "3x idle `smoke_stage1.py`: **`10.00s / 252MB`**"
        )
        w666_style = (
            "- **Metrics**: `stage1_wall=7.43s` | `max_rss=259MB` | "
            "`stage1_bin=22,502,160 B (21.46 MiB)` | `zxc_fast=31,174,080 B`"
        )
        w667_explicit = (
            "- **Metrics**: `stage1` `-Doptimize=ReleaseFast -Dgenerated-partitions=0`: "
            "`max_rss=261MB` | `stage1_bin=21.57 MiB`"
        )
        part_small = (
            "- **Metrics**: `stage1_bin=15.91 MiB (16,686,144 B, default 4 partitions, stage0=w659-stage3)` | "
            "`smoke_stage1(3x)=10.39s/277MB`"
        )
        part_fast = (
            "- **Metrics**: `stage1` `-Doptimize=ReleaseFast -Dgenerated-partitions=4` (`4分区`): `max_rss=284MB`"
        )
        untagged = "max_rss=271 MB"

        self.assertEqual(smoke_stage1.classify_wave_profile(w665_style), "release-small-mono")
        self.assertEqual(smoke_stage1.classify_wave_profile(w668_style), "release-small-mono")
        self.assertEqual(smoke_stage1.classify_wave_profile(w654_style), "release-small-mono")
        self.assertEqual(smoke_stage1.classify_wave_profile(w666_style), "release-fast-mono")
        self.assertEqual(smoke_stage1.classify_wave_profile(w667_explicit), "release-fast-mono")
        self.assertEqual(smoke_stage1.classify_wave_profile(part_small), "release-small-part")
        self.assertEqual(smoke_stage1.classify_wave_profile(part_fast), "release-fast-part")
        self.assertEqual(smoke_stage1.classify_wave_profile(untagged), "default")

    def test_load_rss_history_separates_profiles(self):
        with tempfile.TemporaryDirectory() as tmp:
            waves = Path(tmp)
            (waves / "wave-663.md").write_text(
                "Monolithic ReleaseSmall `w663-stage1` `14.29 MiB`; root `./zig-out/bin/zxc` (`ReleaseFast`); "
                "`smoke_stage1`: `10.10s / 252MB`",
                encoding="utf-8",
            )
            (waves / "wave-664.md").write_text(
                "`stage1_bin=15.91 MiB (16,686,144 B, default 4 partitions)` | `smoke_stage1`: `10.39s/274MB`",
                encoding="utf-8",
            )
            (waves / "wave-665.md").write_text(
                "`stage2==stage3=14.41 MiB (-Dgenerated-partitions=0)` | `zxc_fast=31,157,360 B` | "
                "`smoke_stage1(3x, single-partition)=10.29s/254MB`",
                encoding="utf-8",
            )
            (waves / "wave-666.md").write_text(
                "`max_rss=259MB` | `stage1_bin=22,502,160 B (21.46 MiB)`",
                encoding="utf-8",
            )
            (waves / "wave-667.md").write_text(
                "`max_rss=261MB` | `stage1_bin=22,617,072 B (21.57 MiB)`",
                encoding="utf-8",
            )

            small_hist = smoke_stage1.load_rss_history(waves, profile="release-small-mono")
            fast_hist = smoke_stage1.load_rss_history(waves, profile="release-fast-mono")
            part_hist = smoke_stage1.load_rss_history(waves, profile="release-small-part")
            all_hist = smoke_stage1.load_rss_history(waves)

            self.assertEqual(small_hist, [(663, 252.0), (665, 254.0)])
            self.assertEqual(fast_hist, [(666, 259.0), (667, 261.0)])
            self.assertEqual(part_hist, [(664, 274.0)])
            self.assertEqual(len(all_hist), 5)

            # Comparing a 256MB ReleaseSmall run against release-small-mono does not see 259/261MB or 274MB.
            summary, breach = smoke_stage1.evaluate_rss_curve(256.0, small_hist, profile="release-small-mono")
            self.assertIsNone(breach)
            self.assertIn("[smoke_stage1] rss_curve[release-small-mono]: ", summary)
            self.assertIn("vs w665: +2MB/+0.8%", summary)

    def test_detect_binary_profile_and_cli_args(self):
        self.assertEqual(smoke_stage1.detect_binary_profile(14.49), "release-small-mono")
        self.assertEqual(smoke_stage1.detect_binary_profile(18.49), "release-small-mono")
        self.assertEqual(smoke_stage1.detect_binary_profile(18.50), "release-fast-mono")
        self.assertEqual(smoke_stage1.detect_binary_profile(21.57), "release-fast-mono")
        self.assertEqual(
            smoke_stage1.detect_binary_profile(14.49, explicit_profile="release-small-part"),
            "release-small-part",
        )
        self.assertEqual(
            smoke_stage1.detect_binary_profile(21.57, explicit_profile="release-fast-part"),
            "release-fast-part",
        )
        self.assertEqual(smoke_stage1.parse_args([]).profile, "auto")
        self.assertEqual(smoke_stage1.parse_args(["--profile", "release-fast-part"]).profile, "release-fast-part")

    def test_evaluate_rss_curve_profile_label(self):
        summary_prof, breach_prof = smoke_stage1.evaluate_rss_curve(
            256.0, [(665, 255.0)], profile="release-small-mono"
        )
        self.assertIsNone(breach_prof)
        self.assertTrue(summary_prof.startswith("[smoke_stage1] rss_curve[release-small-mono]: "))

        summary_plain, breach_plain = smoke_stage1.evaluate_rss_curve(256.0, [(665, 255.0)])
        self.assertIsNone(breach_plain)
        self.assertTrue(summary_plain.startswith("[smoke_stage1] rss_curve: "))

    def test_mixed_mono_and_informational_part_metrics_with_explicit_tag(self):
        record = (
            "- **Metrics**: `ReleaseSmall -Dgenerated-partitions=0`, "
            "`smoke_stage1[release-small-mono]=12.72s, 294MB, 16.25MB, mods=12244 fns=7321, PASS` "
            "| `-Dgenerated-partitions=4: build 19s, bin=17.98MB, smoke[release-small-part]=12.36s, 305MB`"
        )
        self.assertEqual(smoke_stage1.classify_wave_profile(record), "release-small-mono")
        self.assertEqual(smoke_stage1._rss_samples(record), [294.0])
        self.assertEqual(smoke_stage1._wall_samples(record), [12.72])
        with tempfile.TemporaryDirectory() as tmp:
            waves = Path(tmp)
            (waves / "wave-735.md").write_text(record, encoding="utf-8")
            self.assertEqual(
                smoke_stage1.load_rss_history(waves, profile="release-small-mono"),
                [(735, 294.0)],
            )
            self.assertEqual(
                smoke_stage1.load_wall_history(waves, profile="release-small-mono"),
                [(735, 12.72, 12244, 7321)],
            )
            self.assertEqual(
                smoke_stage1.load_rss_history(waves, profile="release-small-part"),
                [],
            )

    def test_mixed_mono_and_informational_part_metrics_without_explicit_tag(self):
        record = (
            "- **Metrics**: `ReleaseSmall -Dgenerated-partitions=0, "
            "smoke_stage1=12.72s, 294MB, 16.25MB, mods=12244 fns=7321, PASS` "
            "| `stage1 -Dgenerated-partitions=4: build 19s, bin=17.98MB, 305MB`"
        )
        self.assertEqual(smoke_stage1.classify_wave_profile(record), "release-small-mono")

        split_clause_record = (
            "- **Metrics**: `stage1 ReleaseSmall -Dgenerated-partitions=0`; "
            "`smoke_stage1=12.72s, 294MB, 16.25MB, PASS` "
            "| `stage1 -Dgenerated-partitions=4: build 19s, bin=17.98MB, 305MB`"
        )
        self.assertEqual(
            smoke_stage1.classify_wave_profile(split_clause_record),
            "release-small-mono",
        )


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
                "packages/compiler/src/zx/good_name.zig",
                "packages/compiler/src/zx/BadName.zig",
                "packages/compiler/src/zx/BadName.zx",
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

    def test_compiler_source_templates_gate(self) -> None:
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

            errs = rules.check_compiler_source_templates(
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

    def test_multiline_patterns_ignore_strings_and_comments(self):
        code = r'''// pub fn commit(
const s = "switch (p.kind)";
    \\ .path = RawCode
pub // comment
fn commit
() void { switch (
    p . action) {} }
'''
        counts = rules.zig_counts("packages/compiler/build/entries.zig", code)
        self.assertEqual(counts["commit_fn"], 1)
        self.assertEqual(counts["op_switch"], 1)
        self.assertEqual(counts["entries"], 0)
        self.assertEqual(rules.zig_counts("packages/genz/src/x.zig", code)["RawCode"], 0)
        self.assertFalse(rules.check_overflow_to_oom_diff('+// error.Overflow => error.OutOfMemory'))
        self.assertTrue(rules.check_overflow_to_oom_diff('+error.Overflow =>\n+ return error.OutOfMemory,'))

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "app.ts").write_text(
                '/*\n#private\n*/ const s = "void fn()"; // x: any\n'
                'type API = {\n reset(): void\n close(): void\n}\n'
                'let x: /* type */\n any;\nvoid\n fn();\n'
            )
            self.assertEqual(len(rules.check_ts_conventions(root, ["app.ts"])), 2)

    @patch("check_repo_rules.subprocess.run")
    def test_lint_proxy(self, run):
        root = Path(sys.executable).parent
        run.return_value = subprocess.CompletedProcess([], 0)
        self.assertEqual(rules.check_zxc_lint(root, ["src"], sys.executable), [])
        self.assertEqual(run.call_args.args[0], [sys.executable, "lint", "src", "--no-comments"])
        self.assertEqual(run.call_args.kwargs["env"]["ZXC_RESIDENT_GENERATOR"], "0")

        run.return_value = subprocess.CompletedProcess([], 1, "", "error: invalid\n")
        self.assertEqual(rules.check_zxc_lint(root, ["src"], sys.executable), ["error: invalid"])
        self.assertTrue(rules.check_zxc_lint(root, ["src"], "/nonexistent/zxc"))
        self.assertFalse(rules.check_zxc_lint(root, ["src"], "/nonexistent/zxc", skip=True))

    @patch("check_repo_rules._run_native_unreferenced", return_value=["unused export"])
    def test_report_warning_proxy(self, native):
        with patch.dict("os.environ", ZXC_BIN=sys.executable):
            self.assertEqual(rules.summarize_unreferenced_reports([__file__]), ["WARN: unused export"])
        self.assertIn("--fail-on-findings", native.call_args.args[0])


class AuditTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        rules.run_git(self.root, ["init", "-q"])
        self.zig = self.root / "packages/example/src/a.zig"
        self.zig.parent.mkdir(parents=True)
        self.zig.write_text("// line\n" * 60)
        rules.run_git(self.root, ["add", "."])
        self.base = rules.run_git(self.root, ["write-tree"]).stdout.strip()
        self.plan = self.root / "docs/自举执行计划/plans/plan-001.md"
        self.plan.parent.mkdir(parents=True)
        self.plan.write_text("Plan\n")

    def audit(self, *options, expected=0):
        result = subprocess.run(
            [sys.executable, str(AUDIT), "-C", str(self.root), "--base", self.base, *options],
            text=True, capture_output=True, timeout=15,
        )
        self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
        return result.stdout

    def test_empty_and_tooling_changes(self):
        for gate in ("--wave-gate", "--diagnosis-gate"):
            self.assertIn("DIFF=EMPTY", self.audit(gate, expected=1))
        (self.root / "script.py").write_text("print(1)\n")
        output = self.audit("--diagnosis-gate")
        self.assertIn("AUDIT=PASS PLAN=OK DIFF=1", output)
        self.assertNotIn("POW=", output)
        self.assertNotIn("prot_empty", self.audit("--json"))
        self.plan.unlink()
        self.assertIn("PLAN=FAIL", self.audit("--diagnosis-gate", expected=1))

    def test_shared_rules_cover_untracked_directories(self):
        path = self.root / "packages/compiler/build/entries.zig"
        path.parent.mkdir(parents=True)
        path.write_text("pub fn\ncommit() void {}\n.path\n = 1,\n")
        (path.parent / "x.state.zx").write_text("state\n")
        (path.parent / "x_seed.zig").write_text("// growth\n")
        errors = rules.check_diff_governance(self.root, self.base)
        self.assertEqual(len(errors), 4, errors)
        report = json.loads(self.audit("--json", expected=1))
        self.assertEqual(report["hard_fails"], errors)

    def test_renamed_file_with_multiline_change(self):
        self.zig.write_text("// line\n" * 60 + "pub fn\nother() void {}\n")
        rules.run_git(self.root, ["add", str(self.zig)])
        self.base = rules.run_git(self.root, ["write-tree"]).stdout.strip()

        renamed = self.zig.with_name("renamed.zig")
        self.zig.rename(renamed)
        renamed.write_text(renamed.read_text().replace("other", "commit"))
        rules.run_git(self.root, ["add", "-A"])
        report = json.loads(self.audit("--json", expected=1))
        self.assertEqual(report["governance"]["commit_fn_net"], 1)
        self.assertEqual(report["prod_zig"]["del"], 1)
        self.assertFalse(report["prod_zig"]["deleted_files"])

    def test_diagnosis_limits(self):
        original = self.zig.read_text()
        self.zig.write_text(original + "// added\n" * 51)
        self.assertIn("AUDIT=PASS", self.audit("--diagnosis-gate"))
        self.assertIn("single_zig_cap", self.audit("--diagnosis-gate", "--cap", "50", expected=1))
        self.zig.write_text("// line\n" * 10)
        self.assertIn("migration_bypass", self.audit("--diagnosis-gate", expected=1))

        self.zig.with_suffix(".zx").write_text("export type T = u32\n")
        self.zig.write_text(original + "// added\n")
        self.assertIn("AUDIT=PASS", self.audit("--diagnosis-gate"))
        self.zig.write_text("// line\n" * 59)
        self.assertIn("migration_bypass", self.audit("--diagnosis-gate", expected=1))
        self.assertIn("AUDIT=PASS", self.audit("--wave-gate"))

    def test_same_directory_cohesive_consolidation(self):
        original = self.zig.read_text()
        b_zig = self.root / "packages/example/src/b.zig"
        other_zig = self.root / "packages/other/src/c.zig"
        other_zig.parent.mkdir(parents=True)
        b_zig.write_text("// b line\n" * 70)
        other_zig.write_text("// c line\n" * 70)
        rules.run_git(self.root, ["add", str(b_zig), str(other_zig)])
        self.base = rules.run_git(self.root, ["write-tree"]).stdout.strip()

        b_zig.unlink()
        self.zig.write_text(original + "// consolidated\n" * 65)
        self.assertIn("AUDIT=PASS", self.audit("--wave-gate", "--cap", "50"))
        self.assertIn("AUDIT=PASS", self.audit("--diagnosis-gate", "--allow-retire-only", "--cap", "50"))
        diag_fail = self.audit("--diagnosis-gate", "--cap", "50", expected=1)
        self.assertIn("migration_bypass", diag_fail)
        self.assertNotIn("single_zig_cap", diag_fail)

        self.zig.write_text(original + "// consolidated\n" * 75)
        self.assertIn("single_zig_cap", self.audit("--wave-gate", "--cap", "50", expected=1))
        self.assertIn("AUDIT=PASS", self.audit("--wave-gate"))
        self.assertIn("single_zig_cap", self.audit("--diagnosis-gate", "--allow-retire-only", "--cap", "50", expected=1))

        b_zig.write_text("// b line\n" * 70)
        other_zig.unlink()
        self.zig.write_text(original + "// consolidated\n" * 65)
        self.assertIn("single_zig_cap", self.audit("--wave-gate", "--cap", "50", expected=1))
        self.assertIn("single_zig_cap", self.audit("--diagnosis-gate", "--allow-retire-only", "--cap", "50", expected=1))

        other_zig.write_text("// c line\n" * 70)
        b_zig.unlink()
        seed_zig = self.root / "packages/example/src/x_seed.zig"
        seed_zig.write_text("// seed\n")
        self.assertIn("single_zig_cap", self.audit("--wave-gate", "--cap", "50", expected=1))

    def test_diagnosis_cohesive_host_cap(self):
        host = self.root / "packages/example/src/host.zig"
        host.write_text("// host\n" * 120)

        self.assertIn("AUDIT=PASS", self.audit("--diagnosis-gate"))
        self.assertIn("AUDIT=PASS", self.audit("--wave-gate"))

        fail_out = self.audit("--diagnosis-gate", "--cap", "50", expected=1)
        self.assertIn("single_zig_cap", fail_out)
        self.assertIn("--cohesive-host", fail_out)

        self.assertIn(
            "single_zig_cap",
            self.audit("--diagnosis-gate", "--cap", "50", "--cohesive-host", "packages/example/src/host.zig", expected=1),
        )

        self.plan.write_text("Plan\nApprove cohesive host: packages/example/src/host.zig\n")
        self.assertIn(
            "AUDIT=PASS",
            self.audit("--diagnosis-gate", "--cap", "50", "--cohesive-host", "packages/example/src/host.zig"),
        )
        self.assertIn(
            "single_zig_cap",
            self.audit("--wave-gate", "--cap", "50", "--cohesive-host", "packages/example/src/host.zig", expected=1),
        )

        host.write_text("// host\n" * 210)
        self.assertIn(
            "single_zig_cap",
            self.audit("--diagnosis-gate", "--cap", "50", "--cohesive-host", "packages/example/src/host.zig", expected=1),
        )

        host.write_text("// host\n" * 120)
        (self.root / "packages/example/src/x_seed.zig").write_text("// seed\n")
        self.assertIn(
            "single_zig_cap",
            self.audit("--diagnosis-gate", "--cap", "50", "--cohesive-host", "packages/example/src/host.zig", expected=1),
        )

    def test_same_directory_consolidation_cap_scales_with_deleted_lines(self):
        small_del = self.root / "packages/example/src/tiny.zig"
        unrelated_other = self.root / "packages/other/src/big.zig"
        unrelated_other.parent.mkdir(parents=True)
        small_del.write_text("// tiny\n" * 5)
        unrelated_other.write_text("// big\n" * 160)

        siblings = [self.root / f"packages/example/src/sib_{i}.zig" for i in range(4)]
        for sib in siblings:
            sib.write_text("// sib\n" * 45)
        other_trim = self.root / "packages/other/src/trim.zig"
        other_trim.write_text("// trim\n" * 40)

        rules.run_git(self.root, ["add", str(small_del), str(unrelated_other), *map(str, siblings), str(other_trim)])
        self.base = rules.run_git(self.root, ["write-tree"]).stdout.strip()

        # 1) Deleting a 5-line file while growing a sibling by +150 fails explicit cap 50 (150 > 55)
        # even when an unrelated deletion elsewhere keeps prod_zig_net <= 0.
        small_del.unlink()
        unrelated_other.unlink()
        self.zig.write_text("// line\n" * 60 + "// grown\n" * 150)
        fail_out = self.audit("--wave-gate", "--cap", "50", expected=1)
        self.assertIn("single_zig_cap", fail_out)

        # 2) Genuine same-directory consolidation: deleting 4 sibling files (180 lines)
        # while creating a 215-line consolidated host in that directory passes explicit cap 50 (215 <= 50 + 180)
        # when overall prod_zig_net <= 0.
        rules.run_git(self.root, ["checkout", "--", "."])
        for sib in siblings:
            sib.unlink()
        other_trim.unlink()
        host = self.root / "packages/example/src/consolidated.zig"
        host.write_text("// host\n" * 215)
        self.assertIn("AUDIT=PASS", self.audit("--wave-gate", "--cap", "50"))
        self.assertIn("AUDIT=PASS", self.audit("--diagnosis-gate", "--allow-retire-only", "--cap", "50"))


class SmokeWallCurveTests(unittest.TestCase):
    def test_load_wall_history_parses_formats_and_profiles(self):
        with tempfile.TemporaryDirectory() as tmp:
            waves = Path(tmp)
            (waves / "wave-1.md").write_text(
                "ReleaseSmall -Dgenerated-partitions=0 `smoke_stage1=11.94s, 273MB, 15.78MB, PASS`",
                encoding="utf-8",
            )
            (waves / "wave-2.md").write_text(
                "ReleaseSmall -Dgenerated-partitions=0 `smoke_stage1 3x=11.83–11.86s, 272–273MB`",
                encoding="utf-8",
            )
            (waves / "wave-3.md").write_text(
                "ReleaseFast -Dgenerated-partitions=0 `smoke_stage1=7.43s, 259MB, 21.46MB`",
                encoding="utf-8",
            )
            (waves / "wave-4.md").write_text(
                "ReleaseSmall -Dgenerated-partitions=0 `wall=12.12s max_rss=273MB mods=12125 fns=7126`",
                encoding="utf-8",
            )
            history = smoke_stage1.load_wall_history(waves, profile="release-small-mono")
            self.assertEqual(len(history), 3)
            self.assertEqual(history[0], (1, 11.94, None, None))
            self.assertAlmostEqual(history[1][1], 11.845, places=3)
            self.assertEqual(history[2], (4, 12.12, 12125, 7126))

    def test_wall_curve_allows_proportional_code_growth(self):
        history = [(1, 10.0, 10000, 6000)]
        summary, breach = smoke_stage1.evaluate_wall_curve(
            12.0, 12000, 7200, history, profile="release-small-mono"
        )
        self.assertIsNone(breach)
        self.assertIn("norm_vs_w1: +0.0%", summary)

    def test_wall_curve_flags_spike_beyond_code_growth(self):
        history = [(1, 10.0, 10000, 6000)]
        _, breach = smoke_stage1.evaluate_wall_curve(
            12.5, 10500, 6300, history, profile="release-small-mono"
        )
        self.assertIsNotNone(breach)
        self.assertIn("wall_curve_spike", breach)

    def test_wall_curve_flags_monotonic_rate_climb(self):
        history = [
            (1, 10.0, 10000, 6000),
            (2, 10.6, 10000, 6000),
            (3, 11.2, 10000, 6000),
        ]
        _, breach = smoke_stage1.evaluate_wall_curve(
            11.9, 10000, 6000, history, profile="release-small-mono"
        )
        self.assertIsNotNone(breach)
        self.assertIn("wall_curve_monotonic_climb", breach)

    def test_wall_curve_flags_two_step_cumulative_climb_beyond_norm_low(self):
        history = [
            (707, 11.86, 12157, 7138),
            (708, 12.52, 12171, 7138),
        ]
        _, breach = smoke_stage1.evaluate_wall_curve(
            13.06, 12175, 7139, history, profile="release-small-mono"
        )
        self.assertIsNotNone(breach)
        self.assertIn("wall_curve_cumulative_climb", breach)

    def test_wall_curve_allows_cumulative_wall_matching_module_growth(self):
        history = [
            (1, 10.0, 10000, 6000),
            (2, 10.8, 10800, 6480),
        ]
        summary, breach = smoke_stage1.evaluate_wall_curve(
            11.8, 11800, 7080, history, profile="release-small-mono"
        )
        self.assertIsNone(breach)
        self.assertIn("15w_norm_low=11.80s@w1 (+0.0%)", summary)

    def test_comma_triple_without_profile_label(self):
        record = (
            "- **Metrics**：`smoke_stage1=11.92s, 273MB, 15.81MB, "
            "mods=12125 fns=7126, PASS`"
        )
        self.assertEqual(smoke_stage1.classify_wave_profile(record), "release-small-mono")
        self.assertEqual(smoke_stage1._rss_samples(record), [273.0])
        self.assertEqual(smoke_stage1._wall_samples(record), [11.92])
        self.assertEqual(smoke_stage1._extract_code_counts(record), (12125, 7126))

    def test_en_dash_rss_range_and_arrow_comparison(self):
        self.assertEqual(
            smoke_stage1._rss_samples("`smoke_stage1 3x=11.83–11.86s, 272–273MB, ast_check=PASS`"),
            [272.5],
        )
        self.assertEqual(smoke_stage1._rss_samples("smoke_stage1: 278MB -> 266MB"), [])
        self.assertEqual(smoke_stage1._rss_samples("smoke_stage1: 278MB → 266MB"), [])

    def test_metrics_line_preferred_over_conclusion_prose(self):
        record = (
            "- **结论**：将 `smoke_stage1.py` 固定 12s 墙钟改为按代码量归一化的 `wall_curve`。\n"
            "- **Metrics**：`smoke_stage1=11.92s, 273MB, 15.81MB, PASS`"
        )
        self.assertEqual(smoke_stage1._wall_samples(record), [11.92])


class BootstrapDiagnosticsTests(unittest.TestCase):
    def test_bootstrap_tool_warns_on_seed_fallback(self):
        source = (REPO_ROOT / "packages/compiler/build/bootstrap_tool.zig").read_text(encoding="utf-8")
        self.assertIn("if (stage0.len != 0) return null;", source)
        self.assertIn('std.debug.print("warning:', source)
        self.assertIn("bootstrap/seed.tar.gz", source)
        self.assertIn("-Dstage0=", source)
        self.assertIn(">&2;", source)

    def test_generate_parser_wraps_main_and_generate_stages(self):
        source = (REPO_ROOT / "packages/compiler/build/generate_parser.zig").read_text(encoding="utf-8")
        self.assertIn("fn failMain(", source)
        self.assertIn("fn failStage(", source)
        self.assertIn('generate-parser: stage={s} target={s} err={s}\\n', source)
        for stage in ("args", "report_unreferenced", "command", "standard_abi", "parse_partitions"):
            self.assertIn(f'failMain("{stage}"', source)
        for stage in (
            "manifest_entries",
            "prepare_request",
            "alloc_batches",
            "alloc_roots",
            "clone_finalize",
            "prepare_digests",
            "materialize_interfaces",
            "copy_summary",
        ):
            self.assertIn(f'failStage("{stage}"', source)

    def test_resident_service_wraps_run_and_serve_stages(self):
        source = (REPO_ROOT / "packages/compiler/build/resident/service.zig").read_text(encoding="utf-8")
        self.assertIn("fn failService(", source)
        self.assertIn('generate-parser: stage={s} target={s} err={s}\\n', source)
        self.assertIn("try generator.generate(", source)
        for stage in (
            "resident_forward",
            "resident_init",
            "write_summary",
            "serve_socket_path",
            "serve_lock_create",
            "serve_lock",
            "serve_unlink_socket",
            "serve_wake_pipe",
            "serve_init",
            "serve_identity",
            "serve_watch",
        ):
            self.assertIn(f'failService("{stage}"', source)


class KitBenchSummaryTests(unittest.TestCase):
    def test_run_kit_bench_reports_rss_ratio_and_outlier_summary(self):
        import run_kit_bench

        sample = {
            "rows": {
                "inverted_index_gallop": {
                    "zray_fast": {"ok": True, "median_ms": 2.41, "rss_mib": 3.55},
                    "blood": {"ok": True, "median_ms": 1.65, "rss_mib": 2.30},
                    "zig": {"ok": True, "median_ms": 1.73, "rss_mib": 1.50},
                },
                "symspell_lookup": {
                    "zray_fast": {"ok": True, "median_ms": 0.912, "rss_mib": 5.41},
                    "blood": {"ok": True, "median_ms": 0.915, "rss_mib": 3.89},
                    "zig": {"ok": True, "median_ms": 1.62, "rss_mib": 3.10},
                },
            }
        }
        self.assertEqual(
            run_kit_bench.fmt_rss_ratio(
                sample["rows"]["inverted_index_gallop"]["zray_fast"],
                sample["rows"]["inverted_index_gallop"]["blood"],
            ),
            "1.54x",
        )
        rss_over, lat_over = run_kit_bench.summarize_outliers(
            sample, ["inverted_index_gallop", "symspell_lookup"]
        )
        self.assertEqual(rss_over, ["inverted_index_gallop(1.54x)"])
        self.assertEqual(lat_over, ["inverted_index_gallop(1.46x/blood)"])


if __name__ == "__main__":
    unittest.main()
