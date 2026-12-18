#!/usr/bin/env python3
"""
Side-by-side conformance and throughput benchmark runner for Batch 1 compiler/stdlib SIMD:
  1. C++ upstream references (simdutf, StringZilla, rapidhash, fast_float, dragonbox)
  2. zsimd (standalone pure-Zig SIMD implementation in skills/simd-toolchain-benchmark/zsimd)
  3. Zig stdlib baselines

All upstream clones, oracle tables, object files, binaries, and Zig caches live
exclusively inside --scratch-dir (default: <repo>/tmp/simd-toolchain-lab).
"""

from __future__ import annotations

import argparse
import re
import subprocess
import sys
import time
from pathlib import Path

SKILL_DIR = Path(__file__).resolve().parent.parent
REPO_ROOT = SKILL_DIR.parent.parent
ZSIMD_DIR = SKILL_DIR / "zsimd"
CPP_BENCH_SRC = SKILL_DIR / "cpp_bench" / "bench.cpp"

ROW_RE = re.compile(
    r"^(?P<cat>\S+)\s+(?P<name>\S+)\s+(?P<bytes>\d+)\s+B\s+"
    r"med=\s*(?P<med>[0-9.]+)\s+GB/s\s+best=\s*(?P<best>[0-9.]+)\s+GB/s\s+"
    r"\(\s*(?P<us>[0-9.]+)\s+us\)(?:\s+(?P<note>.*))?$"
)

ZRAY_RE = re.compile(
    r"^zray_(utf|b64|hex|bytes|hash|kw|float|dbox|prng) (\S+) bytes=(\d+) med_ns=(\d+) "
    r"best_ns=\d+ iters=\d+ checksum=\d+$"
)

GROUPS = {
    "utf": {"zsimd_utf", "stdlib_utf", "simdutf"},
    "encoding": {"zsimd_b64", "stdlib_b64", "zsimd_hex", "base64"},
    "bytes": {"zsimd_bytes", "stdlib_mem", "stringzilla"},
    "hash": {"zsimd_hash", "stdlib_wyhash", "rapidhash", "zsimd_kw"},
    "float": {"zsimd_float", "zsimd_dbox", "stdlib_float", "stdlib_fmt", "fast_float", "dragonbox"},
    "prng": {"zsimd_prng", "stdlib_prng"},
}

ZRAY_ROWS = {
    "zsimd_utf": (
        "validate_ascii_canada", "validate_utf8_canada", "validate_utf8_twitter",
        "validate_utf8_cjk_1mb", "count_utf8_twitter", "count_utf16_twitter",
        "utf8_to_utf16_canada", "utf8_to_utf16_cjk", "utf16_to_utf8_cjk",
        "utf8_to_utf32_canada",
    ),
    "zsimd_b64": ("encode_1mb", "decode_1mb"),
    "zsimd_hex": ("hex_encode_1mb", "hex_decode_2mb"),
    "zsimd_bytes": (
        "count_newlines_gsoc", "build_line_offsets_gsoc", "find_substr_gsoc_miss",
        "find_substr_twitter_all", "find_byteset_twitter", "to_lower_ascii_twitter",
    ),
    "zsimd_hash": ("short_8B", "short_16B", "short_32B", "bulk_64kb", "bulk_1mb"),
    "zsimd_kw": ("swar_keywords_4k",),
    "zsimd_float": ("parse_canada_floats",),
    "zsimd_dbox": ("format_canada_floats",),
    "zsimd_prng": ("xoshiro4x_fill_1mb", "xoshiro8x_fill_1mb"),
}

UPSTREAM_REPOS = [
    ("simdutf", "https://github.com/simdutf/simdutf.git"),
    ("StringZilla", "https://github.com/ashvardanian/StringZilla.git"),
    ("rapidhash", "https://github.com/Nicoshev/rapidhash.git"),
    ("fast_float", "https://github.com/fastfloat/fast_float.git"),
    ("dragonbox", "https://github.com/jk-jeon/dragonbox.git"),
]

