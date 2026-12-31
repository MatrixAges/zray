#!/usr/bin/env python3
"""Isolated 4-way benchmark runner for packages/kit (zray vs Blood vs Zig vs Rust)."""

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import time

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
REPO_ROOT = os.path.abspath(os.path.join(SCRIPT_DIR, ".."))
BENCH_DIR = os.path.join(REPO_ROOT, "benchmarks", "kit_4way")
KIT_DIR = os.path.join(REPO_ROOT, "packages", "kit")
DEFAULT_SCRATCH = os.path.join(REPO_ROOT, "tmp", "kit-bench-lab")
DEFAULT_ZXC = os.path.join(REPO_ROOT, "packages", "cli", "zig-out", "bin", "zxc")
DEFAULT_BLOOD = os.path.expanduser("~/.local/blood/blood")

ALL_ROWS = [
    "linked_list_churn",
    "deque_window",
    "lru_dual_bound",
    "heap_d4_update",
    "circular_buffer_ring",
    "linked_hash_map_order",
    "top_k_stream",
    "multi_map_chains",
    "multi_set_ops",
    "bi_map_churn",
    "disjoint_set_uf",
    "sparse_set_ops",
    "sparse_map_ops",
    "bit_vector_rank_select",
    "bloom_filter_blocked",
    "ordered_map_btree",
    "ordered_set_rank",
    "skip_list_ordered",
    "fenwick_prefix",
    "segment_tree_lazy",
    "matrix_ikj_mul",
    "trie_radix_prefix",
    "trie_map_lookup",
    "suffix_array_lcp",
    "inverted_index_gallop",
    "symspell_lookup",
    "fuzzy_map_myers",
    "interval_tree_stab",
    "kd_tree_knn",
    "bk_tree_hamming",
    "vp_tree_metric",
    "graph_csr_algos",
    "persistent_map_hamt",
    "persistent_set_hamt",
    "persistent_vec_trie",
    "persistent_stack_share",
    "history_time_travel",
]

ROW_FILES = {
    "linked_list_churn": "rows/linked_list_churn.zx",
    "deque_window": "rows/deque_window.zx",
    "lru_dual_bound": "rows/lru_dual_bound.zx",
    "heap_d4_update": "rows/heap_d4_update.zx",
    "circular_buffer_ring": "rows/circular_buffer_ring.zx",
    "linked_hash_map_order": "rows/linked_hash_map_order.zx",
    "top_k_stream": "rows/top_k_stream.zx",
    "multi_map_chains": "rows/multi_map_chains.zx",
    "multi_set_ops": "rows/multi_set_ops.zx",
    "bi_map_churn": "rows/bi_map_churn.zx",
    "disjoint_set_uf": "rows/disjoint_set_uf.zx",
    "sparse_set_ops": "rows/sparse_set_ops.zx",
    "sparse_map_ops": "rows/sparse_map_ops.zx",
    "bit_vector_rank_select": "rows/bit_vector_rank_select.zx",
    "bloom_filter_blocked": "rows/bloom_filter_blocked.zx",
    "ordered_map_btree": "rows/ordered_map_btree.zx",
    "ordered_set_rank": "rows/ordered_set_rank.zx",
    "skip_list_ordered": "rows/skip_list_ordered.zx",
    "fenwick_prefix": "rows/fenwick_prefix.zx",
    "segment_tree_lazy": "rows/segment_tree_lazy.zx",
    "matrix_ikj_mul": "rows/matrix_ikj_mul.zx",
    "trie_radix_prefix": "rows/trie_radix_prefix.zx",
    "trie_map_lookup": "rows/trie_map_lookup.zx",
    "suffix_array_lcp": "rows/suffix_array_lcp.zx",
    "inverted_index_gallop": "rows/inverted_index_gallop.zx",
    "symspell_lookup": "rows/symspell_lookup.zx",
    "fuzzy_map_myers": "rows/fuzzy_map_myers.zx",
    "interval_tree_stab": "rows/interval_tree_stab.zx",
    "kd_tree_knn": "rows/kd_tree_knn.zx",
    "bk_tree_hamming": "rows/bk_tree_hamming.zx",
    "vp_tree_metric": "rows/vp_tree_metric.zx",
    "graph_csr_algos": "rows/graph_csr_algos.zx",
    "persistent_map_hamt": "rows/persistent_map_hamt.zx",
    "persistent_set_hamt": "rows/persistent_set_hamt.zx",
    "persistent_vec_trie": "rows/persistent_vec_trie.zx",
    "persistent_stack_share": "rows/persistent_stack_share.zx",
    "history_time_travel": "rows/history_time_travel.zx",
}

