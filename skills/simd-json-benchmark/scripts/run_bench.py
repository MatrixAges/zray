#!/usr/bin/env python3
"""
Side-by-side conformance and throughput benchmark runner for:
  1. C++ simdjson (reference ceiling)
  2. zsimdjson (standalone pure-Zig SIMD implementation in skills/simd-json-benchmark/zsimdjson)
  3. zray std:json (pure RX/ZX app compiled with zxc --optimize fast)
  4. Zig std.json (standard library baseline)

All upstream clones, generated datasets, oracle tables, and build artifacts live
exclusively inside --scratch-dir (default: <repo>/tmp/simdjson-lab).
"""

from __future__ import annotations

import argparse
import json
import os
import random
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

SKILL_DIR = Path(__file__).resolve().parent.parent
REPO_ROOT = SKILL_DIR.parent.parent
ZSIMDJSON_DIR = SKILL_DIR / "zsimdjson"
CPP_BENCH_SRC = SKILL_DIR / "cpp_bench" / "bench.cpp"
ZRAY_BENCH_RX = SKILL_DIR / "zray_bench" / "main.rx"

ROW_RE = re.compile(
    r"^(?P<cat>\S+)\s+(?P<name>\S+)\s+(?P<bytes>\d+)\s+B\s+"
    r"med=\s*(?P<med>[0-9.]+)\s+GB/s\s+best=\s*(?P<best>[0-9.]+)\s+GB/s\s+"
    r"\(\s*(?P<us>[0-9.]+)\s+us\)(?:\s+(?P<note>.*))?$"
)
ZRAY_RE = re.compile(
    r"^(?P<tag>zray_[a-z0-9_]+)\s+path=(?P<path>.+)\s+bytes=(?P<bytes>\d+)\s+"
    r"med_ns=(?P<med_ns>\d+)\s+best_ns=(?P<best_ns>\d+)\s+"
    r"iters=(?P<iters>\d+)\s+checksum=(?P<checksum>\d+)$"
)

NON_REGRESSION_FLOORS_GBPS = {
    ("utf8", "twitter.json"): 40.0,
    ("utf8", "canada.json"): 115.0,
    ("utf8", "gsoc-2018.json"): 115.0,
    ("stage1", "twitter.json"): 10.5,
    ("dom_padded", "twitter.json"): 5.0,
    ("dom_padded", "canada.json"): 2.0,
    ("dom_padded", "gsoc-2018.json"): 7.2,
    ("ondemand", "twitter_partial_ordered"): 7.4,
    ("typed", "twitter_partial_shuffled"): 5.0,
    ("value_dom", "twitter.json"): 2.8,
    ("minify", "twitter.json"): 12.0,
}

ZRAY_FLOORS_GBPS = {
    ("zray_utf8", "canada.json"): 120.0,
    ("zray_utf8", "gsoc-2018.json"): 120.0,
    ("zray_utf8", "twitter.json"): 40.0,
    ("zray_stage1", "twitter.json"): 11.0,
    ("zray_tape", "twitter.json"): 5.2,
    ("zray_tape", "canada.json"): 2.1,
    ("zray_tape", "gsoc-2018.json"): 7.5,
    ("zray_ondemand", "twitter.json"): 7.6,
    ("zray_typed_shuffled", "twitter_shuffled.json"): 5.2,
    ("zray_parse", "twitter.json"): 2.9,
    ("zray_parse", "canada.json"): 1.3,
    ("zray_stringify", "twitter.json"): 2.8,
    ("zray_minify", "twitter.json"): 12.5,
    ("zray_minify", "canada.json"): 26.0,
}

ZRAY_ZSIMDJSON_PARITY_MIN = 0.94

ZRAY_TO_ZSIMDJSON_PAIR = {
    ("zray_utf8", "canada.json"): ("utf8", "canada.json"),
    ("zray_utf8", "gsoc-2018.json"): ("utf8", "gsoc-2018.json"),
    ("zray_utf8", "twitter.json"): ("utf8", "twitter.json"),
    ("zray_stage1", "twitter.json"): ("stage1", "twitter.json"),
    ("zray_tape", "twitter.json"): ("dom_padded", "twitter.json"),
    ("zray_tape", "canada.json"): ("dom_padded", "canada.json"),
    ("zray_tape", "gsoc-2018.json"): ("dom_padded", "gsoc-2018.json"),
    ("zray_ondemand", "twitter.json"): ("ondemand", "twitter_partial_ordered"),
    ("zray_typed_shuffled", "twitter_shuffled.json"): ("typed", "twitter_partial_shuffled"),
    ("zray_parse", "twitter.json"): ("value_dom", "twitter.json"),
    ("zray_parse", "canada.json"): ("value_dom", "canada.json"),
    ("zray_stringify", "twitter.json"): ("stringify", "twitter.json"),
    ("zray_minify", "twitter.json"): ("minify", "twitter.json"),
    ("zray_minify", "canada.json"): ("minify", "canada.json"),
}