# Conservative non-regression floors on Apple Silicon (GB/s)
NON_REGRESSION_FLOORS_GBPS = {
    ("zsimd_utf", "validate_ascii_canada"): 85.0,
    ("zsimd_utf", "validate_utf8_canada"): 105.0,
    ("zsimd_utf", "validate_utf8_twitter"): 45.0,
    ("zsimd_utf", "validate_utf8_cjk_1mb"): 12.0,
    ("zsimd_utf", "count_utf8_twitter"): 100.0,
    ("zsimd_utf", "utf8_to_utf16_canada"): 28.0,
    ("zsimd_b64", "encode_1mb"): 17.0,
    ("zsimd_b64", "decode_1mb"): 7.0,
    ("zsimd_bytes", "count_newlines_gsoc"): 95.0,
    ("zsimd_bytes", "build_line_offsets_gsoc"): 55.0,
    ("zsimd_bytes", "find_substr_gsoc_miss"): 36.0,
    ("zsimd_bytes", "find_substr_twitter_all"): 30.0,
    ("zsimd_hash", "bulk_64kb"): 65.0,
    ("zsimd_hash", "bulk_1mb"): 65.0,
    ("zsimd_dbox", "format_canada_floats"): 1.7,
    ("zsimd_prng", "xoshiro8x_fill_1mb"): 14.0,
}


def run_cmd(
    cmd: list[str],
    cwd: Path | None = None,
    timeout: int = 300,
) -> subprocess.CompletedProcess[str]:
    proc = subprocess.run(
        cmd,
        cwd=str(cwd) if cwd else None,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        timeout=timeout,
        check=False,
    )
    if proc.returncode != 0:
        sys.stderr.write(f"Command failed ({proc.returncode}): {' '.join(cmd)}\n")
        if proc.stdout:
            sys.stderr.write(proc.stdout + "\n")
        if proc.stderr:
            sys.stderr.write(proc.stderr + "\n")
        raise RuntimeError(f"Command failed with exit code {proc.returncode}")
    return proc


def ensure_upstream(upstream_dir: Path, fetch_upstream: bool) -> None:
    upstream_dir.mkdir(parents=True, exist_ok=True)
    for name, url in UPSTREAM_REPOS:
        dest = upstream_dir / name
        if not dest.exists():
            if not fetch_upstream:
                raise RuntimeError(
                    f"Missing upstream repo {dest}; pass --fetch-upstream to shallow-clone."
                )
            run_cmd(["git", "clone", "--depth", "1", url, str(dest)])

    singleheader_cpp = upstream_dir / "simdutf" / "singleheader" / "simdutf.cpp"
    if not singleheader_cpp.exists():
        amalgamate = upstream_dir / "simdutf" / "singleheader" / "amalgamate.py"
        if not amalgamate.exists():
            raise RuntimeError(f"Missing simdutf amalgamate script at {amalgamate}")
        run_cmd([sys.executable, str(amalgamate)], cwd=amalgamate.parent)


def build_cpp_bench(scratch_dir: Path) -> Path:
    upstream = scratch_dir / "upstream"
    build_dir = scratch_dir / "build"
    build_dir.mkdir(parents=True, exist_ok=True)

    simdutf_o = build_dir / "simdutf.o"
    dragonbox_o = build_dir / "dragonbox.o"
    cpp_bin = build_dir / "cpp_bench"

    if not simdutf_o.exists():
        run_cmd([
            "clang++", "-O3", "-std=c++20", "-march=native", "-DNDEBUG", "-c",
            str(upstream / "simdutf" / "singleheader" / "simdutf.cpp"),
            "-o", str(simdutf_o),
        ])
    if not dragonbox_o.exists():
        run_cmd([
            "clang++", "-O3", "-std=c++20", "-march=native", "-DNDEBUG", "-c",
            f"-I{upstream / 'dragonbox' / 'include'}",
            str(upstream / "dragonbox" / "source" / "dragonbox_to_chars.cpp"),
            "-o", str(dragonbox_o),
        ])

    if not cpp_bin.exists() or CPP_BENCH_SRC.stat().st_mtime > cpp_bin.stat().st_mtime:
        run_cmd([
            "clang++", "-O3", "-std=c++20", "-march=native", "-DNDEBUG",
            f"-I{upstream / 'simdutf' / 'singleheader'}",
            f"-I{upstream / 'StringZilla' / 'include'}",
            f"-I{upstream / 'StringZilla' / 'c'}",
            f"-I{upstream / 'rapidhash'}",
            f"-I{upstream / 'fast_float' / 'include'}",
            f"-I{upstream / 'dragonbox' / 'include'}",
            str(CPP_BENCH_SRC),
            str(simdutf_o),
            str(dragonbox_o),
            "-o", str(cpp_bin),
        ])
    return cpp_bin


