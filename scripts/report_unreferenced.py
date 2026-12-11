#!/usr/bin/env python3
"""
Cross-manifest unreferenced file & export analyzer for the zray workspace.

Merges JSON reports produced by `zxc-bootstrap` with `ZXC_REPORT_UNREFERENCED=<path>`
across all bootstrap manifests (`main`, `execution`, `io`, `host`, etc.) and emits
canonical compiler-style warnings for files not reachable from any entry and
exports not referenced in any reachable module.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_COMPILER_CACHE_O = ROOT / "packages" / "compiler" / ".zig-cache" / "o"
DEFAULT_CLI_CACHE_O = ROOT / "packages" / "cli" / ".zig-cache" / "o"
DEFAULT_PKGS_CACHE_O = ROOT / "packages" / "pkgs" / ".zig-cache" / "o"
DEFAULT_MANIFESTS = ("main", "execution", "io", "host")

SHARED_PACKAGE_PREFIXES = ("core/", "genz/", "memory/", "genz_rows/")


def _remap_package_path(path: str, scope: str) -> str:
    if scope == "compiler" or not path:
        return path
    if path.startswith("compiler_rules/inputs/"):
        return "inputs/" + path[len("compiler_rules/inputs/") :]
    if path.startswith("compiler_rules/source_abi/"):
        return "backends/zig/source_abi/" + path[len("compiler_rules/source_abi/") :]
    if path.startswith("compiler_rules/"):
        return "zx/modules/" + path[len("compiler_rules/") :]
    if path.startswith("compiler_path/"):
        return "zx/modules/path/" + path[len("compiler_path/") :]
    if path.startswith("lint_rules/"):
        return "lint/" + path[len("lint_rules/") :]
    if path.startswith("package_rules/"):
        return "pkgs/" + path[len("package_rules/") :]
    if path.startswith(SHARED_PACKAGE_PREFIXES):
        return path
    return f"{scope}/{path}"


def normalize_payload(data: dict, scope: str = "compiler") -> dict:
    """Normalize package-copied source paths into canonical workspace paths before merging."""
    if scope == "compiler":
        return data
    return {
        "all_files": [_remap_package_path(p, scope) for p in data.get("all_files", ())],
        "reachable_files": [_remap_package_path(p, scope) for p in data.get("reachable_files", ())],
        "entry_files": [_remap_package_path(p, scope) for p in data.get("entry_files", ())],
        "wildcards": [_remap_package_path(p, scope) for p in data.get("wildcards", ())],
        "referenced": [
            {
                "path": _remap_package_path(pair.get("path", ""), scope),
                "name": pair.get("name", ""),
            }
            for pair in data.get("referenced", ())
        ],
        "exports": [
            {
                **decl,
                "path": _remap_package_path(decl.get("path", ""), scope),
            }
            for decl in data.get("exports", ())
        ],
    }


def find_latest_package_manifest(
    cache_o_dir: Path,
    required_dirs: tuple[str, ...],
    forbidden_dirs: tuple[str, ...] = (),
) -> Path | None:
    """Find newest manifest.json in a Zig WriteFiles cache directory matching expected subdirs."""
    if not cache_o_dir.is_dir():
        return None
    best: tuple[float, Path] | None = None
    with os.scandir(cache_o_dir) as entries:
        for entry in entries:
            if not entry.is_dir(follow_symlinks=False):
                continue
            base = Path(entry.path)
            manifest = base / "manifest.json"
            if not manifest.is_file():
                continue
            if not all((base / d).is_dir() for d in required_dirs):
                continue
            if any((base / d).is_dir() for d in forbidden_dirs):
                continue
            try:
                mtime = manifest.stat().st_mtime
            except OSError:
                continue
            if best is None or mtime > best[0]:
                best = (mtime, manifest)
    return best[1] if best is not None else None


def find_latest_manifests(cache_o_dir: Path, names: tuple[str, ...] = DEFAULT_MANIFESTS) -> dict[str, Path]:
    """Find the newest manifest/<name>.json inside depth-1 cache_o_dir subdirectories."""
    if not cache_o_dir.is_dir():
        return {}
    found: dict[str, tuple[float, Path]] = {}
    with os.scandir(cache_o_dir) as entries:
        for entry in entries:
            if not entry.is_dir(follow_symlinks=False):
                continue
            manifests_dir = Path(entry.path) / "manifests"
            if not manifests_dir.is_dir():
                continue
            for name in names:
                candidate = manifests_dir / f"{name}.json"
                try:
                    st = candidate.stat()
                except OSError:
                    continue
                prev = found.get(name)
                if prev is None or st.st_mtime > prev[0]:
                    found[name] = (st.st_mtime, candidate)
    return {k: v[1] for k, v in found.items()}


def merge_reports(payloads: list[dict]) -> dict:
    """Merge JSON unreferenced payloads across manifests via cross-manifest union."""
    all_files: set[str] = set()
    reachable_files: set[str] = set()
    entry_files: set[str] = set()
    wildcards: set[str] = set()
    referenced: set[tuple[str, str]] = set()
    exports_map: dict[tuple[str, str, int, int], dict] = {}

    for data in payloads:
        all_files.update(data.get("all_files", ()))
        reachable_files.update(data.get("reachable_files", ()))
        entry_files.update(data.get("entry_files", ()))
        wildcards.update(data.get("wildcards", ()))
        for pair in data.get("referenced", ()):
            p = pair.get("path", "")
            n = pair.get("name", "")
            if p and n:
                referenced.add((p, n))
        for decl in data.get("exports", ()):
            path = decl.get("path", "")
            name = decl.get("name", "")
            line = int(decl.get("line", 1))
            col = int(decl.get("col", 1))
            key = (path, name, line, col)
            existing = exports_map.get(key)
            if existing is None:
                exports_map[key] = {
                    "path": path,
                    "kind": decl.get("kind", "constant"),
                    "name": name,
                    "line": line,
                    "col": col,
                    "self_used": bool(decl.get("self_used", False)),
                }
            elif decl.get("self_used", False):
                existing["self_used"] = True

    unreferenced_files = sorted(
        p for p in all_files if not p.endswith(".d.zx") and p not in reachable_files
    )

    unreferenced_exports = []
    for key in sorted(exports_map):
        decl = exports_map[key]
        path = decl["path"]
        if path in entry_files or path in wildcards or decl["self_used"]:
            continue
        if (path, decl["name"]) in referenced:
            continue
        unreferenced_exports.append(decl)

    return {
        "manifests": len(payloads),
        "all_files_count": len(all_files),
        "reachable_files_count": len(reachable_files),
        "exports_count": len(exports_map),
        "unreferenced_files": unreferenced_files,
        "unreferenced_exports": unreferenced_exports,
    }


def format_findings(merged: dict) -> list[str]:
    lines: list[str] = []
    for path in merged["unreferenced_files"]:
        lines.append(f"{path}:1:1: warning[unreferenced-file]: module is not reachable from any entry")
    for decl in merged["unreferenced_exports"]:
        lines.append(
            f"{decl['path']}:{decl['line']}:{decl['col']}: "
            f"warning[unreferenced-export]: exported {decl['kind']} '{decl['name']}' is not referenced"
        )
    return lines


def collect_via_generator(
    bin_path: Path,
    manifests: dict[str, Path],
    extra_manifests: list[tuple[str, Path, Path]],
    timeout: float = 120.0,
) -> list[dict]:
    payloads: list[dict] = []
    tmp_root = Path(tempfile.mkdtemp(prefix="zxc-unref-", dir=str(ROOT / ".zig-cache" / "verification-tmp") if (ROOT / ".zig-cache" / "verification-tmp").is_dir() else None))
    try:
        env = os.environ.copy()
        env["ZXC_RESIDENT_GENERATOR"] = "0"
        runs: list[tuple[str, str, Path, Path, list[str]]] = []
        compiler_cwd = ROOT / "packages" / "compiler"
        for name, manifest_path in sorted(manifests.items()):
            extra = ["--partitions", "4"] if name in ("main", "execution") else []
            runs.append((name, "compiler", manifest_path, compiler_cwd, extra))
        for idx, (scope, manifest_path, cwd) in enumerate(extra_manifests):
            runs.append((f"{scope}_{idx}", scope, manifest_path, cwd, []))

        for name, scope, manifest_path, cwd, extra in runs:
            report_path = tmp_root / f"{name}.json"
            out_dir = tmp_root / f"{name}_out"
            cache_dir = tmp_root / f"{name}_cache"
            out_dir.mkdir(parents=True, exist_ok=True)
            cache_dir.mkdir(parents=True, exist_ok=True)
            run_env = env.copy()
            run_env["ZXC_REPORT_UNREFERENCED"] = str(report_path)
            cmd = [
                sys.executable,
                str(ROOT / "scripts" / "run_bounded.py"),
                "--timeout",
                str(timeout),
                "--cwd",
                str(cwd),
                "--",
                str(bin_path),
                "--manifest",
                str(manifest_path),
                str(out_dir),
                str(cache_dir),
                *extra,
            ]
            res = subprocess.run(cmd, cwd=str(ROOT), env=run_env, text=True, capture_output=True, check=False)
            if res.returncode != 0:
                raise RuntimeError(
                    f"generator failed on manifest {manifest_path} (exit {res.returncode}):\n{res.stdout}\n{res.stderr}"
                )
            if not report_path.is_file():
                raise RuntimeError(f"missing ZXC_REPORT_UNREFERENCED output for {manifest_path}")
            payload = json.loads(report_path.read_text(encoding="utf-8"))
            payloads.append(normalize_payload(payload, scope))
    finally:
        shutil.rmtree(tmp_root, ignore_errors=True)
    return payloads


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Report unreferenced files and exports across compiler module graphs.")
    ap.add_argument("--bin", default="", help="Path to zxc-bootstrap binary for running workspace manifests.")
    ap.add_argument("--reports", nargs="*", default=[], help="Pre-generated JSON report files to merge.")
    ap.add_argument("--json", action="store_true", help="Print merged report as JSON.")
    ap.add_argument("--out-json", default="", help="Write merged JSON report to path.")
    ap.add_argument("--fail-on-findings", action="store_true", help="Exit 1 when any unreferenced file or export exists.")
    ap.add_argument("--no-workspace-packages", action="store_true", help="Only scan compiler bootstrap manifests.")
    ap.add_argument("--timeout", type=float, default=120.0, help="Per-manifest timeout seconds.")
    args = ap.parse_args(argv)

    payloads: list[dict] = []
    if args.reports:
        for raw in args.reports:
            payloads.append(json.loads(Path(raw).read_text(encoding="utf-8")))
    elif args.bin:
        bin_path = Path(args.bin)
        if not bin_path.is_absolute():
            bin_path = (ROOT / bin_path).resolve()
        if not bin_path.is_file():
            sys.stderr.write(f"[report_unreferenced] ERROR: generator not found: {bin_path}\n")
            return 2
        manifests = find_latest_manifests(DEFAULT_COMPILER_CACHE_O)
        if not manifests:
            sys.stderr.write(f"[report_unreferenced] ERROR: no manifests found under {DEFAULT_COMPILER_CACHE_O}\n")
            return 2
        extra_manifests: list[tuple[str, Path, Path]] = []
        if not args.no_workspace_packages:
            cli_manifest = find_latest_package_manifest(DEFAULT_CLI_CACHE_O, ("arguments", "compiler_path"))
            if cli_manifest is not None:
                extra_manifests.append(("cli", cli_manifest, cli_manifest.parent))
            pkgs_manifest = find_latest_package_manifest(
                DEFAULT_PKGS_CACHE_O, ("version", "lock"), forbidden_dirs=("arguments",)
            )
            if pkgs_manifest is not None:
                extra_manifests.append(("pkgs", pkgs_manifest, pkgs_manifest.parent))
        payloads = collect_via_generator(bin_path, manifests, extra_manifests, timeout=args.timeout)
    else:
        sys.stderr.write("[report_unreferenced] ERROR: specify either --bin or --reports\n")
        return 2

    merged = merge_reports(payloads)
    if args.out_json:
        out_path = Path(args.out_json)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        out_path.write_text(json.dumps(merged, indent=2), encoding="utf-8")

    if args.json:
        print(json.dumps(merged, indent=2))
    else:
        for line in format_findings(merged):
            print(line)
        print(
            f"UNREFERENCED_SUMMARY: manifests={merged['manifests']} "
            f"files={len(merged['unreferenced_files'])} "
            f"exports={len(merged['unreferenced_exports'])} "
            f"reachable={merged['reachable_files_count']}/{merged['all_files_count']}"
        )

    if args.fail_on_findings and (merged["unreferenced_files"] or merged["unreferenced_exports"]):
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
