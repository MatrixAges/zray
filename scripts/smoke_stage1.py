#!/usr/bin/env python3
"""Run a bounded single-manifest smoke test on a built stage1 zxc-bootstrap binary."""

from __future__ import annotations

import argparse
import os
import re
import resource
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_BIN = ROOT / "packages" / "compiler" / "zig-out" / "bin" / "zxc-bootstrap"
DEFAULT_CACHE_O = ROOT / "packages" / "compiler" / ".zig-cache" / "o"
DEFAULT_WAVES_DIR = ROOT / "docs" / "自举执行计划" / "waves"
_WAVE_FILE_RE = re.compile(r"^wave-(\d+)\.md$")
_RSS_MB = r"([0-9]+(?:\.[0-9]+)?(?:\s*/\s*[0-9]+(?:\.[0-9]+)?)*)\s*(?:MB|MiB)\b"
_MAX_RSS_RE = re.compile(r"\bmax_rss(?:\s*[=:]\s*|\s+)" + _RSS_MB)
_SMOKE_CLAUSE_RE = re.compile(r"\bsmoke_stage1(?:\.py)?\b(?:\([^)\n]*\))?[^;；(（\n|]*")
_SMOKE_RSS_FALLBACK_RE = re.compile(r"(?<![+\-\d.])" + _RSS_MB)
_RSS_COMPARISON_RE = re.compile(r"\d(?:\s*Mi?B)?\s*(?:->|–)\s*[\d.]+\s*Mi?B\b")
_SMOKE_WITH_BIN_RE = re.compile(r"(\d+s\s*/\s*[\d.]+\s*Mi?B)\s*/\s*[\d.]+\s*Mi?B\b")

PROFILE_CHOICES = (
    "auto",
    "release-small-mono",
    "release-fast-mono",
    "release-small-part",
    "release-fast-part",
    "default",
)
_FAST_BINARY_MIN_MB = 18.5
_SMALL_BINARY_MIN_MB = 10.0
_MAX_PLAUSIBLE_BIN_MB = 80.0
_BOOTSTRAP_SUBJECT_RE = re.compile(
    r"\b(?:w\d+-)?(?:stage[123]|stage1_bin|zxc-bootstrap|smoke_stage1(?:\.py)?)\b|三阶段|Bootstrap",
    re.IGNORECASE,
)
_NON_BOOTSTRAP_NOISE_PATTERNS = (
    re.compile(r"\b(?:default\s+)?root\s+\S*zxc(?!-bootstrap)\b[^;\n|]*", re.IGNORECASE),
    re.compile(r"\bzxc_fast\s*=[^;\n|]*", re.IGNORECASE),
    re.compile(r"\bzig\s+build\s+test[^\n;|]*", re.IGNORECASE),
    re.compile(r"\bcrypto_blake3_core\b[^;\n|]*", re.IGNORECASE),
    re.compile(r"\btests/Release(?:Fast|Small)\b", re.IGNORECASE),
    re.compile(r"Release(?:Fast|Small)\s*主程序"),
    re.compile(r"\bStage0\s+Used:[^;\n]*?(?=->|\n|$)", re.IGNORECASE),
    re.compile(r"\bstage0\s*=\s*\S+", re.IGNORECASE),
)
_OPT_FAST_RE = re.compile(r"-Doptimize\s*=\s*ReleaseFast\b|\bReleaseFast\b")
_OPT_SMALL_RE = re.compile(r"-Doptimize\s*=\s*ReleaseSmall\b|\bReleaseSmall\b")
_PART_RE = re.compile(
    r"-Dgenerated-partitions\s*=\s*[1-9]\d*\b|\b4-partition\b|\bdefault\s+4\s+partitions\b|[4四]分区"
)
_MONO_RE = re.compile(
    r"-Dgenerated-partitions\s*=\s*0\b|\bmonolithic\b|\bsingle-partition\b|单分区",
    re.IGNORECASE,
)
_STAGE_BIN_PATTERNS = (
    re.compile(
        r"\bstage1_bin\s*=\s*(?:[\d,]+\s*B\s*[(\（]\s*(?P<mib>[0-9]+(?:\.[0-9]+)?)\s*Mi?B|(?P<mib2>[0-9]+(?:\.[0-9]+)?)\s*Mi?B|(?P<bytes>[\d,]+)\s*B\b)",
        re.IGNORECASE,
    ),
    re.compile(
        r"\b(?:w\d+-)?(?:stage1|stage2|stage3)\b(?:\s*==\s*(?:w\d+-)?stage[123])*"
        r"\s*(?:[=:]\s*)?(?:bit-exact\s*|逐字节一致\s*)?(?:[(\（]\s*)?"
        r"(?:[\d,]+\s*B\s*(?:/|[(\（])\s*(?P<mib>[0-9]+(?:\.[0-9]+)?)\s*Mi?B"
        r"|(?P<mib2>[0-9]+(?:\.[0-9]+)?)\s*Mi?B"
        r"|(?P<bytes>[\d,]+)\s*B\b)",
        re.IGNORECASE,
    ),
    re.compile(r"\bbin\s*=\s*(?P<mib>[0-9]+(?:\.[0-9]+)?)\s*Mi?B\b", re.IGNORECASE),
    re.compile(
        r"(?P<mib>[0-9]+(?:\.[0-9]+)?)\s*Mi?B\s+(?:\d+x\s+(?:idle\s+)?)?smoke_stage1\b",
        re.IGNORECASE,
    ),
)