def parse_rows(text: str) -> dict[tuple[str, str], dict[str, object]]:
    out: dict[tuple[str, str], dict[str, object]] = {}
    for line in text.splitlines():
        m = ROW_RE.match(line.strip())
        if m:
            out[(m.group("cat"), m.group("name"))] = {
                "med": float(m.group("med")),
                "best": float(m.group("best")),
                "us": float(m.group("us")),
                "bytes": int(m.group("bytes")),
            }
    return out


def show_rows(text: str, categories: set[str] | None) -> None:
    if categories is None:
        print(text.strip())
        return

    for line in text.splitlines():
        match = ROW_RE.match(line.strip())
        if match and match["cat"] in categories:
            print(line)


def compare_zray(text: str, zig_rows: dict, categories: set[str]) -> list[str]:
    rows = {}
    for line in text.splitlines():
        match = ZRAY_RE.fullmatch(line.strip())
        if match:
            cat, name, size, med_ns = match.groups()
            rows[("zsimd_" + cat, name)] = (int(size), int(med_ns))

    print("\n=== zray RX/ZX vs Pure Zig zsimd (Isolated Comparison) ===")
    print(f"{'Benchmark':<26} {'zsimd (GB/s)':>13} {'zray (GB/s)':>12} {'zray/zsimd':>12} {'Parity':>8}")
    print("-" * 75)
    failures = []
    expected = [(cat, name) for cat, names in ZRAY_ROWS.items() if cat in categories for name in names]
    for key in expected + [k for k in rows if k[0] in categories and k not in expected]:
        cat, name = key
        label = "base64_" + name if cat == "zsimd_b64" else name
        zig = zig_rows.get(key)
        size, ns = rows.get(key, (0, 0))
        baseline = zig["med"] if zig else 0
        speed = size / ns if ns else 0
        ratio = "—"
        if not baseline or not ns:
            reason = "missing or invalid " + ("zsimd" if not baseline else "zray") + " row"
        elif size != zig["bytes"]:
            reason = f"byte count mismatch ({size} vs {zig['bytes']})"
        else:
            ratio = f"{speed / baseline:.2%}"
            reason = "" if speed >= 0.94 * baseline else f"{ratio} below 94.0%"

        if reason:
            failures.append(f"{label}: {reason}")
        status = "FAIL" if reason else "PASS"
        zig_str = f"{baseline:.3f}" if baseline else "—"
        zray_str = f"{speed:.3f}" if ns else "—"
        print(f"{label:<26} {zig_str:>13} {zray_str:>12} {ratio:>12} {status:>8}")

    return failures


