#!/usr/bin/env python3
"""Isolated Blood vs zray Wave B subsystem benchmark runner."""

import argparse
import hashlib
import json
import os
import re
import shutil
import statistics
import subprocess
import sys
import time

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
SKILL_DIR = os.path.dirname(SCRIPT_DIR)
REPO_ROOT = os.path.abspath(os.path.join(SKILL_DIR, "..", ".."))
BLOOD_REPO = os.path.abspath(os.path.join(REPO_ROOT, "..", "blood"))
DEFAULT_SCRATCH = os.path.join(REPO_ROOT, "tmp", "blood-as-teacher-lab")
DEFAULT_ZXC = os.path.join(REPO_ROOT, "packages", "cli", "zig-out", "bin", "zxc")
DEFAULT_BLOOD = os.path.expanduser("~/.local/blood/blood")

ROW_RE = re.compile(r"^ROW\s+(\S+)\s+(\d+)\s+(\d+)\s+(\d+)(?:\s+(\d+))?\s*$", re.MULTILINE)
TASKS_RE = re.compile(r"p50_ns=(\d+)\s+p95_ns=(\d+)\s+p99_ns=(\d+).*?checksum=(\d+)")
RSS_RE = re.compile(r"^\s*(\d+)\s+maximum resident set size\b", re.MULTILINE)
TIME_REAL_RE = re.compile(r"^\s*([0-9.]+)\s+real\b", re.MULTILINE)

WASM_EXPECTED = {
    "csv_parse_18k": 13248063396657084256,
    "csv_count_18k": 17577162451458092539,
    "regex_teddy_16": 16875476589529824599,
    "json_ndjson_64k": 1914450096090144537,
    "json_ndjson_dom": 1914450096090144537,
}

TASKS_GOLDEN = 12639980123957711825

SUITES = ["tasks_par", "compress_gzip", "wasm_kernels", "zoekt_trigram", "brc_10m"]

EMIT_MODULES = {
    "tasks_par": "rows/tasks_par.zx",
    "gzip_bench": "rows/gzip_bench.zx",
    "csv_bench": "rows/csv_bench.zx",
    "regex_teddy_bench": "rows/regex_teddy_bench.zx",
    "json_ndjson_bench": "rows/json_ndjson_bench.zx",
    "zoekt_index": "rows/zoekt_index.zx",
    "zoekt_search": "rows/zoekt_search.zx",
    "brc_10m": "rows/brc_10m.zx",
}


def run_cmd(cmd: list[str], cwd: str | None = None, env: dict | None = None) -> subprocess.CompletedProcess:
    proc = subprocess.run(cmd, cwd=cwd, env=env, text=True, capture_output=True)
    if proc.returncode != 0:
        print(f"COMMAND FAILED ({proc.returncode}): {' '.join(cmd)}", file=sys.stderr)
        if proc.stdout:
            print(proc.stdout, file=sys.stderr)
        if proc.stderr:
            print(proc.stderr, file=sys.stderr)
        sys.exit(proc.returncode)
    return proc


