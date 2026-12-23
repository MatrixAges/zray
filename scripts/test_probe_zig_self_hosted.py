"""Argument handling and a bounded cross-target object compilation."""

import unittest

import probe_zig_self_hosted as probe


class ProbeTests(unittest.TestCase):
    def test_arguments(self):
        defaults = probe.parse_args([])
        self.assertIsNone(defaults.target)
        self.assertEqual(defaults.zig, "zig")
        self.assertFalse(defaults.require_pass)

        args = probe.parse_args(["--target", "aarch64-linux-gnu", "--json", "--require-pass"])
        self.assertEqual(args.target, "aarch64-linux-gnu")
        self.assertTrue(args.json and args.require_pass)

    def test_target_names(self):
        self.assertEqual(probe.target_name("arm64", "Darwin"), "aarch64-macos")
        self.assertEqual(probe.target_name("AMD64", "Linux"), "x86_64-linux")
        self.assertEqual(probe.target_name("riscv64", "Linux"), "riscv64-linux")

    def test_cross_target_object(self):
        source = """export fn identity(value: u32) u32 {
    return value;
}"""
        case = ("identity", "build-obj", "identity.zig", "identity.o", source)
        result, = probe.run_probes("zig", "x86_64-linux", cases=[case])
        self.assertEqual(result["exit_code"], 0, result)
        self.assertEqual(result["status"], "PASS")


if __name__ == "__main__":
    unittest.main()