ROW_RE = re.compile(r"^ROW\s+(\S+)\s+(\d+)\s+(\d+)\s+(\d+)\s*$", re.MULTILINE)
RSS_RE = re.compile(r"^\s*(\d+)\s+maximum resident set size\b", re.MULTILINE)


def run_cmd(cmd: list[str], cwd: str | None = None, env: dict | None = None) -> None:
    proc = subprocess.run(cmd, cwd=cwd, env=env, text=True, capture_output=True)
    if proc.returncode != 0:
        print(f"COMMAND FAILED ({proc.returncode}): {' '.join(cmd)}", file=sys.stderr)
        if proc.stdout:
            print(proc.stdout, file=sys.stderr)
        if proc.stderr:
            print(proc.stderr, file=sys.stderr)
        sys.exit(proc.returncode)


def stage_zray_src(scratch: str) -> str:
    zray_src = os.path.join(scratch, "zray_src")
    shutil.rmtree(zray_src, ignore_errors=True)
    shutil.copytree(os.path.join(BENCH_DIR, "zray"), zray_src)
    kit_dst = os.path.join(zray_src, "pkgs", "kit")
    os.makedirs(os.path.dirname(kit_dst), exist_ok=True)
    shutil.copytree(KIT_DIR, kit_dst)
    return zray_src


def build_all(scratch: str, zxc: str, blood: str) -> tuple[dict[str, str], dict[str, str]]:
    bin_dir = os.path.join(scratch, "bin")
    os.makedirs(bin_dir, exist_ok=True)

    bins: dict[str, str] = {}
    skipped: dict[str, str] = {}

    zray_src = stage_zray_src(scratch)
    env = os.environ.copy()
    env["ZXC_RESIDENT_GENERATOR"] = "0"
    run_cmd([zxc, "check", "main.rx", "--project", "pkg.yaml"], cwd=zray_src, env=env)
    zray_fast = os.path.join(bin_dir, "zray_fast")
    zray_safe = os.path.join(bin_dir, "zray_safe")
    run_cmd(
        [zxc, "build", "main.rx", "--project", "pkg.yaml", "--mode", "app", "--optimize", "fast", "--out", zray_fast],
        cwd=zray_src,
        env=env,
    )
    run_cmd(
        [zxc, "build", "main.rx", "--project", "pkg.yaml", "--mode", "app", "--optimize", "safe", "--out", zray_safe],
        cwd=zray_src,
        env=env,
    )
    bins["zray_fast"] = zray_fast
    bins["zray_safe"] = zray_safe

    blood_src = os.path.join(scratch, "blood_src")
    shutil.rmtree(blood_src, ignore_errors=True)
    shutil.copytree(os.path.join(BENCH_DIR, "blood"), blood_src)
    if blood and os.path.isfile(blood) and os.access(blood, os.X_OK):
        blood_bin = os.path.join(bin_dir, "blood_bench")
        run_cmd([blood, "load", "."], cwd=blood_src)
        run_cmd([blood, "build", "kit_bench.main", "-o", blood_bin], cwd=blood_src)
        bins["blood"] = blood_bin
    else:
        skipped["blood"] = f"blood binary not found or not executable: {blood}"

    zig_src = os.path.join(scratch, "zig_src")
    shutil.rmtree(zig_src, ignore_errors=True)
    shutil.copytree(os.path.join(BENCH_DIR, "zig"), zig_src)
    zig_exe = shutil.which("zig")
    if zig_exe:
        zig_bin = os.path.join(bin_dir, "zig_bench")
        run_cmd([zig_exe, "build-exe", "main.zig", "-O", "ReleaseFast", f"-femit-bin={zig_bin}"], cwd=zig_src)
        bins["zig"] = zig_bin
    else:
        skipped["zig"] = "zig not found on PATH"

    rust_src = os.path.join(scratch, "rust_src")
    shutil.rmtree(rust_src, ignore_errors=True)
    shutil.copytree(os.path.join(BENCH_DIR, "rust"), rust_src)
    rustc_exe = shutil.which("rustc")
    if rustc_exe:
        rust_bin = os.path.join(bin_dir, "rust_bench")
        run_cmd(
            [rustc_exe, "-O", "-C", "opt-level=3", "-C", "target-cpu=native", "-C", "codegen-units=1", "main.rs", "-o", rust_bin],
            cwd=rust_src,
        )
        bins["rust"] = rust_bin
    else:
        skipped["rust"] = "rustc not found on PATH"

    return bins, skipped