def build_subsystems(scratch: str, zxc: str, blood: str) -> dict[str, str]:
    bin_dir = os.path.join(scratch, "bin")
    os.makedirs(bin_dir, exist_ok=True)

    blood_ws = os.path.join(scratch, "blood_sub_ws")
    if os.path.exists(blood_ws):
        shutil.rmtree(blood_ws)
    os.makedirs(os.path.join(blood_ws, "pkg"), exist_ok=True)
    shutil.copytree(os.path.join(BLOOD_REPO, "pkg", "verify"), os.path.join(blood_ws, "pkg", "verify"))
    shutil.copytree(os.path.join(BLOOD_REPO, "pkg", "csv"), os.path.join(blood_ws, "pkg", "csv"))
    shutil.copytree(os.path.join(BLOOD_REPO, "pkg", "regex"), os.path.join(blood_ws, "pkg", "regex"))
    shutil.copytree(os.path.join(SKILL_DIR, "subsystems", "blood_sub"), os.path.join(blood_ws, "app"))
    with open(os.path.join(blood_ws, "workspace.blood"), "w", encoding="utf-8") as f:
        f.write('Workspace {\n    members: ["pkg/verify", "pkg/csv", "pkg/regex", "app"]\n}\n')
    blood_sub = os.path.join(bin_dir, "blood_sub")
    run_cmd([blood, "load", "."], cwd=blood_ws)
    run_cmd([blood, "build", "sub_cmp.main", "-o", blood_sub], cwd=blood_ws)

    zray_src = os.path.join(scratch, "zray_sub_src")
    shutil.rmtree(zray_src, ignore_errors=True)
    shutil.copytree(os.path.join(SKILL_DIR, "subsystems", "zray_sub"), zray_src)
    env = os.environ.copy()
    env["ZXC_RESIDENT_GENERATOR"] = "0"
    run_cmd([zxc, "check", "main.rx", "--project", "pkg.yaml"], cwd=zray_src, env=env)
    zray_fast = os.path.join(bin_dir, "zray_sub_fast")
    zray_safe = os.path.join(bin_dir, "zray_sub_safe")
    run_cmd([zxc, "build", "main.rx", "--project", "pkg.yaml", "--mode", "app", "--optimize", "fast", "--out", zray_fast], cwd=zray_src, env=env)
    run_cmd([zxc, "build", "main.rx", "--project", "pkg.yaml", "--mode", "app", "--optimize", "safe", "--out", zray_safe], cwd=zray_src, env=env)

    return {
        "blood_sub": blood_sub,
        "blood_tasks": os.path.join(bin_dir, "blood_tasks"),
        "blood_zoekt": os.path.join(bin_dir, "blood_zoekt"),
        "blood_1brc": os.path.join(bin_dir, "blood_1brc"),
        "zray_fast": zray_fast,
        "zray_safe": zray_safe,
    }


def emit_zig_modules(scratch: str, zxc: str, modules: list[str]) -> None:
    zray_src = os.path.join(scratch, "zray_sub_src")
    if not os.path.isdir(zray_src):
        shutil.copytree(os.path.join(SKILL_DIR, "subsystems", "zray_sub"), zray_src)
    inspect_dir = os.path.join(scratch, "inspect")
    os.makedirs(inspect_dir, exist_ok=True)
    env = os.environ.copy()
    env["ZXC_RESIDENT_GENERATOR"] = "0"
    for mod in modules:
        rel = EMIT_MODULES.get(mod)
        if not rel:
            print(f"Unknown emit module {mod}", file=sys.stderr)
            continue
        out_zig = os.path.join(inspect_dir, f"{mod}.zig")
        run_cmd([zxc, rel, "--project", "pkg.yaml", "--warn-loop-copy", "--out", out_zig], cwd=zray_src, env=env)
        print(f"EMIT {mod} -> {out_zig}")


def run_timed(cmd: list[str], env: dict | None = None, timeout: int = 300) -> dict:
    proc = subprocess.run(["/usr/bin/time", "-l", *cmd], env=env, capture_output=True, text=True, timeout=timeout)
    m_rss = RSS_RE.search(proc.stderr)
    m_real = TIME_REAL_RE.search(proc.stderr)
    rss_bytes = int(m_rss.group(1)) if m_rss else 0
    real_s = float(m_real.group(1)) if m_real else 0.0
    return {
        "rc": proc.returncode,
        "stdout": proc.stdout,
        "stderr": proc.stderr,
        "rss_mib": rss_bytes / 1048576.0,
        "real_ms": real_s * 1000.0,
    }


def parse_row_line(text: str) -> dict | None:
    m = ROW_RE.search(text)
    if not m:
        return None
    name, ck, med_ns, min_ns, extra = m.groups()
    return {
        "name": name,
        "checksum": int(ck),
        "median_ns": int(med_ns),
        "min_ns": int(min_ns),
        "median_ms": int(med_ns) / 1_000_000.0,
        "min_ms": int(min_ns) / 1_000_000.0,
        "extra": int(extra) if extra is not None else 0,
    }


