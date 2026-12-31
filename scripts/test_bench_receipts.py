"""Exercise benchmark receipt checks against fixtures and an isolated Git history."""

import io
import json
import os
from contextlib import redirect_stderr
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from scripts import bench_receipts as bench


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "benchmarks/receipts/bootstrap_stage1.json"


class ReceiptTests(unittest.TestCase):
    def setUp(self):
        self.data = json.loads(SOURCE.read_bytes())

    def test_repository(self):
        self.assertEqual(bench.main(["--repo-root", str(ROOT), "--validate", "--privacy-check", "--check"]), 0)

    def test_required_fields(self):
        for key in self.data.keys() - {"status", "historical", "historical_reason"}:
            copy = self.data.copy()
            del copy[key]
            with self.subTest(key=key), self.assertRaisesRegex(ValueError, key):
                bench.validate(copy)

    def test_invalid_fields(self):
        for key, values in {
            "schema_version": [True, 1.0, 2],
            "id": ["", "Bad slug"],
            "suite": [" "],
            "commit": ["A" * 40, "g" * 40, "a" * 39],
            "date_utc": ["2026-02-30T00:00:00Z", "2026-01-01", "2026-1-01T00:00:00Z"],
            "machine": [{}, dict(self.data["machine"], cores=True), dict(self.data["machine"], hostname="box")],
            "toolchains": [{}, {"zig": 1}],
            "watch_paths": [[], ["src/../test"], ["/tmp"], ["C:/tmp"]],
            "results": [[], [{}], [dict(self.data["results"][0], value=False)]],
            "caveats": [[], [""]],
            "status": ["old"],
            "historical": [True, 1],
        }.items():
            for value in values:
                with self.subTest(key=key, value=value), self.assertRaises(ValueError):
                    bench.validate(dict(self.data, **{key: value}))

    @patch.dict(os.environ, USER="alice")
    def test_private_keys_and_values(self):
        for leak in ("/Users/alice/repo", "/home/bob/x", r"C:\Users\dev", "C:/Users/dev",
                     "box.local", "db.internal", "host.corp", "lab.lan", "192.168.1.5",
                     "10.0.1.2", "172.16.0.1", "src/alice/bin", "by alice"):
            for field in ({leak: "ok"}, {"notes": leak}):
                with self.subTest(leak=leak), self.assertRaises(ValueError):
                    bench.check_privacy({"nested": [field]})

        bench.check_privacy({"notes": "malice"})


class CommandTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.path = self.root / "benchmarks/receipts/demo.json"
        self.path.parent.mkdir(parents=True)
        self.doc = self.root / "benchmarks/README.md"
        self.doc.write_bytes(b"outside\r\n<!-- bench:begin demo -->\n<!-- bench:end -->\n")
        self.data = dict(json.loads(SOURCE.read_bytes()), id="demo", watch_paths=["src"],
                         historical=False, status="current")
        self.path.write_text(json.dumps(self.data))

    def command(self, *args, expected=0):
        errors = io.StringIO()
        with redirect_stderr(errors):
            code = bench.main(["--repo-root", str(self.root), *args])

        self.assertEqual(code, expected, errors.getvalue())
        return errors.getvalue()

    def test_render_and_drift(self):
        self.data["results"][0].update(baseline=10, ratio=1.137, notes="a|b")
        self.path.write_text(json.dumps(self.data))
        self.command("--render")
        original = self.doc.read_bytes()
        self.assertTrue(original.startswith(b"outside\r\n"))
        self.assertIn(b"Baseline", original)
        self.assertIn(rb"a\|b", original)
        self.assertNotIn(b"Checksum", original)
        self.command("--check")
        self.command("--render")
        self.assertEqual(original, self.doc.read_bytes())

        for edit in (original.replace(b"11.37", b"42"), original.replace(b"\n|", b"\r\n|")):
            self.doc.write_bytes(edit)
            error = self.command("--check", expected=1)
            self.assertIn("README.md", error)
            self.assertIn("demo", error)
            self.assertEqual(self.doc.read_bytes(), edit)
            self.command("--render")
            self.command("--check")
            self.assertEqual(original, self.doc.read_bytes())

    def test_custom_document_and_filename(self):
        self.path.rename(self.path.with_name("other.json"))
        self.doc.rename(self.root / "custom.md")
        self.command("--validate", expected=1)
        self.command("--docs", "custom.md", "--render")
        self.command("--docs", "custom.md", "--check")

    def test_invalid_anchors(self):
        begin = "<!-- bench:begin demo -->\n"
        end = "<!-- bench:end -->\n"
        for text in (begin, end, begin + begin + end, begin.replace("demo", "unknown") + end):
            self.doc.write_text(text)
            self.command("--render", expected=1)
            self.assertEqual(self.doc.read_text(), text)

    def test_stale(self):
        def git(*args):
            return subprocess.check_output(["git", *args], cwd=self.root, text=True).strip()

        def snapshot(name):
            (self.root / name).write_text(name)
            git("add", name)
            git("-c", "user.name=Test", "-c", "user.email=test@example.org",
                "-c", "commit.gpgsign=false", "commit", "-qm", name)
            return git("rev-parse", "HEAD")

        git("init", "-q")
        (self.root / "src").mkdir()
        self.data["commit"] = snapshot("src/a")
        self.assertIn("unknown commit", self.command("--check-stale"))
        self.path.write_text(json.dumps(self.data))
        snapshot("unrelated")
        self.command("--check-stale")
        snapshot("src/b")
        self.assertIn("demo", self.command("--check-stale", expected=1))
        self.assertEqual(json.loads(self.path.read_bytes()), self.data)

        self.command("--mark-stale", "--render")
        self.assertEqual(json.loads(self.path.read_bytes()), dict(self.data, status="historical", historical=True))
        self.command("--check-stale", "--check")


if __name__ == "__main__":
    unittest.main()