def find_latest_main_manifest(cache_o_dir: Path) -> Path | None:
    """Return the newest depth-1 */manifests/main.pkg.yaml inside cache_o_dir without recursive walking."""
    if not cache_o_dir.is_dir():
        return None
    candidates = []
    with os.scandir(cache_o_dir) as entries:
        for entry in entries:
            if not entry.is_dir(follow_symlinks=False):
                continue
            candidate = Path(entry.path) / "manifests" / "main.pkg.yaml"
            if candidate.is_file():
                candidates.append((candidate.stat().st_mtime_ns, candidate))

    if not candidates:
        return None

    _, newest = max(candidates)
    if len(candidates) > 1:
        print(
            f"[smoke_stage1] WARNING: {len(candidates)} cached manifests, selected {newest} "
            "by mtime then path. Use --manifest to select explicitly.",
            file=sys.stderr,
        )
    return newest


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Run a bounded 30s single-manifest main.pkg.yaml smoke test against stage1 zxc-bootstrap."
    )
    parser.add_argument(
        "--bin",
        default=str(DEFAULT_BIN),
        help="Path to stage1 zxc-bootstrap binary (default: packages/compiler/zig-out/bin/zxc-bootstrap).",
    )
    parser.add_argument(
        "--manifest",
        default="",
        help="Explicit path to rewritten manifests/main.pkg.yaml (default: newest depth-1 packages/compiler/.zig-cache/o/*/manifests/main.pkg.yaml).",
    )
    parser.add_argument(
        "--timeout",
        type=float,
        default=30.0,
        help="Hard wall-clock timeout in seconds (default: 30).",
    )
    parser.add_argument(
        "--max-rss-mb",
        type=float,
        default=0.0,
        help="Optional explicit peak RSS ceiling in MB (default: 0 disables fixed ceiling; RSS is checked via historical curve).",
    )
    parser.add_argument(
        "--rss-waves-dir",
        default=str(DEFAULT_WAVES_DIR),
        help="Directory of wave-*.md records used to evaluate the historical RSS curve.",
    )
    parser.add_argument(
        "--skip-rss-curve",
        action="store_true",
        help="Skip historical RSS curve upward-trend check.",
    )
    parser.add_argument(
        "--max-wall-s",
        type=float,
        default=12.0,
        help="Hard wall-clock ceiling in seconds for main.pkg.yaml smoke (default: 12; 0 disables).",
    )
    parser.add_argument(
        "--max-bin-mb",
        type=float,
        default=0.0,
        help="Optional zxc-bootstrap binary size ceiling in MB (default: 0 disables; size is reported informatively).",
    )
    parser.add_argument(
        "--allow-perf-regression",
        action="store_true",
        help="Warn instead of failing when wall, binary size or peak RSS exceeds hard ceilings.",
    )
    parser.add_argument(
        "--skip-ast-check",
        action="store_true",
        help="Skip signature import and Zig syntax checks after generation.",
    )
    parser.add_argument(
        "--profile",
        choices=PROFILE_CHOICES,
        default="auto",
        help="Build profile bucket for same-tier historical RSS curve comparison (default: auto).",
    )
    return parser.parse_args(argv)