def bench_tasks_par(bins: dict[str, str], ncpu: int) -> list[dict]:
    rows = []
    for row_name, shape in [("tasks_par_packed", "packed"), ("tasks_par_nested", "nested")]:
        entry = {"row": row_name}
        b_env = os.environ.copy()
        b_env["BLOOD_THREADS"] = str(ncpu)
        b_env["ROUNDS"] = "11"
        b_env["WARMUP"] = "2"
        b_env["SHAPE"] = shape
        res_b = run_timed([bins["blood_tasks"]], env=b_env)
        mb = TASKS_RE.search(res_b["stderr"])
        if res_b["rc"] == 0 and mb:
            p50, p95, p99, ck = [int(x) for x in mb.groups()]
            entry["blood"] = {"ok": True, "checksum": ck, "median_ms": p50 / 1e6, "min_ms": p50 / 1e6, "p95_ms": p95 / 1e6, "rss_mib": res_b["rss_mib"]}
        else:
            entry["blood"] = {"ok": False, "err": res_b["stderr"][:200]}

        for lbl in ("zray_fast", "zray_safe"):
            res_z = run_timed([bins[lbl], row_name])
            pz = parse_row_line(res_z["stdout"])
            if res_z["rc"] == 0 and pz:
                entry[lbl] = {"ok": True, "checksum": pz["checksum"], "median_ms": pz["median_ms"], "min_ms": pz["min_ms"], "rss_mib": res_z["rss_mib"]}
            else:
                entry[lbl] = {"ok": False, "err": (res_z["stderr"] or res_z["stdout"])[:200]}
        rows.append(entry)
    return rows


def bench_simple_rows(bins: dict[str, str], specs: list[tuple[str, str]]) -> list[dict]:
    rows = []
    for row_name, fix_path in specs:
        entry = {"row": row_name}
        b_arg = fix_path if fix_path else "x"
        rb = run_timed([bins["blood_sub"], row_name, b_arg])
        pb = parse_row_line(rb["stdout"])
        entry["blood"] = {"ok": rb["rc"] == 0 and pb is not None, **(pb or {}), "rss_mib": rb["rss_mib"]}
        for lbl in ("zray_fast", "zray_safe"):
            cmd = [bins[lbl], row_name] + ([fix_path] if fix_path else [])
            rz = run_timed(cmd)
            pz = parse_row_line(rz["stdout"])
            entry[lbl] = {"ok": rz["rc"] == 0 and pz is not None, **(pz or {}), "rss_mib": rz["rss_mib"], "err": (rz["stderr"] or rz["stdout"])[:180] if not pz else ""}
        rows.append(entry)
    return rows


def bench_json_dom_extra(bins: dict[str, str], ndjson_path: str) -> dict:
    entry = {"row": "json_ndjson_dom"}
    for lbl in ("zray_fast", "zray_safe"):
        rz = run_timed([bins[lbl], "json_ndjson_dom", ndjson_path])
        pz = parse_row_line(rz["stdout"])
        entry[lbl] = {"ok": rz["rc"] == 0 and pz is not None, **(pz or {}), "rss_mib": rz["rss_mib"]}
    return entry


def parse_zoekt_timed(stdout: str) -> dict:
    build_ns = 0
    per_q: dict[int, list[float]] = {i: [] for i in range(12)}
    hits: dict[int, int] = {}
    for line in stdout.splitlines():
        parts = line.split("\t")
        if parts[0] == "build" and len(parts) >= 2:
            build_ns = int(parts[1])
        elif parts[0] == "q" and len(parts) >= 5:
            qi = int(parts[1])
            cnt = int(parts[2])
            calls = int(parts[3])
            ns = int(parts[4])
            hits[qi] = cnt // max(calls, 1)
            per_q.setdefault(qi, []).append((ns / max(calls, 1)) / 1000.0)
    q_meds = {qi: statistics.median(vals) for qi, vals in per_q.items() if vals}
    sorted_meds = sorted(q_meds.values())
    overall_med = statistics.median(sorted_meds) if sorted_meds else 0.0
    p90 = sorted_meds[min(len(sorted_meds) - 1, int(0.9 * len(sorted_meds)))] if sorted_meds else 0.0
    p99 = sorted_meds[-1] if sorted_meds else 0.0
    return {
        "build_ms": build_ns / 1_000_000.0,
        "q_median_us": q_meds,
        "overall_median_us": overall_med,
        "p90_us": p90,
        "p99_us": p99,
        "hits": hits,
    }