def discover_existing_bins(scratch: str) -> tuple[dict[str, str], dict[str, str]]:
    bin_dir = os.path.join(scratch, "bin")
    candidates = {
        "zray_fast": os.path.join(bin_dir, "zray_fast"),
        "zray_safe": os.path.join(bin_dir, "zray_safe"),
        "blood": os.path.join(bin_dir, "blood_bench"),
        "zig": os.path.join(bin_dir, "zig_bench"),
        "rust": os.path.join(bin_dir, "rust_bench"),
    }
    bins: dict[str, str] = {}
    skipped: dict[str, str] = {}
    for label, path in candidates.items():
        if os.path.isfile(path) and os.access(path, os.X_OK):
            bins[label] = path
        else:
            skipped[label] = f"missing binary in skip-build mode: {path}"
    return bins, skipped


def emit_zig_files(scratch: str, zxc: str, rows: list[str]) -> None:
    zray_src = os.path.join(scratch, "zray_src")
    if not os.path.isdir(zray_src) or not os.path.isdir(os.path.join(zray_src, "pkgs", "kit")):
        zray_src = stage_zray_src(scratch)
    inspect_dir = os.path.join(scratch, "inspect")
    os.makedirs(inspect_dir, exist_ok=True)
    env = os.environ.copy()
    env["ZXC_RESIDENT_GENERATOR"] = "0"
    for row in rows:
        rel = ROW_FILES.get(row)
        if not rel:
            print(f"WARN unknown emit-zig row: {row}", file=sys.stderr)
            continue
        out_zig = os.path.join(inspect_dir, f"{row}.zig")
        run_cmd([zxc, rel, "--project", "pkg.yaml", "--out", out_zig], cwd=zray_src, env=env)
        print(f"EMIT {row} -> {out_zig}")


def run_one(bin_path: str, row: str) -> dict:
    proc = subprocess.run(["/usr/bin/time", "-l", bin_path, row], capture_output=True, text=True, timeout=600)
    if proc.returncode != 0:
        return {"ok": False, "returncode": proc.returncode, "stdout": proc.stdout, "stderr": proc.stderr}
    m_row = ROW_RE.search(proc.stdout)
    m_rss = RSS_RE.search(proc.stderr)
    if not m_row or not m_rss:
        return {
            "ok": False,
            "returncode": proc.returncode,
            "stdout": proc.stdout,
            "stderr": proc.stderr,
            "error": "parse_failed",
        }
    _, ck_s, med_s, min_s = m_row.groups()
    rss_bytes = int(m_rss.group(1))
    med_ns = int(med_s)
    min_ns = int(min_s)
    return {
        "ok": True,
        "checksum": int(ck_s),
        "median_ns": med_ns,
        "min_ns": min_ns,
        "median_ms": med_ns / 1_000_000.0,
        "min_ms": min_ns / 1_000_000.0,
        "rss_bytes": rss_bytes,
        "rss_mib": rss_bytes / 1048576.0,
    }


