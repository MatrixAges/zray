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
_METRICS_LINE_RE = re.compile(r"(?im)^\s*-\s*\*\*Metrics\*\*\s*[:：].*$")
_RSS_MB = r"([0-9]+(?:\.[0-9]+)?(?:\s*/\s*[0-9]+(?:\.[0-9]+)?)*)\s*(?:MB|MiB)\b"
_MAX_RSS_RE = re.compile(r"\bmax_rss(?:\s*[=:]\s*|\s+)" + _RSS_MB)
_WALL_EXPLICIT_RE = re.compile(r"\bwall\s*[=:]\s*([0-9]+(?:\.[0-9]+)?)s\b")
_WALL_SAMPLE_RE = re.compile(
    r"(?<![+\-\d.])([0-9]+(?:\.[0-9]+)?)(?:\s*[–-]\s*([0-9]+(?:\.[0-9]+)?))?s\b"
)
_WALL_DIFF_RE = re.compile(r"\d(?:\.\d+)?s\s*(?:->|–)\s*\d+(?:\.\d+)?s\b")
_BOOTSTRAP_COUNTS_RE = re.compile(
    r"bootstrap:.*?(\d+)\s+modules\s+analyzed.*?(\d+)\s+generated"
)
_MODS_RE = re.compile(r"\bmods=(\d+)\b|\b(\d{4,6})\s+modules\b")
_FNS_RE = re.compile(r"\bfns=(\d+)\b|\b(\d{4,6})\s+generated\b")
_SMOKE_CLAUSE_RE = re.compile(r"\bsmoke_stage1(?:\.py)?\b(?:\([^)\n]*\))?[^;；(（\n|]*")
_SMOKE_RSS_FALLBACK_RE = re.compile(
    r"(?<![+\-\d.])([0-9]+(?:\.[0-9]+)?(?:\s*(?:/|[–-])\s*[0-9]+(?:\.[0-9]+)?)*)\s*(?:MB|MiB)\b"
)
_RSS_COMPARISON_RE = re.compile(
    r"\d(?:\s*Mi?B)?\s*(?:->|→|\bto\b)\s*[\d.]+(?:\s*[–-]\s*[\d.]+)?\s*Mi?B\b"
)
_SMOKE_WITH_BIN_RE = re.compile(r"(\d+s\s*/\s*[\d.]+\s*Mi?B)\s*/\s*[\d.]+\s*Mi?B\b")
_SMOKE_COMMA_WITH_BIN_RE = re.compile(
    r"([0-9]+(?:\.[0-9]+)?(?:\s*[–-]\s*[0-9]+(?:\.[0-9]+)?)?s"
    r"\s*,\s*[0-9]+(?:\.[0-9]+)?(?:\s*[–-]\s*[0-9]+(?:\.[0-9]+)?)?\s*Mi?B)"
    r"\s*,\s*[0-9]+(?:\.[0-9]+)?\s*Mi?B\b",
    re.IGNORECASE,
)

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
_EXPLICIT_SMOKE_PROFILE_RE = re.compile(
    r"\bsmoke_stage1(?:\.py)?\s*\[\s*(release-small-mono|release-fast-mono|release-small-part|release-fast-part|default)\s*\]",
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
    re.compile(
        r"\bsmoke_stage1\b[^;\n|]*?[0-9]+(?:\.[0-9]+)?(?:\s*[–-]\s*[0-9]+(?:\.[0-9]+)?)?s"
        r"\s*,\s*[0-9]+(?:\.[0-9]+)?(?:\s*[–-]\s*[0-9]+(?:\.[0-9]+)?)?\s*Mi?B"
        r"\s*,\s*(?P<mib>[0-9]+(?:\.[0-9]+)?)\s*Mi?B\b",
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
        "--skip-wall-curve",
        action="store_true",
        help="Skip historical code-size-normalized wall-clock curve check.",
    )
    parser.add_argument(
        "--max-wall-s",
        type=float,
        default=0.0,
        help="Optional explicit wall-clock ceiling in seconds (default: 0 disables fixed ceiling; wall time is checked via code-size-normalized historical curve).",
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


def _metrics_lines(text: str) -> str:
    return "\n".join(m.group(0) for m in _METRICS_LINE_RE.finditer(text))


def _rss_samples_from(src: str) -> list[float]:
    explicit = _MAX_RSS_RE.search(src)
    if explicit:
        return [float(value) for value in explicit.group(1).split("/")]

    # A summary may quote just the low before the full set of measurements.
    samples: list[float] = []
    for clause in _SMOKE_CLAUSE_RE.findall(src):
        if _RSS_COMPARISON_RE.search(clause):
            continue

        # Legacy wall / RSS / binary triples (slash or comma) include a non-RSS size.
        clause = _SMOKE_WITH_BIN_RE.sub(r"\1", clause)
        clause = _SMOKE_COMMA_WITH_BIN_RE.sub(r"\1", clause)
        values: list[float] = []
        for group in _SMOKE_RSS_FALLBACK_RE.findall(clause):
            if "/" in group:
                candidates = [float(value) for value in group.split("/")]
            elif "–" in group or "-" in group:
                parts = [float(value) for value in re.split(r"[–-]", group)]
                candidates = [sum(parts) / len(parts)]
            else:
                candidates = [float(group)]
            values.extend(value for value in candidates if value >= 50.0)
        if len(values) > len(samples):
            samples = values
    return samples


def _rss_samples(text: str) -> list[float]:
    metrics = _metrics_lines(text)
    if metrics:
        samples = _rss_samples_from(metrics)
        if samples:
            return samples
    return _rss_samples_from(text)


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
    metrics_raw = _metrics_lines(text)
    if metrics_raw:
        metrics_clean = re.sub(r"[`*]", "", metrics_raw)
        explicit = _EXPLICIT_SMOKE_PROFILE_RE.search(metrics_clean)
        if explicit:
            return explicit.group(1).lower()

    clean = re.sub(r"[`*]", "", text)
    for pat in _NON_BOOTSTRAP_NOISE_PATTERNS:
        clean = pat.sub(" ", clean)

    explicit = _EXPLICIT_SMOKE_PROFILE_RE.search(clean)
    if explicit:
        return explicit.group(1).lower()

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

    part: str | None = None
    smoke_clauses = [
        c
        for c in boot_clauses
        if re.search(r"\bsmoke_stage1(?:\.py)?\b", c, re.IGNORECASE)
    ]
    for clause in smoke_clauses:
        has_mono = bool(_MONO_RE.search(clause))
        has_part = bool(_PART_RE.search(clause))
        if has_mono and not has_part:
            part = "mono"
            break
        if has_part and not has_mono:
            part = "part"
            break

    if part is None:
        for clause in boot_clauses:
            has_mono = bool(_MONO_RE.search(clause))
            has_part = bool(_PART_RE.search(clause))
            if has_mono and not has_part:
                part = "mono"
                break
            if has_part and not has_mono:
                part = "part"
                break

    if part is None:
        if boot_text and _PART_RE.search(boot_text):
            part = "part"
        elif boot_text and _MONO_RE.search(boot_text):
            part = "mono"
        elif _PART_RE.search(clean):
            part = "part"
        else:
            part = "mono"

    return f"{opt}-{part}"


def _parse_bootstrap_counts(text: str) -> tuple[int | None, int | None]:
    match = _BOOTSTRAP_COUNTS_RE.search(text)
    if not match:
        return None, None
    return int(match.group(1)), int(match.group(2))


def _wall_samples_from(src: str) -> list[float]:
    explicit = _WALL_EXPLICIT_RE.search(src)
    if explicit:
        return [float(explicit.group(1))]

    samples: list[float] = []
    for clause in _SMOKE_CLAUSE_RE.findall(src):
        if _WALL_DIFF_RE.search(clause):
            continue
        values: list[float] = []
        for m in _WALL_SAMPLE_RE.finditer(clause):
            lo = float(m.group(1))
            if m.group(2) is not None:
                hi = float(m.group(2))
                values.append((lo + hi) / 2.0)
            else:
                values.append(lo)
        if len(values) > len(samples):
            samples = values
    return samples


def _wall_samples(text: str) -> list[float]:
    metrics = _metrics_lines(text)
    if metrics:
        samples = _wall_samples_from(metrics)
        if samples:
            return samples
    return _wall_samples_from(text)


def _extract_code_counts(text: str) -> tuple[int | None, int | None]:
    mods: int | None = None
    fns: int | None = None
    mm = _MODS_RE.search(text)
    if mm:
        mods = int(mm.group(1) or mm.group(2))
    fm = _FNS_RE.search(text)
    if fm:
        fns = int(fm.group(1) or fm.group(2))
    return mods, fns


def load_wall_history(
    waves_dir: Path,
    profile: str | None = None,
) -> list[tuple[int, float, int | None, int | None]]:
    """Extract historical smoke_stage1 wall seconds and optional code counts from wave-*.md."""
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

    points: list[tuple[int, float, int | None, int | None]] = []
    for wid, path in matched_files:
        text = path.read_text(encoding="utf-8", errors="ignore")
        if profile and classify_wave_profile(text) != profile:
            continue
        nums = _wall_samples(text)
        if nums:
            mods, fns = _extract_code_counts(text)
            points.append((wid, sum(nums) / len(nums), mods, fns))
    return points


def evaluate_wall_curve(
    wall_s: float,
    modules: int | None,
    funcs: int | None,
    history: list[tuple[int, float, int | None, int | None]],
    profile: str | None = None,
) -> tuple[str | None, str | None]:
    """Summarize wall-time trajectory normalized by code size and detect abnormal climbs/spikes."""
    if not history:
        return None, None
    prev_wid, prev_wall, prev_mods, _prev_fns = history[-1]
    delta_s = wall_s - prev_wall
    delta_pct = (delta_s / prev_wall * 100.0) if prev_wall > 0 else 0.0

    if modules and prev_mods and modules > 0 and prev_mods > 0:
        expected_s = prev_wall * (modules / prev_mods)
        excess_s = wall_s - expected_s
        excess_pct = (excess_s / expected_s * 100.0) if expected_s > 0 else 0.0
        norm_note = f", norm_vs_w{prev_wid}: {excess_pct:+.1f}% ({modules}/{prev_mods} mods)"
    else:
        expected_s = prev_wall
        excess_s = delta_s
        excess_pct = delta_pct
        norm_note = ""

    window = history[-15:]
    norm_candidates: list[tuple[int, float]] = []
    if modules and modules > 0:
        for wid_h, w_h, m_h, _ in window:
            if w_h > 0 and m_h and m_h > 0:
                norm_candidates.append((wid_h, w_h * (modules / m_h)))
    if not norm_candidates:
        for wid_h, w_h, _, _ in window:
            if w_h > 0:
                norm_candidates.append((wid_h, w_h))

    low_note = ""
    low_wid = 0
    low_proj = 0.0
    cum_s = 0.0
    cum_pct = 0.0
    if norm_candidates:
        low_wid, low_proj = min(norm_candidates, key=lambda item: item[1])
        cum_s = wall_s - low_proj
        cum_pct = (cum_s / low_proj * 100.0) if low_proj > 0 else 0.0
        low_note = f", 15w_norm_low={low_proj:.2f}s@w{low_wid} ({cum_pct:+.1f}%)"

    trail = "->".join(f"{item[1]:.2f}" for item in [*history[-5:], (0, wall_s, modules, funcs)])
    prefix = f"[smoke_stage1] wall_curve[{profile}]: " if profile else "[smoke_stage1] wall_curve: "
    summary = (
        f"{prefix}{trail}s "
        f"(vs w{prev_wid}: {delta_s:+.2f}s/{delta_pct:+.1f}%{norm_note}{low_note})"
    )

    if excess_s > 1.2 and excess_pct > 12.0:
        return summary, (
            f"wall_curve_spike({wall_s:.2f}s vs expected={expected_s:.2f}s from w{prev_wid}, "
            f"{excess_s:+.2f}s/{excess_pct:+.1f}%)"
        )

    if len(history) >= 3:
        series = [*history[-3:], (0, wall_s, modules, funcs)]
        growths: list[float] = []
        for idx in range(3):
            _, w_a, m_a, _ = series[idx]
            _, w_b, m_b, _ = series[idx + 1]
            if w_a <= 0:
                growths = []
                break
            if m_a and m_b and m_a > 0 and m_b > 0:
                r_a = w_a / m_a
                r_b = w_b / m_b
                growths.append((r_b - r_a) / r_a * 100.0)
            else:
                growths.append((w_b - w_a) / w_a * 100.0)
        if len(growths) == 3 and all(g >= 5.0 for g in growths):
            return summary, (
                f"wall_curve_monotonic_climb({growths[0]:+.1f}%->{growths[1]:+.1f}%->{growths[2]:+.1f}%)"
            )

    if norm_candidates and len(window) >= 2 and cum_s > 0.9 and cum_pct > 8.0:
        return summary, (
            f"wall_curve_cumulative_climb({wall_s:.2f}s vs 15w_norm_low={low_proj:.2f}s@w{low_wid}, "
            f"{cum_s:+.2f}s/{cum_pct:+.1f}%)"
        )

    return summary, None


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
    mods_analyzed: int | None = None
    fns_generated: int | None = None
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
            stdout_text = res.stdout or ""
            if stdout_text:
                sys.stdout.write(stdout_text)
            stderr_text = res.stderr or ""
            max_rss_mb = _parse_time_l_rss_mb(stderr_text)
            mods_analyzed, fns_generated = _parse_bootstrap_counts(
                stderr_text + "\n" + stdout_text
            )
            stdout_bootstrap_lines = {
                line.strip()
                for line in stdout_text.splitlines()
                if line.strip().startswith("bootstrap:")
            }
            for line in stderr_text.splitlines():
                stripped = line.strip()
                if (
                    stripped.startswith("bootstrap:")
                    and stripped not in stdout_bootstrap_lines
                ) or "error:" in line.lower():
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
        if mods_analyzed and fns_generated:
            ms_per_k_mod = elapsed * 1000.0 / (mods_analyzed / 1000.0)
            ms_per_k_fn = elapsed * 1000.0 / (fns_generated / 1000.0)
            print(
                f"[smoke_stage1] wall={elapsed:.2f}s max_rss={rss_label} bin={bin_mb:.2f}MB "
                f"mods={mods_analyzed} fns={fns_generated} ({ms_per_k_mod:.0f}ms/k-mod, {ms_per_k_fn:.0f}ms/k-fn)"
            )
        else:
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

    wall_curve_breach: str | None = None
    if not args.skip_wall_curve and args.rss_waves_dir:
        wall_history = load_wall_history(Path(args.rss_waves_dir), profile=active_profile)
        wall_summary, wall_curve_breach = evaluate_wall_curve(
            elapsed,
            mods_analyzed,
            fns_generated,
            wall_history,
            profile=active_profile,
        )
        if wall_summary:
            print(wall_summary)
        else:
            print(f"[smoke_stage1] wall_curve[{active_profile}]: no matching historical waves")

    breaches: list[str] = []
    if rss_curve_breach is not None:
        breaches.append(rss_curve_breach)
    if wall_curve_breach is not None:
        breaches.append(wall_curve_breach)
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