def _parse_time_l_rss_mb(stderr_text: str) -> float | None:
    match = re.search(r"(\d+)\s+maximum resident set size", stderr_text)
    if not match:
        match = re.search(r"Maximum resident set size \(kbytes\):\s*(\d+)", stderr_text)
        return int(match.group(1)) / 1024.0 if match else None
    raw = int(match.group(1))
    # macOS `/usr/bin/time -l` reports bytes; Linux reports KiB.
    if sys.platform == "darwin":
        return raw / (1024.0 * 1024.0)
    return raw / 1024.0


def _rss_samples(text: str) -> list[float]:
    explicit = _MAX_RSS_RE.search(text)
    if explicit:
        return [float(value) for value in explicit.group(1).split("/")]

    # A summary may quote just the low before the full set of measurements.
    samples = []
    for clause in _SMOKE_CLAUSE_RE.findall(text):
        if _RSS_COMPARISON_RE.search(clause):
            continue

        # Legacy wall / RSS / binary triples include a non-RSS size.
        clause = _SMOKE_WITH_BIN_RE.sub(r"\1", clause)
        values = [
            float(value)
            for group in _SMOKE_RSS_FALLBACK_RE.findall(clause)
            for value in group.split("/")
        ]
        if len(values) > len(samples):
            samples = values
    return samples


def detect_binary_profile(bin_mb: float, explicit_profile: str = "auto") -> str:
    """Resolve the active build profile bucket from explicit flag or binary size."""
    if explicit_profile != "auto":
        return explicit_profile
    return "release-fast-mono" if bin_mb >= _FAST_BINARY_MIN_MB else "release-small-mono"


def _extract_stage_bin_mb(text: str) -> float | None:
    for pat in _STAGE_BIN_PATTERNS:
        for match in pat.finditer(text):
            gd = match.groupdict()
            mb: float | None = None
            if gd.get("mib"):
                mb = float(gd["mib"])
            elif gd.get("mib2"):
                mb = float(gd["mib2"])
            elif gd.get("bytes"):
                mb = int(gd["bytes"].replace(",", "")) / (1024.0 * 1024.0)
            if mb is not None and mb < _MAX_PLAUSIBLE_BIN_MB:
                return mb
    return None


def classify_wave_profile(text: str) -> str:
    """Classify the stage1/stage3/smoke_stage1 build profile tested in a wave record."""
    clean = re.sub(r"[`*]", "", text)
    for pat in _NON_BOOTSTRAP_NOISE_PATTERNS:
        clean = pat.sub(" ", clean)

    clauses = [c.strip() for c in re.split(r"[;\n|·；]+", clean) if c.strip()]
    boot_clauses = [c for c in clauses if _BOOTSTRAP_SUBJECT_RE.search(c)]
    boot_text = "\n".join(boot_clauses)

    opt: str | None = None
    if boot_text:
        has_fast = bool(_OPT_FAST_RE.search(boot_text))
        has_small = bool(_OPT_SMALL_RE.search(boot_text))
        if has_fast and not has_small:
            opt = "release-fast"
        elif has_small and not has_fast:
            opt = "release-small"
        elif has_fast and has_small:
            for clause in boot_clauses:
                if "smoke_stage1" in clause or "stage1" in clause or "-Doptimize=" in clause:
                    c_fast = bool(_OPT_FAST_RE.search(clause))
                    c_small = bool(_OPT_SMALL_RE.search(clause))
                    if c_fast and not c_small:
                        opt = "release-fast"
                        break
                    if c_small and not c_fast:
                        opt = "release-small"
                        break

    if opt is None and boot_text:
        mb = _extract_stage_bin_mb(boot_text)
        if mb is not None:
            if mb >= _FAST_BINARY_MIN_MB:
                opt = "release-fast"
            elif mb >= _SMALL_BINARY_MIN_MB:
                opt = "release-small"

    if opt is None:
        has_fast = bool(_OPT_FAST_RE.search(clean))
        has_small = bool(_OPT_SMALL_RE.search(clean))
        if has_fast and not has_small:
            opt = "release-fast"
        elif has_small and not has_fast:
            opt = "release-small"

    if opt is None:
        mb = _extract_stage_bin_mb(clean)
        if mb is not None:
            if mb >= _FAST_BINARY_MIN_MB:
                opt = "release-fast"
            elif mb >= _SMALL_BINARY_MIN_MB:
                opt = "release-small"

    if opt is None:
        return "default"

    if boot_text and _PART_RE.search(boot_text):
        part = "part"
    elif boot_text and _MONO_RE.search(boot_text):
        part = "mono"
    elif _PART_RE.search(clean):
        part = "part"
    else:
        part = "mono"

    return f"{opt}-{part}"