def bench_zoekt(bins: dict[str, str], fixtures_dir: str) -> dict:
    corpus = os.path.join(fixtures_dir, "zoekt_corpus_8k.bin")
    workload = os.path.join(fixtures_dir, "zoekt_workload_8k.bin")

    # 1. Parity check (rounds=0)
    pb0 = run_cmd([bins["blood_zoekt"], corpus, workload, "index", "0"])
    blood_counts = {}
    for line in pb0.stdout.splitlines():
        if line.startswith("q\t"):
            parts = line.split("\t")
            blood_counts[int(parts[1])] = int(parts[2])

    pz0 = run_cmd([bins["zray_fast"], "zoekt_0", corpus, workload])
    zray_counts = {}
    zray_hashes = {}
    for line in pz0.stdout.splitlines():
        if line.startswith("q\t"):
            parts = line.split("\t")
            zray_counts[int(parts[1])] = int(parts[2])
            if len(parts) >= 4:
                zray_hashes[int(parts[1])] = int(parts[3])

    parity_ok = (blood_counts == zray_counts) and (len(blood_counts) == 12)

    # 2. Timed rounds=10
    rb = run_timed([bins["blood_zoekt"], corpus, workload, "index", "10"])
    rf = run_timed([bins["zray_fast"], "zoekt_10", corpus, workload])
    rs = run_timed([bins["zray_safe"], "zoekt_10", corpus, workload])

    return {
        "parity_ok": parity_ok,
        "blood_counts": blood_counts,
        "zray_counts": zray_counts,
        "zray_hashes": zray_hashes,
        "blood": {**parse_zoekt_timed(rb["stdout"]), "rss_mib": rb["rss_mib"], "ok": rb["rc"] == 0},
        "zray_fast": {**parse_zoekt_timed(rf["stdout"]), "rss_mib": rf["rss_mib"], "ok": rf["rc"] == 0},
        "zray_safe": {**parse_zoekt_timed(rs["stdout"]), "rss_mib": rs["rss_mib"], "ok": rs["rc"] == 0},
    }