def fmt_ms(entry: dict | None) -> str:
    if not entry:
        return "SKIP"
    return f"{entry['median_ms']:.3f}" if entry.get("ok") else "FAIL"


def fmt_ratio(rf: dict | None, other: dict | None) -> str:
    if not (rf and other and rf.get("ok") and other.get("ok") and other["median_ms"] > 0):
        return "-"
    return f"{rf['median_ms'] / other['median_ms']:.2f}x"


def fmt_rss(entry: dict | None) -> str:
    if not entry or not entry.get("ok"):
        return "-"
    return f"{entry['rss_mib']:.2f}"


def fmt_rss_ratio(rf: dict | None, rb: dict | None) -> str:
    if not (rf and rb and rf.get("ok") and rb.get("ok")):
        return "-"
    return f"{rf['rss_mib'] / max(rb['rss_mib'], 0.1):.2f}x"


def summarize_outliers(results: dict, selected: list[str]) -> tuple[list[str], list[str]]:
    rss_over: list[str] = []
    lat_over: list[str] = []
    rows = results.get("rows", {})
    for row in selected:
        rmap = rows.get(row, {})
        rf = rmap.get("zray_fast")
        if not (rf and rf.get("ok")):
            continue
        rb = rmap.get("blood")
        if rb and rb.get("ok"):
            rss_r = rf["rss_mib"] / max(rb["rss_mib"], 0.1)
            if rss_r > 1.50:
                rss_over.append(f"{row}({rss_r:.2f}x)")
        worst_opp = None
        worst_r = 0.0
        for opp in ("blood", "zig", "rust"):
            ro = rmap.get(opp)
            if not (ro and ro.get("ok")):
                continue
            lat_r = rf["median_ms"] / max(ro["median_ms"], 1e-6)
            if lat_r > 1.06 and lat_r > worst_r:
                worst_r = lat_r
                worst_opp = opp
        if worst_opp is not None:
            lat_over.append(f"{row}({worst_r:.2f}x/{worst_opp})")
    return rss_over, lat_over


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--scratch-dir", default=DEFAULT_SCRATCH)
    ap.add_argument("--zxc", default=DEFAULT_ZXC)
    ap.add_argument("--blood", default=DEFAULT_BLOOD)
    ap.add_argument("--skip-build", action="store_true")
    ap.add_argument("--only", default="")
    ap.add_argument("--emit-zig", default="")
    ap.add_argument("--assert-target", action="store_true")
    args = ap.parse_args()

    os.makedirs(args.scratch_dir, exist_ok=True)

    if args.emit_zig:
        emit_rows = [r.strip() for r in args.emit_zig.split(",") if r.strip()]
        emit_zig_files(args.scratch_dir, args.zxc, emit_rows)
        if not args.only:
            return 0

    if args.skip_build:
        bins, skipped = discover_existing_bins(args.scratch_dir)
    else:
        bins, skipped = build_all(args.scratch_dir, args.zxc, args.blood)

    for label, reason in skipped.items():
        print(f"SKIP {label:<10} {reason}", flush=True)

    if args.only:
        selected = [r.strip() for r in args.only.split(",") if r.strip()]
    else:
        selected = list(ALL_ROWS)

    run_order = [lbl for lbl in ("zray_fast", "zray_safe", "blood", "zig", "rust") if lbl in bins]
    if not run_order:
        print("No runnable benchmark binaries found.", file=sys.stderr)
        return 2

    time.sleep(1.0)

    results = {
        "runners": run_order,
        "skipped": skipped,
        "rows": {},
        "failures": [],
        "checksum_mismatches": [],
    }
    for row in selected:
        results["rows"][row] = {}
        for label in run_order:
            res = run_one(bins[label], row)
            results["rows"][row][label] = res
            if not res.get("ok"):
                results["failures"].append({"row": row, "bin": label, "detail": res})
                print(f"FAIL {row:<20} {label:<10} rc={res.get('returncode')} {res.get('stderr', '')[:160]}", flush=True)
            else:
                print(
                    f"OK   {row:<20} {label:<10} ck={res['checksum']} "
                    f"med={res['median_ms']:.3f}ms min={res['min_ms']:.3f}ms rss={res['rss_mib']:.2f}MiB",
                    flush=True,
                )

    for row in selected:
        cks = {
            lbl: results["rows"][row][lbl]["checksum"]
            for lbl in run_order
            if results["rows"][row][lbl].get("ok")
        }
        if len(set(cks.values())) != 1 or len(cks) != len(run_order):
            results["checksum_mismatches"].append({"row": row, "checksums": cks})

    out_path = os.path.join(args.scratch_dir, "results.json")
    with open(out_path, "w", encoding="utf-8") as f:
        json.dump(results, f, indent=2)

    print(
        "\n| Workload | zray fast (ms) | zray safe (ms) | Blood (ms) | Zig (ms) | Rust (ms) | "
        "vs Blood | vs Zig | vs Rust | fast RSS | Blood RSS | RSS/B | Checksum |"
    )
    print("| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | :--- |")
    for row in selected:
        rmap = results["rows"][row]
        rf = rmap.get("zray_fast")
        rs = rmap.get("zray_safe")
        rb = rmap.get("blood")
        rz = rmap.get("zig")
        rr = rmap.get("rust")
        ok_cks = [rmap[lbl]["checksum"] for lbl in run_order if rmap[lbl].get("ok")]
        ck_set = set(ok_cks)
        if len(ck_set) == 1 and len(ok_cks) == len(run_order):
            ck_str = str(next(iter(ck_set)))
        else:
            ck_str = f"MISMATCH({sorted(ck_set)})"
        print(
            f"| `{row}` | {fmt_ms(rf)} | {fmt_ms(rs)} | {fmt_ms(rb)} | {fmt_ms(rz)} | {fmt_ms(rr)} | "
            f"{fmt_ratio(rf, rb)} | {fmt_ratio(rf, rz)} | {fmt_ratio(rf, rr)} | "
            f"{fmt_rss(rf)} | {fmt_rss(rb)} | {fmt_rss_ratio(rf, rb)} | {ck_str} |"
        )

    rss_over, lat_over = summarize_outliers(results, selected)
    print(
        f"\nfailures={len(results['failures'])} "
        f"checksum_mismatches={len(results['checksum_mismatches'])} "
        f"rss_over_1.50x={len(rss_over)} [{', '.join(rss_over)}] "
        f"lat_over_1.06x={len(lat_over)} [{', '.join(lat_over)}] "
        f"results={out_path}"
    )

    if args.assert_target:
        failed_gates = []
        if results["checksum_mismatches"]:
            failed_gates.append("checksum mismatch detected")
        for row in selected:
            rmap = results["rows"][row]
            rf = rmap.get("zray_fast")
            if not (rf and rf.get("ok")):
                failed_gates.append(f"{row}: zray_fast failed or missing")
                continue
            for opp in ("blood", "zig", "rust"):
                ro = rmap.get(opp)
                if not ro:
                    continue
                if not ro.get("ok"):
                    failed_gates.append(f"{row}: {opp} failed")
                    continue
                lat_r = rf["median_ms"] / max(ro["median_ms"], 1e-6)
                if lat_r > 1.06:
                    failed_gates.append(f"{row}: zray_fast/{opp}={lat_r:.2f}x (gate <= 1.06x)")
            rb = rmap.get("blood")
            if rb and rb.get("ok"):
                rss_r = rf["rss_mib"] / max(rb["rss_mib"], 0.1)
                if rss_r > 1.50:
                    failed_gates.append(f"{row}: zray_fast/blood RSS={rss_r:.2f}x (gate <= 1.50x)")
        if failed_gates:
            print("TARGET GATE FAILED:", file=sys.stderr)
            for item in failed_gates:
                print(f"  - {item}", file=sys.stderr)
            return 1

    if results["failures"] or results["checksum_mismatches"]:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