def load_rss_history(waves_dir: Path, profile: str | None = None) -> list[tuple[int, float]]:
    """Extract historical smoke_stage1 peak RSS (MB) series from wave-*.md records."""
    if not waves_dir.is_dir():
        return []
    matched_files: list[tuple[int, Path]] = []
    with os.scandir(waves_dir) as entries:
        for entry in entries:
            if not entry.is_file(follow_symlinks=False):
                continue
            m = _WAVE_FILE_RE.match(entry.name)
            if m:
                matched_files.append((int(m.group(1)), Path(entry.path)))
    matched_files.sort(key=lambda item: item[0])

    points: list[tuple[int, float]] = []
    for wid, path in matched_files:
        text = path.read_text(encoding="utf-8", errors="ignore")
        if profile and classify_wave_profile(text) != profile:
            continue
        nums = _rss_samples(text)
        if nums:
            points.append((wid, sum(nums) / len(nums)))
    return points


def evaluate_rss_curve(
    max_rss_mb: float,
    history: list[tuple[int, float]],
    profile: str | None = None,
) -> tuple[str | None, str | None]:
    """Summarize RSS trajectory against historical curve and detect spikes or sustained climbs."""
    if not history:
        return None, None
    rss_vals = [val for _, val in history]
    prev_wid, prev_rss = history[-1]
    delta_mb = max_rss_mb - prev_rss
    delta_pct = (delta_mb / prev_rss * 100.0) if prev_rss > 0 else 0.0
    win15_low = min(rss_vals[-15:])
    sorted_all = sorted(rss_vals)
    hist_p25 = sorted_all[len(sorted_all) // 4]
    trail = "->".join(f"{val:.0f}" for val in [*rss_vals[-5:], max_rss_mb])
    prefix = f"[smoke_stage1] rss_curve[{profile}]: " if profile else "[smoke_stage1] rss_curve: "
    summary = (
        f"{prefix}{trail}MB "
        f"(vs w{prev_wid}: {delta_mb:+.0f}MB/{delta_pct:+.1f}%, "
        f"15w_low={win15_low:.0f}MB, hist_p25={hist_p25:.0f}MB)"
    )

    if delta_mb > 25.0 and delta_pct > 8.0:
        return summary, (
            f"rss_curve_spike({max_rss_mb:.0f}MB vs w{prev_wid}={prev_rss:.0f}MB, "
            f"{delta_mb:+.0f}MB/{delta_pct:+.1f}%)"
        )
    if len(rss_vals) >= 3:
        s1 = rss_vals[-2] - rss_vals[-3]
        s2 = rss_vals[-1] - rss_vals[-2]
        s3 = max_rss_mb - rss_vals[-1]
        if s1 >= 3.0 and s2 >= 3.0 and s3 >= 3.0:
            return summary, (
                f"rss_curve_monotonic_climb({rss_vals[-3]:.0f}->{rss_vals[-2]:.0f}->"
                f"{rss_vals[-1]:.0f}->{max_rss_mb:.0f}MB)"
            )
        recent_high = max(rss_vals[-3:])
        if max_rss_mb > win15_low * 1.15 and max_rss_mb > recent_high + 10.0:
            return summary, (
                f"rss_curve_elevated_climb({max_rss_mb:.0f}MB > "
                f"recent_high={recent_high:.0f}MB+10MB, 15w_low={win15_low:.0f}MB)"
            )
    return summary, None


def check_generated(out_dir: Path, env: dict[str, str]) -> bool:
    signatures = sorted([*out_dir.glob("signatures.zig"), *out_dir.glob("part_*/signatures.zig")])

    for path in signatures:
        source = path.read_bytes()
        if b"zx_abi." in source and b'@import("zxc_abi")' not in source:
            sys.stderr.write(f'[smoke_stage1] ERROR: {path} uses zx_abi. without @import("zxc_abi")\n')
            return False

    files = [out_dir / name for name in ("root.zig", "types.zig") if (out_dir / name).is_file()]
    partition_roots = sorted(out_dir.glob("part_*/root.zig"))
    files.extend(partition_roots)
    files.extend(signatures)

    function_files = {out_dir / "functions.zig", *out_dir.glob("part_*/functions.zig")}
    function_files.update(root.with_name("functions.zig") for root in partition_roots)
    for functions in sorted(function_files):
        if not functions.is_file():
            sys.stderr.write(f"[smoke_stage1] ERROR: missing {functions}\n")
            return False
        files.append(functions)

    # Zig 0.17 accepts one file per ast-check. Share the timeout across the batch.
    deadline = time.monotonic() + 30
    for path in files:
        try:
            res = subprocess.run(
                ["zig", "ast-check", str(path)],
                env=env,
                capture_output=True,
                text=True,
                timeout=deadline - time.monotonic(),
            )
        except subprocess.TimeoutExpired:
            sys.stderr.write(f"[smoke_stage1] ERROR: ast-check exceeded 30s at {path}\n")
            return False
        except OSError as err:
            sys.stderr.write(f"[smoke_stage1] ERROR: cannot run zig ast-check: {err}\n")
            return False

        if res.returncode != 0:
            sys.stderr.write(res.stderr)
            return False

    print(f"[smoke_stage1] ast_check=PASS ({len(files)} files)")
    return True


def main(argv: list[str] | None = None) -> int:
    args = parse_args(sys.argv[1:] if argv is None else argv)

    bin_path = Path(args.bin)
    if not bin_path.is_absolute():
        bin_path = (ROOT / bin_path).resolve()
    if not bin_path.is_file():
        sys.stderr.write(f"[smoke_stage1] ERROR: stage1 binary not found: {bin_path}\n")
        return 2

    if args.manifest:
        manifest_path = Path(args.manifest)
        if not manifest_path.is_absolute():
            manifest_path = (ROOT / manifest_path).resolve()
    else:
        manifest_path = find_latest_main_manifest(DEFAULT_CACHE_O)
        if manifest_path is None:
            sys.stderr.write(
                f"[smoke_stage1] ERROR: no depth-1 */manifests/main.pkg.yaml found under {DEFAULT_CACHE_O}\n"
            )
            return 2

    if not manifest_path.is_file():
        sys.stderr.write(f"[smoke_stage1] ERROR: manifest not found: {manifest_path}\n")
        return 2

    tmp_root = ROOT / ".zig-cache" / "verification-tmp" / f"stage1-smoke-{os.getpid()}"
    out_dir = tmp_root / "out"
    cache_dir = tmp_root / "cache"
    out_dir.mkdir(parents=True, exist_ok=True)
    cache_dir.mkdir(parents=True, exist_ok=True)

    env = os.environ.copy()
    env["ZXC_RESIDENT_GENERATOR"] = "0"

    compiler_dir = ROOT / "packages" / "compiler"
    use_time_l = sys.platform == "darwin" and Path("/usr/bin/time").is_file()
    inner_cmd = [
        str(bin_path),
        "--manifest",
        str(manifest_path),
        str(out_dir),
        str(cache_dir),
    ]
    if use_time_l:
        inner_cmd = ["/usr/bin/time", "-l", *inner_cmd]

    cmd = [
        sys.executable,
        str(ROOT / "scripts" / "run_bounded.py"),
        "--timeout",
        str(args.timeout),
        "--cwd",
        str(compiler_dir),
        "--",
        *inner_cmd,
    ]

    bin_mb = bin_path.stat().st_size / (1024.0 * 1024.0)
    active_profile = detect_binary_profile(bin_mb, args.profile)
    print(f"[smoke_stage1] bin={bin_path} ({bin_mb:.2f}MB)")
    print(f"[smoke_stage1] manifest={manifest_path}")
    start = time.monotonic()
    try:
        res = subprocess.run(
            cmd,
            cwd=str(ROOT),
            env=env,
            capture_output=use_time_l,
            text=use_time_l,
            check=False,
        )
        elapsed = time.monotonic() - start

        if use_time_l:
            if res.stdout:
                sys.stdout.write(res.stdout)
            stderr_text = res.stderr or ""
            max_rss_mb = _parse_time_l_rss_mb(stderr_text)
            for line in stderr_text.splitlines():
                if line.strip().startswith("bootstrap:") or "error:" in line.lower():
                    sys.stderr.write(line + "\n")
        else:
            ru_max = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
            max_rss_mb = (
                ru_max / (1024.0 * 1024.0)
                if sys.platform == "darwin"
                else ru_max / 1024.0
            )

        if res.returncode != 0:
            if use_time_l and res.stderr:
                sys.stderr.write(res.stderr)
            sys.stderr.write(
                f"[smoke_stage1] FAILED (exit={res.returncode}, elapsed={elapsed:.1f}s)\n"
            )
            return res.returncode

        rss_label = f"{max_rss_mb:.0f}MB" if max_rss_mb is not None else "unknown"
        print(f"[smoke_stage1] wall={elapsed:.2f}s max_rss={rss_label} bin={bin_mb:.2f}MB")

        if not args.skip_ast_check and not check_generated(out_dir, env):
            print("STAGE1_SMOKE=FAIL")
            return 1
    finally:
        shutil.rmtree(tmp_root, ignore_errors=True)

    rss_curve_breach: str | None = None
    if max_rss_mb is not None and not args.skip_rss_curve and args.rss_waves_dir:
        history = load_rss_history(Path(args.rss_waves_dir), profile=active_profile)
        curve_summary, rss_curve_breach = evaluate_rss_curve(
            max_rss_mb,
            history,
            profile=active_profile,
        )
        if curve_summary:
            print(curve_summary)
        else:
            print(f"[smoke_stage1] rss_curve[{active_profile}]: no matching historical waves")

    breaches: list[str] = []
    if rss_curve_breach is not None:
        breaches.append(rss_curve_breach)
    if args.max_rss_mb > 0 and max_rss_mb is not None and max_rss_mb > args.max_rss_mb:
        breaches.append(f"max_rss={max_rss_mb:.0f}MB > {args.max_rss_mb:.0f}MB")
    if args.max_wall_s > 0 and elapsed > args.max_wall_s:
        breaches.append(f"wall={elapsed:.2f}s > {args.max_wall_s:.2f}s")
    if args.max_bin_mb > 0 and bin_mb > args.max_bin_mb:
        breaches.append(f"bin={bin_mb:.2f}MB > {args.max_bin_mb:.2f}MB")
    if breaches:
        msg = f"[smoke_stage1] PERF/RSS GATE BREACH: {', '.join(breaches)}\n"
        if args.allow_perf_regression:
            sys.stderr.write(msg + "[smoke_stage1] bypassed via --allow-perf-regression\n")
            print("STAGE1_SMOKE=WARN")
            return 0

        sys.stderr.write(msg)
        print("STAGE1_SMOKE=FAIL")
        return 1

    print("STAGE1_SMOKE=PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