def bench_1brc(bins: dict[str, str], fixtures_dir: str, ncpu: int) -> dict:
    meas = os.path.join(fixtures_dir, "measurements_10m.txt")
    exp_file = os.path.join(fixtures_dir, "brc_10m_expected.txt")
    exp_sha = hashlib.sha256(open(exp_file, "rb").read()).hexdigest()

    results = {"expected_sha256": exp_sha, "variants": {}}
    runs = [
        ("blood_1t", [bins["blood_1brc"], meas], {"BLOOD_THREADS": "1"}),
        ("blood_par", [bins["blood_1brc"], meas], {"BLOOD_THREADS": str(ncpu)}),
        ("zray_fast_1t", [bins["zray_fast"], "brc_10m_single", meas], {}),
        ("zray_safe_1t", [bins["zray_safe"], "brc_10m_single", meas], {}),
        ("zray_fast_par", [bins["zray_fast"], "brc_10m_par", meas], {}),
        ("zray_safe_par", [bins["zray_safe"], "brc_10m_par", meas], {}),
    ]
    for name, cmd, extra_env in runs:
        env = os.environ.copy()
        env.update(extra_env)
        # Run 3 times and take median real_ms + max rss
        times = []
        rss = []
        sha = ""
        ok = True
        for _ in range(3):
            r = run_timed(cmd, env=env, timeout=300)
            if r["rc"] != 0:
                ok = False
                break
            sha = hashlib.sha256(r["stdout"].encode("utf-8")).hexdigest()
            if sha != exp_sha:
                ok = False
            times.append(r["real_ms"])
            rss.append(r["rss_mib"])
        results["variants"][name] = {
            "ok": ok,
            "sha256_match": sha == exp_sha,
            "sha256": sha,
            "median_ms": statistics.median(times) if times else 0.0,
            "min_ms": min(times) if times else 0.0,
            "rss_mib": max(rss) if rss else 0.0,
        }
    return results


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--scratch-dir", default=DEFAULT_SCRATCH)
    ap.add_argument("--zxc", default=DEFAULT_ZXC)
    ap.add_argument("--blood", default=DEFAULT_BLOOD)
    ap.add_argument("--skip-build", action="store_true")
    ap.add_argument("--only", default="")
    ap.add_argument("--emit-zig", default="")
    args = ap.parse_args()

    if args.emit_zig:
        mods = [m.strip() for m in args.emit_zig.split(",") if m.strip()]
        emit_zig_modules(args.scratch_dir, args.zxc, mods)
        if not args.only:
            return 0

    bin_dir = os.path.join(args.scratch_dir, "bin")
    fixtures_dir = os.path.join(args.scratch_dir, "fixtures")
    if args.skip_build:
        bins = {
            "blood_sub": os.path.join(bin_dir, "blood_sub"),
            "blood_tasks": os.path.join(bin_dir, "blood_tasks"),
            "blood_zoekt": os.path.join(bin_dir, "blood_zoekt"),
            "blood_1brc": os.path.join(bin_dir, "blood_1brc"),
            "zray_fast": os.path.join(bin_dir, "zray_sub_fast"),
            "zray_safe": os.path.join(bin_dir, "zray_sub_safe"),
        }
    else:
        bins = build_subsystems(args.scratch_dir, args.zxc, args.blood)

    selected = [s.strip() for s in args.only.split(",") if s.strip()] if args.only else list(SUITES)
    ncpu = os.cpu_count() or 12
    time.sleep(2.0)

    out: dict = {"ncpu": ncpu}

    if "tasks_par" in selected:
        out["tasks_par"] = bench_tasks_par(bins, ncpu)
        print("\n=== SUITE 1: tasks_par (32x128x64, golden=12639980123957711825) ===")
        for e in out["tasks_par"]:
            b, f, s = e["blood"], e["zray_fast"], e["zray_safe"]
            print(f"{e['row']:<20} Blood={b.get('median_ms', -1):.3f}ms ({b.get('rss_mib', 0):.2f}MiB) ck={b.get('checksum')} | zray_fast={f.get('median_ms', -1):.3f}ms ({f.get('rss_mib', 0):.2f}MiB) ck={f.get('checksum')} | ratio={f.get('median_ms', 0)/max(b.get('median_ms', 1e-6), 1e-6):.2f}x | safe={s.get('median_ms', -1):.3f}ms")

    if "compress_gzip" in selected:
        out["compress_gzip"] = bench_simple_rows(bins, [
            ("gzip_enc_text", ""),
            ("gzip_dec_text", ""),
            ("gzip_enc_bin", ""),
            ("gzip_dec_bin", ""),
        ])
        print("\n=== SUITE 2: compress_gzip (1 MiB synthetic_text & binary) ===")
        for e in out["compress_gzip"]:
            b, f, s = e["blood"], e["zray_fast"], e["zray_safe"]
            print(f"{e['row']:<18} Blood={b.get('median_ms', -1):.3f}ms ({b.get('rss_mib', 0):.2f}MiB coded={b.get('extra')}B) | fast={f.get('median_ms', -1):.3f}ms ({f.get('rss_mib', 0):.2f}MiB coded={f.get('extra')}B) | ratio={f.get('median_ms', 0)/max(b.get('median_ms', 1e-6), 1e-6):.2f}x | safe={s.get('median_ms', -1):.3f}ms | match={b.get('checksum') == f.get('checksum') == s.get('checksum')} ({f.get('checksum')})")

    if "wasm_kernels" in selected:
        specs = [
            ("csv_parse_18k", os.path.join(fixtures_dir, "csv_18k.csv")),
            ("csv_count_18k", os.path.join(fixtures_dir, "csv_18k.csv")),
            ("regex_teddy_16", os.path.join(fixtures_dir, "regex_corpus.txt")),
            ("json_ndjson_64k", os.path.join(fixtures_dir, "ndjson_64k.ndjson")),
        ]
        wk = bench_simple_rows(bins, specs)
        dom = bench_json_dom_extra(bins, os.path.join(fixtures_dir, "ndjson_64k.ndjson"))
        out["wasm_kernels"] = wk + [dom]
        print("\n=== SUITE 3: wasm_kernels (native host, SHA-256 pinned fixtures) ===")
        for e in wk:
            b, f, s = e["blood"], e["zray_fast"], e["zray_safe"]
            exp = WASM_EXPECTED[e["row"]]
            print(f"{e['row']:<18} Blood={b.get('median_ms', -1):.3f}ms ({b.get('rss_mib', 0):.2f}MiB) | fast={f.get('median_ms', -1):.3f}ms ({f.get('rss_mib', 0):.2f}MiB) | ratio={f.get('median_ms', 0)/max(b.get('median_ms', 1e-6), 1e-6):.2f}x | safe={s.get('median_ms', -1):.3f}ms | golden_ok={b.get('checksum') == f.get('checksum') == s.get('checksum') == exp} (b={b.get('checksum')}, f={f.get('checksum')})")
        print(f"json_ndjson_dom    zray_fast={dom['zray_fast'].get('median_ms', -1):.3f}ms ({dom['zray_fast'].get('rss_mib', 0):.2f}MiB) safe={dom['zray_safe'].get('median_ms', -1):.3f}ms golden_ok={dom['zray_fast'].get('checksum') == WASM_EXPECTED['json_ndjson_64k']}")

    if "zoekt_trigram" in selected:
        z = bench_zoekt(bins, fixtures_dir)
        out["zoekt_trigram"] = z
        print("\n=== SUITE 4: zoekt_trigram (8,192 docs, 12 queries) ===")
        print(f"parity_ok={z['parity_ok']} blood_counts={z['blood_counts']} zray_counts={z['zray_counts']}")
        print(f"build: Blood={z['blood']['build_ms']:.2f}ms (RSS={z['blood']['rss_mib']:.2f}MiB) | zray_fast={z['zray_fast']['build_ms']:.2f}ms (RSS={z['zray_fast']['rss_mib']:.2f}MiB) | zray_safe={z['zray_safe']['build_ms']:.2f}ms (RSS={z['zray_safe']['rss_mib']:.2f}MiB)")
        print(f"query: Blood med={z['blood']['overall_median_us']:.2f}us p90={z['blood']['p90_us']:.2f}us p99={z['blood']['p99_us']:.2f}us | zray_fast med={z['zray_fast']['overall_median_us']:.2f}us p90={z['zray_fast']['p90_us']:.2f}us p99={z['zray_fast']['p99_us']:.2f}us | zray_safe med={z['zray_safe']['overall_median_us']:.2f}us")
        for qi in range(12):
            bm = z["blood"]["q_median_us"].get(qi, 0.0)
            fm = z["zray_fast"]["q_median_us"].get(qi, 0.0)
            sm = z["zray_safe"]["q_median_us"].get(qi, 0.0)
            print(f"  q{qi:<2} hits={z['blood']['hits'].get(qi, -1):<6} Blood={bm:8.2f}us | zray_fast={fm:9.2f}us ({fm/max(bm, 1e-6):6.2f}x) | safe={sm:9.2f}us")

    if "brc_10m" in selected:
        brc = bench_1brc(bins, fixtures_dir, ncpu)
        out["brc_10m"] = brc
        print("\n=== SUITE 5: brc_10m (10,000,000 rows, ~138 MB, byte-for-byte SHA-256 parity) ===")
        for k, v in brc["variants"].items():
            print(f"{k:<16} ok={v['ok']} sha_match={v['sha256_match']} med={v['median_ms']:.1f}ms min={v['min_ms']:.1f}ms rss={v['rss_mib']:.2f}MiB")

    out_path = os.path.join(args.scratch_dir, "subsystems_results.json")
    with open(out_path, "w", encoding="utf-8") as f:
        json.dump(out, f, indent=2)
    print(f"\nSaved {out_path}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
