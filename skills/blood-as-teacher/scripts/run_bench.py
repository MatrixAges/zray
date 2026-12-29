#!/usr/bin/env python3
"""Isolated Blood vs zray non-SIMD hardware/layout benchmark runner."""

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import time

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
SKILL_DIR = os.path.dirname(SCRIPT_DIR)
REPO_ROOT = os.path.abspath(os.path.join(SKILL_DIR, "..", ".."))
DEFAULT_SCRATCH = os.path.join(REPO_ROOT, "tmp", "blood-as-teacher-lab")
DEFAULT_ZXC = os.path.join(REPO_ROOT, "packages", "cli", "zig-out", "bin", "zxc")
DEFAULT_BLOOD = os.path.expanduser("~/.local/blood/blood")

ALL_ROWS = [
    "vec_sum_i64",
    "vec_index_write",
    "vec_push_pop",
    "vec_push",
    "bytes_push",
    "str_push",
    "u64_to_str",
    "vec_sort_u64",
    "vec_sort_str",
    "heapsort",
    "particles",
    "nbody",
    "hashmap",
    "map_u64_lookup",
    "map_insert_u64",
    "map_str_insert",
    "map_count_words",
    "nested_map_vec_mut",
    "ast_enum_fold",
    "closure_hof_chain",
    "fails_propagate",
    "diff_10k",
    "bitset_and",
    "arena_alloc_20k",
    "str_join",
    "alloc_churn_mixed",
    "forest_lru_64x64",
    "bytes_eq",
    "str_split_lines",
    "str_to_u64",
    "hex_encode",
    "hex_decode",
    "json_parse",
    "blake3_16mb",
    "sha256_16mb",
    "interner_100k",
    "service_dispatch",
    "bytes_find_any",
    "utf8_validate_16mb",
    "f64_parse_and_fmt",
    "wire_varint_codec",
    "gh_archive_online_scan",
]

GOLDEN_SUMS = {
    "vec_sum_i64": 4345562413545316847,
    "vec_index_write": 585,
    "vec_push_pop": 7999998000000,
    "vec_push": 511,
    "bytes_push": 4000128,
    "str_push": 203624,
    "u64_to_str": 8048202122250759841,
    "vec_sort_u64": 16704508262310475366,
    "vec_sort_str": 7950942634379697200,
    "heapsort": 12501212581290341983,
    "particles": 3184925146738312960,
    "nbody": 7590811516298630182,
    "hashmap": 14051425449198887717,
    "map_u64_lookup": 13369913820321557215,
    "map_insert_u64": 4199424,
    "map_count_words": 8069,
    "nested_map_vec_mut": 11007074721065753643,
    "ast_enum_fold": 8146892985291328775,
    "closure_hof_chain": 512388086628231246,
    "fails_propagate": 6118373315698586992,
    "diff_10k": 8842405553188482456,
    "bitset_and": 2502005,
    "arena_alloc_20k": 4157623800711223101,
    "str_join": 1578049624353074157,
    "alloc_churn_mixed": 9191024116632253036,
    "bytes_eq": 9223373140015448499,
    "str_split_lines": 9352197010912807835,
    "str_to_u64": 2382595327351457276,
    "hex_encode": 6391549689468165448,
    "hex_decode": 269523081,
    "json_parse": 6145850015119858939,
    "blake3_16mb": 5492782376953613958,
    "sha256_16mb": 43103942432057300,
    "interner_100k": 335537939388404528,
    "service_dispatch": 1238993384745835304,
    "bytes_find_any": 2665056380124614941,
    "utf8_validate_16mb": 590477235768142688,
    "f64_parse_and_fmt": 12830139582734319371,
    "wire_varint_codec": 4667030636082247010,
    "gh_archive_online_scan": 7598850805868259483,
}