RELATIVE_CPP_PARITY_MIN = {
    (("utf8", "twitter.json"), ("utf8", "twitter.json")): 0.70,
    (("utf8", "canada.json"), ("utf8", "canada.json")): 0.85,
    (("dom", "twitter.json"), ("dom_padded", "twitter.json")): 0.70,
    (("dom", "canada.json"), ("dom_padded", "canada.json")): 0.72,
    (("dom", "gsoc-2018.json"), ("dom_padded", "gsoc-2018.json")): 0.65,
    (("ondemand", "twitter_partial_ordered"), ("ondemand", "twitter_partial_ordered")): 0.85,
    (("ondemand", "twitter_find_tweet"), ("ondemand", "twitter_find_tweet")): 0.90,
    (("ondemand", "canada_coords"), ("ondemand", "canada_coords")): 0.90,
    (("ondemand", "citm_performances"), ("ondemand", "citm_performances")): 0.85,
    (("ondemand", "twitter_partial_shuffled"), ("typed", "twitter_partial_shuffled")): 1.05,
    (("minify", "canada.json"), ("minify", "canada.json")): 0.90,
}


def run_cmd(
    cmd: list[str],
    cwd: Path | None = None,
    env: dict[str, str] | None = None,
    timeout: int = 300,
) -> subprocess.CompletedProcess[str]:
    proc = subprocess.run(
        cmd,
        cwd=str(cwd) if cwd else None,
        env=env,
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


def shuffle_value(value: object, rng: random.Random) -> object:
    if isinstance(value, dict):
        keys = list(value.keys())
        rng.shuffle(keys)
        return {k: shuffle_value(value[k], rng) for k in keys}
    if isinstance(value, list):
        return [shuffle_value(item, rng) for item in value]
    return value


def ensure_upstream(scratch: Path, fetch: bool) -> tuple[Path, Path, Path]:
    upstream = scratch / "upstream"
    simdjson_dir = upstream / "simdjson"
    zimdjson_dir = upstream / "zimdjson"
    data_dir = upstream / "simdjson-data"
    datasets_dir = scratch / "datasets"
    shuffled_path = datasets_dir / "twitter_shuffled.json"

    repos = [
        ("https://github.com/simdjson/simdjson.git", simdjson_dir),
        ("https://github.com/ezequielramis/zimdjson.git", zimdjson_dir),
        ("https://github.com/simdjson/simdjson-data.git", data_dir),
    ]

    if fetch:
        upstream.mkdir(parents=True, exist_ok=True)
        for url, target in repos:
            if not target.exists():
                print(f"Cloning {url} -> {target} (--depth 1)...")
                run_cmd(["git", "clone", "--depth", "1", url, str(target)], timeout=300)

    missing = [str(p) for _, p in repos if not p.exists()]
    if missing:
        raise FileNotFoundError(
            "Missing upstream directories in scratch dir:\n  "
            + "\n  ".join(missing)
            + "\nRe-run with --fetch-upstream to shallow-clone them over HTTPS."
        )

    if not shuffled_path.exists():
        datasets_dir.mkdir(parents=True, exist_ok=True)
        twitter_src = data_dir / "jsonexamples" / "twitter.json"
        with twitter_src.open("r", encoding="utf-8") as f:
            parsed = json.load(f)
        rng = random.Random(20261217)
        shuffled = shuffle_value(parsed, rng)
        with shuffled_path.open("w", encoding="utf-8") as f:
            json.dump(shuffled, f, ensure_ascii=False, separators=(",", ":"))

    return simdjson_dir, data_dir, shuffled_path


def parse_bench_rows(text: str) -> dict[tuple[str, str], dict[str, object]]:
    rows: dict[tuple[str, str], dict[str, object]] = {}
    for raw in text.splitlines():
        m = ROW_RE.match(raw.strip())
        if not m:
            continue
        cat = m.group("cat")
        name = m.group("name")
        rows[(cat, name)] = {
            "bytes": int(m.group("bytes")),
            "med_gbps": float(m.group("med")),
            "best_gbps": float(m.group("best")),
            "med_us": float(m.group("us")),
            "note": (m.group("note") or "").strip(),
        }
    return rows


def resolve_zxc_bin(override: str) -> Path | None:
    if override:
        p = Path(override)
        return p if p.is_file() else None
    local = REPO_ROOT / "packages" / "cli" / "zig-out" / "bin" / "zxc"
    if local.is_file():
        return local
    found = shutil.which("zxc")
    return Path(found) if found else None


def main() -> int:
    ap = argparse.ArgumentParser(description="SIMD JSON conformance and throughput benchmark runner")
    ap.add_argument(
        "--scratch-dir",
        default=str(REPO_ROOT / "tmp" / "simdjson-lab"),
        help="Scratch directory for upstream clones, generated data, oracle, and build artifacts",
    )
    ap.add_argument(
        "--fetch-upstream",
        action="store_true",
        help="Shallow-clone simdjson, zimdjson, and simdjson-data (--depth 1 over HTTPS) if missing",
    )
    ap.add_argument("--zxc-bin", default="", help="Path to zxc compiler binary")
    ap.add_argument("--skip-cpp", action="store_true", help="Skip building/running C++ simdjson oracle & bench")
    ap.add_argument("--skip-tests", action="store_true", help="Skip running Zig conformance/unit test suites")
    ap.add_argument("--skip-zray", action="store_true", help="Skip building/running pure RX/ZX zray std:json bench")
    ap.add_argument(
        "--bench-only",
        action="store_true",
        help="Skip conformance tests and reuse existing benchmark binaries, building any missing ones",
    )
    ap.add_argument(
        "--cooldown",
        type=float,
        default=-1.0,
        help="Seconds before timing (negative selects 2 seconds after builds or tests, otherwise 0)",
    )
    ap.add_argument(
        "--pause",
        type=float,
        default=3.0,
        help="Seconds to pause between benchmark binaries and datasets to avoid thermal carryover",
    )
    ap.add_argument(
        "--assert-no-regression",
        action="store_true",
        help="Check Zig floors and C++ parity and require zray std:json >= 94%% of same-machine zsimdjson",
    )
    args = ap.parse_args()

    scratch = Path(args.scratch_dir).resolve()
    scratch.mkdir(parents=True, exist_ok=True)
    simdjson_dir, data_dir, shuffled_path = ensure_upstream(scratch, args.fetch_upstream)
    examples_dir = data_dir / "jsonexamples"

    cpp_dir = scratch / "cpp_bench"
    cpp_dir.mkdir(parents=True, exist_ok=True)
    cpp_bin = cpp_dir / "simdjson_bench"
    oracle_path = cpp_dir / "oracle.txt"

    zig_cache = scratch / "zsimdjson-cache"
    zig_out = scratch / "zsimdjson-out"

    # Phase 1: Build and run conformance tests.
    ran_build_or_test = False
    if not args.skip_cpp:
        if not (args.bench_only and cpp_bin.is_file()):
            singleheader_dir = simdjson_dir / "singleheader"
            cxx = os.environ.get("CXX", "clang++")
            run_cmd(
                [
                    cxx,
                    "-O3",
                    "-std=c++20",
                    "-march=native",
                    "-DNDEBUG",
                    f"-I{singleheader_dir}",
                    str(CPP_BENCH_SRC),
                    str(singleheader_dir / "simdjson.cpp"),
                    "-o",
                    str(cpp_bin),
                ]
            )
            ran_build_or_test = True
        if not oracle_path.exists():
            oracle_proc = run_cmd([str(cpp_bin), "--oracle", str(data_dir / "jsonchecker"), str(examples_dir)])
            oracle_path.write_text(oracle_proc.stdout, encoding="utf-8")

    if not args.skip_tests and not args.bench_only:
        test_cmd = [
            "zig",
            "build",
            "test",
            "-Doptimize=ReleaseFast",
            "--cache-dir",
            str(zig_cache),
            "--prefix",
            str(zig_out),
            f"-Ddata-dir={data_dir}",
            f"-Dshuffled-file={shuffled_path}",
        ]
        if oracle_path.exists():
            test_cmd.append(f"-Doracle-file={oracle_path}")
        run_cmd(test_cmd, cwd=ZSIMDJSON_DIR, timeout=600)
        ran_build_or_test = True

    zsimdjson_bin = zig_out / "bin" / "zsimdjson_bench"
    if not (args.bench_only and zsimdjson_bin.is_file()):
        run_cmd(
            [
                "zig",
                "build",
                "-Doptimize=ReleaseFast",
                "-Dcpu=native",
                "--cache-dir",
                str(zig_cache),
                "--prefix",
                str(zig_out),
            ],
            cwd=ZSIMDJSON_DIR,
        )
        ran_build_or_test = True

    zray_bin = scratch / "zray_bench_bin"
    env = os.environ.copy()
    env["ZXC_RESIDENT_GENERATOR"] = "0"
    if not args.skip_zray and not (args.bench_only and zray_bin.is_file()):
        zxc_bin = resolve_zxc_bin(args.zxc_bin)
        if zxc_bin is None:
            ap.error("zxc not found, specify --zxc-bin or --skip-zray")

        run_cmd(
            [
                str(zxc_bin),
                "build",
                str(ZRAY_BENCH_RX),
                "--mode",
                "app",
                "--optimize",
                "fast",
                "--cpu",
                "native",
                "--result",
                "discard",
                "--out",
                str(zray_bin),
            ],
            cwd=REPO_ROOT,
            env=env,
            timeout=300,
        )
        ran_build_or_test = True

    cooldown = args.cooldown if args.cooldown >= 0.0 else (2.0 if ran_build_or_test else 0.0)
    if cooldown > 0.0:
        time.sleep(cooldown)

    # Phase 2: Time each benchmark in isolation, sequentially.
    cpp_rows: dict[tuple[str, str], dict[str, object]] = {}
    if not args.skip_cpp:
        cpp_proc = run_cmd([str(cpp_bin), "--bench", str(examples_dir), str(shuffled_path)])
        cpp_rows = parse_bench_rows(cpp_proc.stdout + "\n" + cpp_proc.stderr)

        if args.pause > 0.0:
            time.sleep(args.pause)

    zig_proc = run_cmd([str(zsimdjson_bin), str(examples_dir), str(shuffled_path)], timeout=300)
    zig_rows = parse_bench_rows(zig_proc.stdout + "\n" + zig_proc.stderr)

    if not args.skip_zray and args.pause > 0.0:
        time.sleep(args.pause)

    zray_rows: dict[tuple[str, str], dict[str, float | int]] = {}
    if not args.skip_zray:
        zray_targets = [
            ("twitter.json", examples_dir / "twitter.json"),
            ("twitter_shuffled.json", shuffled_path),
            ("gsoc-2018.json", examples_dir / "gsoc-2018.json"),
            ("canada.json", examples_dir / "canada.json"),
            ("citm_catalog.json", examples_dir / "citm_catalog.json"),
            ("numbers.json", examples_dir / "numbers.json"),
        ]
        for index, (label, target_file) in enumerate(zray_targets):
            if index and args.pause > 0.0:
                time.sleep(args.pause)

            proc = run_cmd([str(zray_bin), str(target_file)], env=env, timeout=120)
            for line in (proc.stdout + "\n" + proc.stderr).splitlines():
                m = ZRAY_RE.match(line.strip())
                if m:
                    b = int(m.group("bytes"))
                    med_ns = int(m.group("med_ns"))
                    best_ns = int(m.group("best_ns"))
                    tag = m.group("tag")
                    zray_rows[tag, label] = {
                        "bytes": b,
                        "med_gbps": b / med_ns,
                        "best_gbps": b / best_ns,
                        "med_us": med_ns / 1000.0,
                        "checksum": int(m.group("checksum")),
                    }

    # Checksum parity verification between C++ simdjson and Zig zsimdjson
    parity_checks = [
        (("ondemand", "twitter_distinct_uid"), ("ondemand", "twitter_distinct_uid")),
        (("ondemand", "twitter_partial_ordered"), ("ondemand", "twitter_partial_ordered")),
        (("ondemand", "twitter_partial_ordered"), ("typed", "twitter_partial_ordered")),
        (("ondemand", "twitter_partial_shuffled"), ("typed", "twitter_partial_shuffled")),
        (("ondemand", "twitter_find_tweet"), ("ondemand", "twitter_find_tweet")),
        (("ondemand", "canada_coords"), ("ondemand", "canada_coords")),
        (("ondemand", "citm_performances"), ("ondemand", "citm_performances")),
    ]
    for cpp_key, zig_key in parity_checks:
        if cpp_key in cpp_rows and zig_key in zig_rows:
            c_note = str(cpp_rows[cpp_key]["note"])
            z_note = str(zig_rows[zig_key]["note"])
            if c_note != z_note:
                raise AssertionError(f"Checksum mismatch for {cpp_key} vs {zig_key}: {c_note!r} != {z_note!r}")

    if not args.skip_zray:
        for tag, dataset, workload in (
            ("zray_ondemand", "twitter.json", "twitter_partial_ordered"),
            ("zray_typed", "twitter.json", "twitter_partial_ordered"),
            ("zray_typed_shuffled", "twitter_shuffled.json", "twitter_partial_shuffled"),
        ):
            endpoint = "ondemand" if tag == "zray_ondemand" else "typed"
            reference = zig_rows.get((endpoint, workload))
            row = zray_rows.get((tag, dataset))
            if not reference or not row:
                raise AssertionError(f"Missing checksum row for {tag} {dataset} vs {endpoint} {workload}")

            note = re.fullmatch(r"n=(\d+) text_b=(\d+) sum=(\d+)", str(reference["note"]))
            if not note:
                raise AssertionError(f"Invalid reference checksum for {workload}: {reference['note']}")

            count, text_bytes, ids = map(int, note.groups())
            expected = text_bytes ^ ids
            if count != 100 or row["checksum"] != expected:
                raise AssertionError(
                    f"{tag} {dataset}: checksum={row['checksum']}, expected={expected}, reference tweets={count}"
                )

    def fmt(row: dict[str, object] | None) -> str:
        if not row:
            return "—"
        return f"{row['med_gbps']:.2f} GB/s"

    print("\n## Core Pipeline & DOM Throughput\n")
    print("| Dataset | Zig Stage1 | C++ `dom` | Zig `dom_padded` | Zig `value_dom` | Zig `std.json` | zray stage1 | zray tape | zray value |")
    print("| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")
    for name in ("twitter.json", "canada.json", "citm_catalog.json", "gsoc-2018.json", "numbers.json"):
        print(
            "| "
            + " | ".join(
                [
                    f"`{name}`",
                    fmt(zig_rows.get(("stage1", name))),
                    fmt(cpp_rows.get(("dom", name))),
                    fmt(zig_rows.get(("dom_padded", name))),
                    fmt(zig_rows.get(("value_dom", name))),
                    fmt(zig_rows.get(("std.json", name))),
                    fmt(zray_rows.get(("zray_stage1", name))),
                    fmt(zray_rows.get(("zray_tape", name))),
                    fmt(zray_rows.get(("zray_parse", name))),
                ]
            )
            + " |"
        )

    print("\n## On-Demand, Typed Out-of-Order & Serialization\n")
    print("| Benchmark | C++ `simdjson` | Zig `zsimdjson` | Zig `std.json` | zray `std:json` | Parity |")
    print("| --- | ---: | ---: | ---: | ---: | --- |")
    special_rows = [
        *[
            (f"utf8 (`{name}`)", ("utf8", name), ("utf8", name), None, ("zray_utf8", name))
            for name in ("twitter.json", "canada.json", "gsoc-2018.json")
        ],
        ("ondemand (`twitter_partial_ordered`)", ("ondemand", "twitter_partial_ordered"), ("ondemand", "twitter_partial_ordered"), None, ("zray_ondemand", "twitter.json")),
        ("ondemand (`twitter_find_tweet`)", ("ondemand", "twitter_find_tweet"), ("ondemand", "twitter_find_tweet"), None, None),
        ("ondemand (`canada_coords`)", ("ondemand", "canada_coords"), ("ondemand", "canada_coords"), None, None),
        ("ondemand (`citm_performances`)", ("ondemand", "citm_performances"), ("ondemand", "citm_performances"), None, None),
        ("typed ordered", ("ondemand", "twitter_partial_ordered"), ("typed", "twitter_partial_ordered"), None, ("zray_typed", "twitter.json")),
        ("typed shuffled (`twitter_partial_shuffled`)", ("ondemand", "twitter_partial_shuffled"), ("typed", "twitter_partial_shuffled"), ("std.json", "twitter_partial_shuffled"), ("zray_typed_shuffled", "twitter_shuffled.json")),
        ("stringify (`twitter.json`)", None, ("stringify", "twitter.json"), None, ("zray_stringify", "twitter.json")),
        ("minify (`twitter.json`)", ("minify", "twitter.json"), ("minify", "twitter.json"), None, ("zray_minify", "twitter.json")),
        ("minify (`canada.json`)", ("minify", "canada.json"), ("minify", "canada.json"), None, ("zray_minify", "canada.json")),
    ]
    for label, ck, zk, sk, zrk in special_rows:
        note = ""
        if zk in zig_rows and zig_rows[zk]["note"]:
            note = f"`{zig_rows[zk]['note']}`"
        elif ck in cpp_rows and cpp_rows[ck]["note"]:
            note = f"`{cpp_rows[ck]['note']}`"
        print(
            "| "
            + " | ".join(
                [
                    label,
                    fmt(cpp_rows.get(ck) if ck else None),
                    fmt(zig_rows.get(zk) if zk else None),
                    fmt(zig_rows.get(sk) if sk else None),
                    fmt(zray_rows.get(zrk) if zrk else None),
                    note or "—",
                ]
            )
            + " |"
        )

    failures: list[str] = []
    if not args.skip_zray:
        print("\nzray ondemand scans statuses and reads eight fields per tweet, including two user fields.")
        print(f"\n## zray vs Same-Machine zsimdjson Parity (>= {ZRAY_ZSIMDJSON_PARITY_MIN * 100:.1f}%)\n")
        print("| Workload | zray `std:json` | Zig `zsimdjson` | Parity | Ref Floor | Status |")
        print("| --- | ---: | ---: | ---: | ---: | --- |")

        for zray_key, zig_key in ZRAY_TO_ZSIMDJSON_PAIR.items():
            zray_row = zray_rows.get(zray_key)
            zig_row = zig_rows.get(zig_key)
            ref = f"{ZRAY_FLOORS_GBPS[zray_key]:.2f} GB/s"
            parity = "—"
            status = "FAIL"

            if zray_row is None:
                failures.append(f"zray std:json missing med_gbps for {zray_key}")
            if zig_row is None:
                failures.append(f"zsimdjson missing med_gbps for {zig_key} (needed for {zray_key})")

            if zray_row is not None and zig_row is not None:
                zray_val = float(zray_row["med_gbps"])
                zig_val = float(zig_row["med_gbps"])
                ratio = zray_val / zig_val
                parity = f"{ratio * 100:.1f}%"
                if ratio >= ZRAY_ZSIMDJSON_PARITY_MIN:
                    status = "PASS"
                else:
                    failures.append(
                        f"zray std:json {zray_key} vs zsimdjson {zig_key}: "
                        f"{zray_val:.3f}/{zig_val:.3f} = {parity} < "
                        f"{ZRAY_ZSIMDJSON_PARITY_MIN * 100:.1f}% (ref {ref})"
                    )

            print(
                f"| {zray_key[0]} (`{zray_key[1]}`) | {fmt(zray_row)} | {fmt(zig_row)} | "
                f"{parity} | {ref} | {status} |"
            )

    if args.assert_no_regression:
        if cpp_rows:
            for (ck, zk), min_ratio in RELATIVE_CPP_PARITY_MIN.items():
                crow = cpp_rows.get(ck)
                zrow = zig_rows.get(zk)
                if crow is None or zrow is None:
                    failures.append(f"Missing parity row for {ck} vs {zk}")
                    continue
                ratio = float(zrow["med_gbps"]) / float(crow["med_gbps"])
                if ratio < min_ratio:
                    failures.append(
                        f"Relative parity regression {zk} vs {ck}: "
                        f"{float(zrow['med_gbps']):.3f}/{float(crow['med_gbps']):.3f} = {ratio:.2f}x < {min_ratio:.2f}x"
                    )

        for key, floor in NON_REGRESSION_FLOORS_GBPS.items():
            row = zig_rows.get(key)
            if row is None:
                failures.append(f"zsimdjson missing med_gbps for {key}")
                continue
            val = float(row["med_gbps"])
            if val < floor:
                failures.append(f"zsimdjson {key} med_gbps: {val:.3f} GB/s < {floor:.3f} GB/s")
        if failures:
            sys.stderr.write("\nNON-REGRESSION CHECK FAILED:\n  " + "\n  ".join(failures) + "\n")
            return 1
        print("\nNON_REGRESSION_FLOORS=PASS")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