def main() -> int:
    parser = argparse.ArgumentParser(description="Batch 1 compiler/stdlib SIMD conformance & benchmark runner")
    parser.add_argument("--scratch-dir", default=str(REPO_ROOT / "tmp" / "simd-toolchain-lab"))
    parser.add_argument(
        "--examples-dir",
        default=str(REPO_ROOT / "tmp" / "simdjson-lab" / "upstream" / "simdjson-data" / "jsonexamples"),
    )
    parser.add_argument("--fetch-upstream", action="store_true")
    parser.add_argument("--skip-cpp", action="store_true")
    parser.add_argument("--skip-tests", action="store_true")
    parser.add_argument("--assert-no-regression", action="store_true")
    parser.add_argument("--zray-bin", type=Path, help="Prebuilt zray_bench executable")
    parser.add_argument("--only-group", help="Comma-separated groups: " + ",".join(GROUPS))
    parser.add_argument("--bench-only", action="store_true", help="Skip C++ and unit tests")
    parser.add_argument("--pause", type=float, default=0.0,
                        help="Seconds between Zig and zray runs (3.0 recommended with --zray-bin)")
    args = parser.parse_args()

    if args.bench_only:
        args.skip_cpp = args.skip_tests = True
    if not 0 <= args.pause < float("inf"):
        parser.error("--pause must be a finite non-negative number")

    groups = set(GROUPS)
    categories = None
    if args.only_group is not None:
        groups = {item.strip() for item in args.only_group.split(",")}
        if not groups <= GROUPS.keys():
            parser.error("--only-group must select from " + ",".join(GROUPS))
        categories = set().union(*(GROUPS[group] for group in groups))

    scratch = Path(args.scratch_dir).resolve()
    examples_dir = Path(args.examples_dir).resolve()
    oracle_dir = scratch / "oracle"
    zig_cache = scratch / "zig-cache"
    zig_out = scratch / "zig-out"

    for p in (scratch, oracle_dir, zig_cache, zig_out):
        p.mkdir(parents=True, exist_ok=True)

    cpp_rows: dict[tuple[str, str], dict[str, object]] = {}
    if not args.skip_cpp:
        ensure_upstream(scratch / "upstream", args.fetch_upstream)
        cpp_bin = build_cpp_bench(scratch)
        if not (oracle_dir / "fast_float_oracle.txt").exists():
            run_cmd([str(cpp_bin), "--oracle", str(oracle_dir)])
        print("Running C++ upstream benchmarks...")
        proc = run_cmd([str(cpp_bin), "--bench", str(examples_dir)])
        show_rows(proc.stdout, categories)
        cpp_rows = parse_rows(proc.stdout)

    if not args.skip_tests:
        print("\nRunning zsimd Debug unit tests (no explicit oracle)...")
        run_cmd([
            "zig", "build", "test",
            "--cache-dir", str(zig_cache),
            "--prefix", str(zig_out),
        ], cwd=ZSIMD_DIR)
        if (oracle_dir / "fast_float_oracle.txt").exists():
            print("Running zsimd ReleaseFast oracle tests...")
            run_cmd([
                "zig", "build", "test",
                "-Doptimize=ReleaseFast",
                f"-Doracle-dir={oracle_dir}",
                "--cache-dir", str(zig_cache),
                "--prefix", str(zig_out),
            ], cwd=ZSIMD_DIR)

    print("\nBuilding and running zsimd_bench (ReleaseFast -Dcpu=native)...")
    run_cmd([
        "zig", "build", "-Doptimize=ReleaseFast", "-Dcpu=native",
        "--cache-dir", str(zig_cache),
        "--prefix", str(zig_out),
    ], cwd=ZSIMD_DIR)
    bench_bin = zig_out / "bin" / "zsimd_bench"
    zig_proc = run_cmd([str(bench_bin), "--examples-dir", str(examples_dir)])
    zig_output = zig_proc.stderr + "\n" + zig_proc.stdout
    show_rows(zig_output, categories)
    zig_rows = parse_rows(zig_output)

    pairs = [
        ("validate_ascii_canada", ("simdutf", "validate_ascii_canada"), ("zsimd_utf", "validate_ascii_canada"), None),
        ("validate_utf8_canada", ("simdutf", "validate_utf8_canada"), ("zsimd_utf", "validate_utf8_canada"), None),
        ("validate_utf8_twitter", ("simdutf", "validate_utf8_twitter"), ("zsimd_utf", "validate_utf8_twitter"), ("stdlib_utf", "validate_utf8_twitter")),
        ("validate_utf8_cjk_1mb", ("simdutf", "validate_utf8_cjk_1mb"), ("zsimd_utf", "validate_utf8_cjk_1mb"), ("stdlib_utf", "validate_utf8_cjk_1mb")),
        ("count_utf8_twitter", ("simdutf", "count_utf8_twitter"), ("zsimd_utf", "count_utf8_twitter"), None),
        ("utf8_to_utf16_canada", ("simdutf", "utf8_to_utf16_canada"), ("zsimd_utf", "utf8_to_utf16_canada"), None),
        ("utf8_to_utf32_canada", ("simdutf", "utf8_to_utf32_canada"), ("zsimd_utf", "utf8_to_utf32_canada"), None),
        ("base64_encode_1mb", ("base64", "encode_1mb"), ("zsimd_b64", "encode_1mb"), ("stdlib_b64", "encode_1mb")),
        ("base64_decode_1mb", ("base64", "decode_1mb"), ("zsimd_b64", "decode_1mb"), ("stdlib_b64", "decode_1mb")),
        ("count_newlines_gsoc", ("stringzilla", "count_newlines_gsoc"), ("zsimd_bytes", "count_newlines_gsoc"), None),
        ("find_substr_gsoc_miss", ("stringzilla", "find_substr_gsoc_miss"), ("zsimd_bytes", "find_substr_gsoc_miss"), ("stdlib_mem", "find_substr_gsoc_miss")),
        ("find_substr_twitter_all", ("stringzilla", "find_substr_twitter_all"), ("zsimd_bytes", "find_substr_twitter_all"), ("stdlib_mem", "find_substr_twitter_all")),
        ("find_byteset_twitter", ("stringzilla", "find_byteset_twitter"), ("zsimd_bytes", "find_byteset_twitter"), None),
        ("rapidhash_short_16B", ("rapidhash", "short_16B"), ("zsimd_hash", "short_16B"), ("stdlib_wyhash", "short_16B")),
        ("rapidhash_bulk_64kb", ("rapidhash", "bulk_64kb"), ("zsimd_hash", "bulk_64kb"), None),
        ("rapidhash_bulk_1mb", ("rapidhash", "bulk_1mb"), ("zsimd_hash", "bulk_1mb"), ("stdlib_wyhash", "bulk_1mb")),
        ("swar_keywords_4k", None, ("zsimd_kw", "swar_keywords_4k"), ("zsimd_kw", "baseline_keywords_4k")),
        ("parse_canada_floats", ("fast_float", "parse_canada_floats"), ("zsimd_float", "parse_canada_floats"), ("stdlib_float", "parse_canada_floats")),
        ("format_canada_floats", ("dragonbox", "format_canada_floats"), ("zsimd_dbox", "format_canada_floats"), ("stdlib_fmt", "format_canada_floats")),
        ("prng_xoshiro8x_1mb", None, ("zsimd_prng", "xoshiro8x_fill_1mb"), ("stdlib_prng", "xoshiro1x_fill_1mb")),
    ]

    print("\n=== Unified Batch 1 Comparison (Median GB/s) ===")
    print(f"{'Benchmark':<26} {'C++ Upstream':>13} {'Pure Zig zsimd':>15} {'Zig Stdlib':>12} {'Zig/Stdlib':>11}")
    print("-" * 82)
    for label, k_cpp, k_zig, k_std in pairs:
        if categories is not None and k_zig[0] not in categories:
            continue
        v_cpp = f"{cpp_rows[k_cpp]['med']:.3f}" if k_cpp and k_cpp in cpp_rows else "—"
        v_zig = f"{zig_rows[k_zig]['med']:.3f}" if k_zig in zig_rows else "—"
        v_std = f"{zig_rows[k_std]['med']:.3f}" if k_std and k_std in zig_rows else "—"
        ratio = "—"
        if k_zig in zig_rows and k_std and k_std in zig_rows and zig_rows[k_std]["med"] > 0:
            ratio = f"{zig_rows[k_zig]['med'] / zig_rows[k_std]['med']:.2f}x"
        print(f"{label:<26} {v_cpp:>13} {v_zig:>15} {v_std:>12} {ratio:>11}")

    failures: list[str] = []
    supported = {"utf", "encoding", "bytes", "hash", "float", "prng"}
    selected = groups & supported
    if args.zray_bin and selected:
        targets = ["all"] if selected == supported else sorted(selected)
        outputs = []
        for target in targets:
            if args.pause:
                time.sleep(args.pause)
            proc = run_cmd([str(args.zray_bin.resolve()), str(examples_dir), target])
            outputs.append(proc.stdout)

        failures = compare_zray("\n".join(outputs), zig_rows, categories or set(ZRAY_ROWS))

    if args.assert_no_regression:
        for k, floor in NON_REGRESSION_FLOORS_GBPS.items():
            if categories is not None and k[0] not in categories:
                continue
            if k not in zig_rows:
                failures.append(f"Missing benchmark row: {k}")
            elif float(zig_rows[k]["med"]) < floor:
                failures.append(f"Regression on {k}: {zig_rows[k]['med']:.3f} < {floor:.3f} GB/s")
        if failures:
            for f in failures:
                sys.stderr.write(f + "\n")
            return 2

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