ROW_FILES = {
    "vec_sum_i64": "rows/vec_sum.zx",
    "vec_index_write": "rows/vec_index_write.zx",
    "vec_push_pop": "rows/vec_push_pop.zx",
    "vec_push": "rows/vec_push.zx",
    "bytes_push": "rows/bytes_push.zx",
    "str_push": "rows/str_push.zx",
    "u64_to_str": "rows/u64_to_str.zx",
    "vec_sort_u64": "rows/vec_sort_u64.zx",
    "vec_sort_str": "rows/vec_sort_str.zx",
    "heapsort": "rows/heapsort.zx",
    "particles": "rows/particles.zx",
    "nbody": "rows/nbody.zx",
    "hashmap": "rows/hashmap.zx",
    "map_u64_lookup": "rows/map_u64_lookup.zx",
    "map_insert_u64": "rows/map_insert_u64.zx",
    "map_str_insert": "rows/map_str_insert.zx",
    "map_count_words": "rows/map_count_words.zx",
    "nested_map_vec_mut": "rows/nested_map_vec_mut.zx",
    "ast_enum_fold": "rows/ast_enum_fold.zx",
    "closure_hof_chain": "rows/closure_hof_chain.zx",
    "fails_propagate": "rows/fails_step.zx",
    "diff_10k": "rows/diff_10k.zx",
    "bitset_and": "rows/bitset_and.zx",
    "arena_alloc_20k": "rows/arena_alloc_20k.zx",
    "str_join": "rows/str_join.zx",
    "alloc_churn_mixed": "rows/alloc_churn_mixed.zx",
    "forest_lru_64x64": "rows/forest_lru.zx",
    "bytes_eq": "rows/bytes_eq.zx",
    "str_split_lines": "rows/str_split_lines.zx",
    "str_to_u64": "rows/str_to_u64.zx",
    "hex_encode": "rows/hex_encode.zx",
    "hex_decode": "rows/hex_decode.zx",
    "json_parse": "rows/json_parse.zx",
    "blake3_16mb": "rows/blake3_16mb.zx",
    "sha256_16mb": "rows/sha256_16mb.zx",
    "interner_100k": "rows/interner_100k.zx",
    "service_dispatch": "rows/scorer_loop.zx",
    "bytes_find_any": "rows/bytes_find_any.zx",
    "utf8_validate_16mb": "rows/utf8_validate_16mb.zx",
    "f64_parse_and_fmt": "rows/f64_parse_and_fmt.zx",
    "wire_varint_codec": "rows/wire_varint_codec.zx",
    "gh_archive_online_scan": "rows/gh_archive_online_scan.zx",
}

BT_BENCHMARK_MAP = {
    "BT-12": {
        "rows": ["vec_sum_i64", "vec_index_write", "heapsort", "particles", "nbody", "hashmap", "bitset_and", "str_to_u64", "wire_varint_codec"],
        "desc": "静态边界/溢出证明消除检查（AR-16 + BT-12）",
        "max_ratio_vs_blood": 1.06,
        "max_rss_ratio": 1.50,
    },
    "BT-13": {
        "rows": ["forest_lru_64x64"],
        "desc": "64x64 稀疏基数森林 + 数组索引 O(1) 双向链表有界 LRU",
        "max_ratio_vs_blood": 1.06,
        "max_rss_ratio": 1.50,
    },
    "BT-14": {
        "rows": ["u64_to_str", "str_push", "str_join", "vec_sort_str", "map_str_insert", "nested_map_vec_mut", "f64_parse_and_fmt"],
        "desc": "24 字节内联短字符串 SSO (<=23B) + 高字节 niche + 整数转串免 concat 快路径",
        "max_ratio_vs_blood": 1.06,
        "max_rss_ratio": 1.50,
    },
    "BT-15": {
        "rows": ["ast_enum_fold", "fails_propagate", "diff_10k", "json_parse", "f64_parse_and_fmt"],
        "desc": "CAP_LIMIT niche 压缩 + 枚举/联合体紧凑打包 + <=16B 小值寄存器 ABI + 死 Allocator 裁剪",
        "max_ratio_vs_blood": 1.06,
        "max_rss_ratio": 1.50,
    },
    "BT-16": {
        "rows": [
            "vec_push_pop",
            "vec_push",
            "bytes_push",
            "vec_sort_u64",
            "forest_lru_64x64",
            "map_u64_lookup",
            "map_str_insert",
            "map_count_words",
        ],
        "desc": "O(1) Map.delete / & mask / <=16 小表快路径 / 64B 对齐 / 内联 len<cap push / 整数 MSD 基数排序",
        "max_ratio_vs_blood": 1.06,
        "max_rss_ratio": 1.50,
    },
    "BT-17": {
        "rows": [
            "alloc_churn_mixed",
            "str_join",
            "str_push",
            "bytes_push",
            "map_insert_u64",
            "u64_to_str",
            "diff_10k",
            "nested_map_vec_mut",
            "interner_100k",
            "json_parse",
            "hex_decode",
            "hex_encode",
            "wire_varint_codec",
        ],
        "desc": "循环 scratch rewind + 分级线程本地小块 Slab (32B/64B 16KiB slab + <=4KiB 空闲链表)",
        "max_ratio_vs_blood": 1.06,
        "max_rss_ratio": 1.50,
    },
    "BT-18": {
        "rows": list(ALL_ROWS),
        "desc": "全量 41 项非 SIMD + 原生基准回归基线",
        "max_ratio_vs_blood": 1.06,
        "max_rss_ratio": 1.50,
    },
    "BT-19": {
        "rows": ["particles", "nbody", "arena_alloc_20k", "forest_lru_64x64", "ast_enum_fold"],
        "desc": "自动列式 SoA 布局 + 通用扁平索引池 / 有界 LRU",
        "max_ratio_vs_blood": 1.06,
        "max_rss_ratio": 1.50,
    },
    "BT-20": {
        "rows": ["closure_hof_chain"],
        "desc": "高阶链式融合（filter.map.reduce 单遍流式降级，免中间数组堆分配）",
        "max_ratio_vs_blood": 1.06,
        "max_rss_ratio": 1.50,
    },
    "BT-21": {
        "rows": ["nested_map_vec_mut", "map_count_words", "interner_100k"],
        "desc": "Map 槽位原地更新与单次哈希 upsert/modify/withCapacity 降级（消解 copy(existing) + 二次哈希）",
        "max_ratio_vs_blood": 1.06,
        "max_rss_ratio": 1.50,
    },
    "BT-22": {
        "rows": ["utf8_validate_16mb", "hex_decode", "str_to_u64"],
        "desc": "纯叶子 SIMD/标量辅助函数自动内联 + 循环不变 SIMD 查表常量提升 + 死栈帧消除",
        "max_ratio_vs_blood": 1.06,
        "max_rss_ratio": 1.50,
    },
    "BT-23": {
        "rows": ["sha256_16mb", "blake3_16mb"],
        "desc": "硬件密码块指令原语 (ARMv8 SHA256/SHA-NI) + 多块并行 SIMD BLAKE3",
        "max_ratio_vs_blood": 1.06,
        "max_rss_ratio": 1.50,
    },
    "BT-30": {
        "rows": [
            "gh_archive_online_scan",
            "map_u64_lookup",
            "map_insert_u64",
            "map_str_insert",
            "map_count_words",
            "nested_map_vec_mut",
            "interner_100k",
            "forest_lru_64x64",
        ],
        "desc": "单块 64B 列式 Map/Set + .values/.keys 零拷贝视图 + .filter().value.length 零分配无分支 SIMD 计数 (CM-1..4)",
        "max_ratio_vs_blood": 1.06,
        "max_rss_ratio": 1.50,
    },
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


def build_all(scratch: str, zxc: str, blood: str) -> dict[str, str]:
    bin_dir = os.path.join(scratch, "bin")
    blood_src = os.path.join(scratch, "blood_src")
    zray_src = os.path.join(scratch, "zray_src")
    os.makedirs(bin_dir, exist_ok=True)

    shutil.rmtree(blood_src, ignore_errors=True)
    shutil.copytree(os.path.join(SKILL_DIR, "blood_bench"), blood_src)
    blood_bin = os.path.join(bin_dir, "blood_bench_bin")
    run_cmd([blood, "load", "."], cwd=blood_src)
    run_cmd([blood, "build", "bvr_cmp.main", "-o", blood_bin], cwd=blood_src)

    shutil.rmtree(zray_src, ignore_errors=True)
    shutil.copytree(os.path.join(SKILL_DIR, "zray_bench"), zray_src)
    env = os.environ.copy()
    env["ZXC_RESIDENT_GENERATOR"] = "0"
    run_cmd([zxc, "check", "main.rx", "--project", "pkg.yaml"], cwd=zray_src, env=env)
    zray_fast = os.path.join(bin_dir, "zray_fast")
    zray_safe = os.path.join(bin_dir, "zray_safe")
    run_cmd([zxc, "build", "main.rx", "--project", "pkg.yaml", "--mode", "app", "--optimize", "fast", "--out", zray_fast], cwd=zray_src, env=env)
    run_cmd([zxc, "build", "main.rx", "--project", "pkg.yaml", "--mode", "app", "--optimize", "safe", "--out", zray_safe], cwd=zray_src, env=env)

    return {"blood": blood_bin, "zray_fast": zray_fast, "zray_safe": zray_safe}


def emit_zig_files(scratch: str, zxc: str, rows: list[str]) -> None:
    zray_src = os.path.join(scratch, "zray_src")
    if not os.path.isdir(zray_src):
        shutil.copytree(os.path.join(SKILL_DIR, "zray_bench"), zray_src)
    inspect_dir = os.path.join(scratch, "inspect")
    os.makedirs(inspect_dir, exist_ok=True)
    env = os.environ.copy()
    env["ZXC_RESIDENT_GENERATOR"] = "0"
    for row in rows:
        rel = ROW_FILES.get(row)
        if not rel:
            continue
        out_zig = os.path.join(inspect_dir, f"{row}.zig")
        run_cmd([zxc, rel, "--project", "pkg.yaml", "--warn-loop-copy", "--out", out_zig], cwd=zray_src, env=env)
        print(f"EMIT {row} -> {out_zig}")


def run_one(bin_path: str, row: str) -> dict:
    proc = subprocess.run(["/usr/bin/time", "-l", bin_path, row], capture_output=True, text=True, timeout=600)
    if proc.returncode != 0:
        return {"ok": False, "returncode": proc.returncode, "stdout": proc.stdout, "stderr": proc.stderr}
    m_row = ROW_RE.search(proc.stdout)
    m_rss = RSS_RE.search(proc.stderr)
    if not m_row or not m_rss:
        return {"ok": False, "returncode": proc.returncode, "stdout": proc.stdout, "stderr": proc.stderr, "error": "parse_failed"}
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


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--scratch-dir", default=DEFAULT_SCRATCH)
    ap.add_argument("--zxc", default=DEFAULT_ZXC)
    ap.add_argument("--blood", default=DEFAULT_BLOOD)
    ap.add_argument("--skip-build", action="store_true")
    ap.add_argument("--only", default="")
    ap.add_argument("--group", default="")
    ap.add_argument("--emit-zig", default="")
    ap.add_argument("--assert-target", action="store_true")
    args = ap.parse_args()

    if args.emit_zig:
        emit_rows = [r.strip() for r in args.emit_zig.split(",") if r.strip()]
        emit_zig_files(args.scratch_dir, args.zxc, emit_rows)
        if not args.only and not args.group:
            return 0

    if args.skip_build:
        bin_dir = os.path.join(args.scratch_dir, "bin")
        bins = {
            "blood": os.path.join(bin_dir, "blood_bench_bin"),
            "zray_fast": os.path.join(bin_dir, "zray_fast"),
            "zray_safe": os.path.join(bin_dir, "zray_safe"),
        }
    else:
        bins = build_all(args.scratch_dir, args.zxc, args.blood)

    if args.group:
        if args.group not in BT_BENCHMARK_MAP:
            print(f"Unknown group {args.group}. Available: {sorted(BT_BENCHMARK_MAP)}", file=sys.stderr)
            return 2
        selected = BT_BENCHMARK_MAP[args.group]["rows"]
    elif args.only:
        selected = [r.strip() for r in args.only.split(",") if r.strip()]
    else:
        selected = list(ALL_ROWS)

    time.sleep(2.0)

    results = {"rows": {}, "failures": [], "checksum_mismatches": [], "golden_mismatches": []}
    for row in selected:
        results["rows"][row] = {}
        for label in ("blood", "zray_fast", "zray_safe"):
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
        cks = {lbl: results["rows"][row][lbl]["checksum"] for lbl in ("blood", "zray_fast", "zray_safe") if results["rows"][row][lbl].get("ok")}
        if len(set(cks.values())) != 1 or len(cks) != 3:
            results["checksum_mismatches"].append({"row": row, "checksums": cks})
        if row in GOLDEN_SUMS:
            for lbl, ck in cks.items():
                if ck != GOLDEN_SUMS[row]:
                    results["golden_mismatches"].append({"row": row, "bin": lbl, "got": ck, "expected": GOLDEN_SUMS[row]})

    out_path = os.path.join(args.scratch_dir, "results.json")
    with open(out_path, "w", encoding="utf-8") as f:
        json.dump(results, f, indent=2)

    print("\n| Workload | Blood (ms) | zray fast (ms) | fast/Blood | zray safe (ms) | Blood RSS (MiB) | fast RSS (MiB) | safe RSS (MiB) | Checksum |")
    print("| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | :--- |")
    for row in selected:
        rb = results["rows"][row]["blood"]
        rf = results["rows"][row]["zray_fast"]
        rs = results["rows"][row]["zray_safe"]
        b_ms = f"{rb['median_ms']:.3f}" if rb.get("ok") else "FAIL"
        f_ms = f"{rf['median_ms']:.3f}" if rf.get("ok") else "FAIL"
        s_ms = f"{rs['median_ms']:.3f}" if rs.get("ok") else "FAIL"
        ratio = f"{rf['median_ms'] / rb['median_ms']:.2f}x" if (rb.get("ok") and rf.get("ok") and rb["median_ms"] > 0) else "-"
        b_rss = f"{rb['rss_mib']:.2f}" if rb.get("ok") else "-"
        f_rss = f"{rf['rss_mib']:.2f}" if rf.get("ok") else "-"
        s_rss = f"{rs['rss_mib']:.2f}" if rs.get("ok") else "-"
        ck_set = {x.get("checksum") for x in (rb, rf, rs) if x.get("ok")}
        ck_str = str(next(iter(ck_set))) if len(ck_set) == 1 and len([x for x in (rb, rf, rs) if x.get("ok")]) == 3 else f"MISMATCH({ck_set})"
        print(f"| `{row}` | {b_ms} | {f_ms} | {ratio} | {s_ms} | {b_rss} | {f_rss} | {s_rss} | {ck_str} |")

    print(f"\nfailures={len(results['failures'])} checksum_mismatches={len(results['checksum_mismatches'])} golden_mismatches={len(results['golden_mismatches'])}")

    if args.assert_target:
        max_lat = BT_BENCHMARK_MAP[args.group]["max_ratio_vs_blood"] if args.group else 1.06
        max_rss = BT_BENCHMARK_MAP[args.group]["max_rss_ratio"] if args.group else 1.50
        failed_gates = []
        for row in selected:
            rb = results["rows"][row]["blood"]
            rf = results["rows"][row]["zray_fast"]
            if not (rb.get("ok") and rf.get("ok")):
                failed_gates.append(f"{row}: failed run")
                continue
            lat_r = rf["median_ms"] / max(rb["median_ms"], 1e-6)
            rss_r = rf["rss_mib"] / max(rb["rss_mib"], 0.1)
            if lat_r > max_lat or rss_r > max_rss:
                failed_gates.append(f"{row}: lat={lat_r:.2f}x (gate <= {max_lat:.2f}x), rss={rss_r:.2f}x (gate <= {max_rss:.2f}x)")
        if failed_gates:
            print("TARGET GATE FAILED:", file=sys.stderr)
            for item in failed_gates:
                print(f"  - {item}", file=sys.stderr)
            return 1

    if results["failures"] or results["checksum_mismatches"] or results["golden_mismatches"]:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
