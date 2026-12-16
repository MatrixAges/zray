#!/usr/bin/env python3
"""Reproducible HTTP Gateway benchmark runner using oha + wrk."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import platform
import re
import shutil
import socket
import statistics
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

try:
    import resource  # POSIX only
except ImportError:
    resource = None  # type: ignore[assignment]


def raise_nofile_limit(target: int = 16384) -> tuple[int, int]:
    if resource is None:
        return (0, 0)
    soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
    desired = min(target, hard) if hard != resource.RLIM_INFINITY else target
    if soft < desired:
        try:
            resource.setrlimit(resource.RLIMIT_NOFILE, (desired, hard))
        except ValueError:
            pass
    return resource.getrlimit(resource.RLIMIT_NOFILE)


def get_sysctl(key: str) -> str:
    try:
        out = subprocess.check_output(["sysctl", "-n", key], text=True, stderr=subprocess.DEVNULL)
        return out.strip()
    except Exception:
        return "unknown"


def collect_env_info(nofile_soft: int, nofile_hard: int) -> dict[str, Any]:
    sys_name = platform.system()
    if sys_name == "Darwin":
        mem_raw = get_sysctl("hw.memsize")
        mem_bytes = int(mem_raw) if mem_raw.isdigit() else 0
        cpu_brand = get_sysctl("machdep.cpu.brand_string")
        ncpu = get_sysctl("hw.ncpu")
        somaxconn = get_sysctl("kern.ipc.somaxconn")
        os_str = f"Darwin {platform.mac_ver()[0]} ({platform.machine()})"
    elif sys_name == "Linux":
        cpu_brand = "unknown"
        try:
            for line in Path("/proc/cpuinfo").read_text(encoding="utf-8", errors="ignore").splitlines():
                if line.startswith("model name") or line.startswith("Model"):
                    cpu_brand = line.split(":", 1)[1].strip()
                    break
        except Exception:
            pass
        if cpu_brand == "unknown":
            cpu_brand = platform.processor() or platform.machine()
        mem_bytes = 0
        try:
            for line in Path("/proc/meminfo").read_text(encoding="utf-8", errors="ignore").splitlines():
                if line.startswith("MemTotal:"):
                    kb = int(line.split()[1])
                    mem_bytes = kb * 1024
                    break
        except Exception:
            pass
        ncpu = str(os.cpu_count() or 0)
        try:
            somaxconn = Path("/proc/sys/net/core/somaxconn").read_text(encoding="utf-8").strip()
        except Exception:
            somaxconn = "unknown"
        os_str = f"Linux {platform.release()} ({platform.machine()})"
    else:
        cpu_brand = platform.processor() or platform.machine()
        ncpu = str(os.cpu_count() or 0)
        mem_bytes = 0
        somaxconn = "n/a"
        os_str = f"{sys_name} {platform.release()} ({platform.machine()})"

    loadavg_str = " ".join(f"{x:.2f}" for x in os.getloadavg()) if hasattr(os, "getloadavg") else "n/a"
    return {
        "cpu_brand": cpu_brand,
        "ncpu": ncpu,
        "ram_gb": round(mem_bytes / (1024**3), 2) if mem_bytes else 0.0,
        "os": os_str,
        "somaxconn": somaxconn,
        "nofile": f"{nofile_soft}/{nofile_hard}" if nofile_soft else "n/a",
        "loadavg": loadavg_str,
        "oha_version": get_tool_version(["oha", "-V"]),
        "wrk_version": get_tool_version(["wrk", "--version"]) if shutil.which("wrk") else "not installed",
    }


def get_tool_version(cmd: list[str]) -> str:
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=5)
        text = (proc.stdout or proc.stderr or "").strip()
        return text.splitlines()[0] if text else "unknown"
    except Exception:
        return "unknown"


def wait_port_free(host: str, port: int, timeout_s: float = 5.0) -> None:
    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
            sock.settimeout(0.2)
            if sock.connect_ex((host, port)) != 0:
                return
        time.sleep(0.05)
    raise RuntimeError(f"Port {host}:{port} is already in use before starting server")


def wait_port_ready(host: str, port: int, proc: subprocess.Popen[bytes], timeout_s: float = 10.0) -> None:
    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            stderr = proc.stderr.read().decode("utf-8", errors="replace") if proc.stderr else ""
            raise RuntimeError(f"Server exited prematurely (code={proc.returncode}): {stderr}")
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
            sock.settimeout(0.2)
            if sock.connect_ex((host, port)) == 0:
                return
        time.sleep(0.05)
    raise RuntimeError(f"Timed out waiting for server on {host}:{port}")


SUITE_SCENARIOS: dict[str, list[dict[str, str]]] = {
    "micro": [
        {"name": "plaintext", "path": "/plaintext", "method": "GET", "wrk": "1"},
        {"name": "json_get", "path": "/json", "method": "GET", "wrk": "1"},
        {"name": "json_post", "path": "/echo", "method": "POST", "body_key": "json_post_body", "resp_key": "json_post_response", "wrk": "0"},
    ],
    "business": [
        {"name": "biz_get", "path": "/biz/list", "method": "GET", "hash_key": "biz_get", "wrk": "1"},
        {"name": "biz_post", "path": "/biz/submit", "method": "POST", "body_file_key": "biz_post_body_file", "hash_key": "biz_post", "wrk": "0"},
    ],
    "large": [
        {"name": "large_get", "path": "/large", "method": "GET", "hash_key": "large_get", "wrk": "1"},
        {"name": "large_post", "path": "/large", "method": "POST", "body_file_key": "large_post_body_file", "hash_key": "large_post", "wrk": "0"},
    ],
}


def resolve_scenarios(suite: str) -> list[dict[str, str]]:
    if suite == "all":
        return [*SUITE_SCENARIOS["micro"], *SUITE_SCENARIOS["business"], *SUITE_SCENARIOS["large"]]
    if suite not in SUITE_SCENARIOS:
        raise ValueError(f"Unknown suite {suite!r}; expected micro|business|large|all")
    return list(SUITE_SCENARIOS[suite])


def verify_endpoints(host: str, port: int, expected: dict[str, Any], scenarios: list[dict[str, str]]) -> dict[str, Any]:
    base = f"http://{host}:{port}"
    checks: dict[str, Any] = {}
    hashes = expected.get("hashes", {})

    for sc in scenarios:
        name = sc["name"]
        path = sc["path"]
        method = sc["method"]
        data_bytes: bytes | None = None
        headers: dict[str, str] = {}
        if "body_key" in sc:
            data_bytes = expected[sc["body_key"]].encode("utf-8")
            headers["Content-Type"] = "application/json"
        elif "body_file_key" in sc:
            data_bytes = Path(expected[sc["body_file_key"]]).read_bytes()
            headers["Content-Type"] = "application/json"

        req = urllib.request.Request(f"{base}{path}", data=data_bytes, method=method, headers=headers)
        with urllib.request.urlopen(req, timeout=10) as resp:
            raw = resp.read()
            ctype = resp.headers.get("Content-Type", "")
            if resp.status != 200:
                raise RuntimeError(f"{base}{path} ({method}) returned HTTP {resp.status}")
            sha = hashlib.sha256(raw).hexdigest()
            if name in hashes:
                exp_bytes = int(hashes[name]["bytes"])
                exp_sha = hashes[name]["sha256"]
                if len(raw) != exp_bytes or sha != exp_sha:
                    raise RuntimeError(f"{base}{path} ({method}) mismatch: bytes={len(raw)} (exp {exp_bytes}), sha256={sha} (exp {exp_sha})")
            elif "resp_key" in sc:
                if raw.decode("utf-8") != expected[sc["resp_key"]]:
                    raise RuntimeError(f"{base}{path} ({method}) body mismatch")
            elif name in expected and isinstance(expected[name], str):
                if raw.decode("utf-8") != expected[name]:
                    raise RuntimeError(f"{base}{path} ({method}) body mismatch")
            checks[name] = {"status": resp.status, "content_type": ctype, "bytes": len(raw), "sha256": sha}

    return checks


def sample_rss_kb(pid: int, stop_event: threading.Event, samples: list[int]) -> None:
    sys_name = platform.system()
    while not stop_event.is_set():
        try:
            if sys_name == "Linux":
                status_text = Path(f"/proc/{pid}/status").read_text(encoding="utf-8", errors="ignore")
                for line in status_text.splitlines():
                    if line.startswith("VmRSS:"):
                        samples.append(int(line.split()[1]))
                        break
            elif sys_name == "Windows":
                out = subprocess.check_output(
                    ["tasklist", "/FI", f"PID eq {pid}", "/FO", "CSV", "/NH"],
                    text=True,
                    stderr=subprocess.DEVNULL,
                ).strip()
                if out and "," in out:
                    mem_col = out.splitlines()[0].split('","')[-1].strip('"')
                    digits = "".join(ch for ch in mem_col if ch.isdigit())
                    if digits:
                        samples.append(int(digits))
            else:
                out = subprocess.check_output(["ps", "-o", "rss=", "-p", str(pid)], text=True, stderr=subprocess.DEVNULL).strip()
                if out:
                    samples.append(int(out.splitlines()[0].strip()))
        except Exception:
            break
        stop_event.wait(0.25)


def run_oha_once(
    url: str,
    concurrency: int,
    duration_s: int,
    method: str = "GET",
    body: str | None = None,
    body_file: str | None = None,
    content_type: str | None = None,
) -> dict[str, Any]:
    cmd = [
        "oha",
        "--no-tui",
        "--output-format",
        "json",
        "--http-version",
        "1.1",
        "-c",
        str(concurrency),
        "-z",
        f"{duration_s}s",
        "-m",
        method,
    ]
    if content_type:
        cmd.extend(["-T", content_type])
    if body_file is not None:
        cmd.extend(["-D", body_file])
    elif body is not None:
        cmd.extend(["-d", body])
    cmd.append(url)

    proc = subprocess.run(cmd, capture_output=True, text=True, timeout=duration_s + 30)
    if proc.returncode != 0:
        raise RuntimeError(f"oha failed (rc={proc.returncode}): {proc.stderr}")
    data = json.loads(proc.stdout)

    summary = data.get("summary", {})
    pct = data.get("latencyPercentiles", {})
    status_dist = data.get("statusCodeDistribution", {})
    err_dist = data.get("errorDistribution", {})

    total_ok = int(status_dist.get("200", 0))
    total_non_200 = sum(int(v) for k, v in status_dist.items() if k != "200")
    deadline_aborts = int(err_dist.get("aborted due to deadline", 0))
    transport_errs = sum(int(v) for k, v in err_dist.items() if k != "aborted due to deadline")
    total_errs = transport_errs + total_non_200
    size_per_sec = float(summary.get("sizePerSec") or 0.0)

    return {
        "rps": float(summary.get("requestsPerSec") or 0.0),
        "bw_mb_s": round(size_per_sec / (1024.0 * 1024.0), 2),
        "total_reqs": total_ok + total_errs,
        "ok_200": total_ok,
        "errors": total_errs,
        "deadline_aborts": deadline_aborts,
        "error_detail": err_dist,
        "status_detail": status_dist,
        "latency_ms": {
            "avg": float(summary.get("average") or 0.0) * 1000.0,
            "p50": float(pct.get("p50") or 0.0) * 1000.0,
            "p95": float(pct.get("p95") or 0.0) * 1000.0,
            "p99": float(pct.get("p99") or 0.0) * 1000.0,
            "p99_9": float(pct.get("p99.9") or pct.get("p99_9") or 0.0) * 1000.0,
            "max": float(summary.get("slowest") or 0.0) * 1000.0,
        },
        "size_per_sec_bytes": size_per_sec,
    }


def parse_wrk_latency_ms(token: str) -> float:
    m = re.match(r"^([0-9.]+)\s*(us|ms|s|m)$", token.strip())
    if not m:
        return 0.0
    val = float(m.group(1))
    unit = m.group(2)
    if unit == "us":
        return val / 1000.0
    if unit == "ms":
        return val
    if unit == "s":
        return val * 1000.0
    if unit == "m":
        return val * 60_000.0
    return val


def parse_wrk_bw_mb(out: str) -> float:
    m = re.search(r"Transfer/sec:\s*([0-9.]+)\s*(B|KB|MB|GB)", out)
    if not m:
        return 0.0
    val = float(m.group(1))
    unit = m.group(2)
    if unit == "B":
        return round(val / (1024.0 * 1024.0), 2)
    if unit == "KB":
        return round(val / 1024.0, 2)
    if unit == "MB":
        return round(val, 2)
    if unit == "GB":
        return round(val * 1024.0, 2)
    return 0.0


def run_wrk_once(
    url: str,
    threads: int,
    concurrency: int,
    duration_s: int,
    pipeline_depth: int = 1,
    lua_script: str | None = None,
) -> dict[str, Any]:
    cmd = ["wrk", f"-t{threads}", f"-c{concurrency}", f"-d{duration_s}s", "--latency"]
    if pipeline_depth > 1 and lua_script:
        cmd.extend(["-s", lua_script])
    cmd.append(url)
    proc = subprocess.run(cmd, capture_output=True, text=True, timeout=duration_s + 30)
    if proc.returncode != 0:
        raise RuntimeError(f"wrk failed (rc={proc.returncode}): {proc.stderr}")
    out = proc.stdout

    rps = 0.0
    m_rps = re.search(r"Requests/sec:\s*([0-9.]+)", out)
    if m_rps:
        rps = float(m_rps.group(1))

    reqs = 0
    m_reqs = re.search(r"([0-9]+)\s+requests in", out)
    if m_reqs:
        reqs = int(m_reqs.group(1))

    sock_errs = 0
    m_err = re.search(r"Socket errors:\s*connect\s*([0-9]+),\s*read\s*([0-9]+),\s*write\s*([0-9]+),\s*timeout\s*([0-9]+)", out)
    if m_err:
        sock_errs = sum(int(m_err.group(i)) for i in range(1, 5))

    non_2xx = 0
    m_n2 = re.search(r"Non-2xx or 3xx responses:\s*([0-9]+)", out)
    if m_n2:
        non_2xx = int(m_n2.group(1))

    lat: dict[str, float] = {}
    for pct_key, label in (("p50", "50%"), ("p75", "75%"), ("p90", "90%"), ("p99", "99%")):
        m_l = re.search(rf"^\s*{re.escape(label)}\s+([0-9.]+\s*(?:us|ms|s|m))", out, re.MULTILINE)
        if m_l:
            lat[pct_key] = parse_wrk_latency_ms(m_l.group(1))

    return {
        "rps": rps,
        "bw_mb_s": parse_wrk_bw_mb(out),
        "total_reqs": reqs,
        "errors": sock_errs + non_2xx,
        "socket_errors": sock_errs,
        "non_2xx": non_2xx,
        "latency_ms": lat,
        "raw": out.strip(),
    }


def stop_server(proc: subprocess.Popen[bytes]) -> None:
    if proc.poll() is not None:
        return
    proc.terminate()
    try:
        proc.wait(timeout=5)
    except subprocess.TimeoutExpired:
        proc.kill()
        proc.wait(timeout=5)


def aggregate_runs(runs: list[dict[str, Any]]) -> dict[str, Any]:
    rps_vals = [r["rps"] for r in runs]
    med_idx = sorted(range(len(rps_vals)), key=lambda i: rps_vals[i])[len(rps_vals) // 2]
    med_run = runs[med_idx]
    return {
        "rps_median": statistics.median(rps_vals),
        "rps_min": min(rps_vals),
        "rps_max": max(rps_vals),
        "rps_runs": [round(v, 2) for v in rps_vals],
        "bw_mb_s_median": float(med_run.get("bw_mb_s", 0.0)),
        "errors_total": sum(r["errors"] for r in runs),
        "total_reqs_sum": sum(int(r.get("total_reqs", 0)) for r in runs),
        "median_run_latency_ms": med_run["latency_ms"],
        "runs": runs,
    }


def make_wrk_lua(pipeline_depth: int) -> str:
    import tempfile

    fd, lua_path = tempfile.mkstemp(prefix=f"wrk_pipe_{pipeline_depth}_", suffix=".lua")
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        fh.write(
            "function init(args)\n"
            "  local r = {}\n"
            f"  for i = 1, {pipeline_depth} do\n"
            "    r[i] = wrk.format()\n"
            "  end\n"
            "  req = table.concat(r)\n"
            "end\n"
            "function request()\n"
            "  return req\n"
            "end\n"
        )
    return lua_path


def run_adaptive_ramp(
    step_fn: Any,
    ramp_start: int,
    ramp_max: int,
    ramp_factor: float,
    effective_max_c: int,
    duration_s: int,
    runs: int,
    p99_limit_ms: float,
    error_rate_stop: float,
    pipeline_depth: int = 1,
) -> tuple[dict[str, Any], dict[str, Any]]:
    scen_map: dict[str, Any] = {}
    conc = max(1, ramp_start)
    best_rps = 0.0
    best_bw = 0.0
    best_at_c = conc
    best_p99 = 0.0
    zero_err_rps = 0.0
    zero_err_bw = 0.0
    zero_err_at_c = 0
    sustain_rps = 0.0
    sustain_at_c = 0
    breaking_at_c: int | None = None
    flat_steps = 0
    steps_count = 0
    stop_reason = "max_cap_reached"
    max_tested_c = conc

    while True:
        agg = step_fn(conc)
        steps_count += 1
        max_tested_c = conc
        key = str(conc) if pipeline_depth <= 1 else f"p{pipeline_depth}_c{conc}"
        scen_map[key] = agg

        rps = float(agg["rps_median"])
        bw = float(agg["bw_mb_s_median"])
        errs = int(agg["errors_total"])
        p99 = float(agg.get("median_run_latency_ms", {}).get("p99", 0.0))
        est_reqs = max(1, int(agg.get("total_reqs_sum", 0)) or int(rps * duration_s * runs))
        error_rate = errs / est_reqs

        if rps > best_rps:
            best_rps = rps
            best_bw = bw
            best_at_c = conc
            best_p99 = p99
            flat_steps = 0
        elif best_rps > 0.0 and (rps - best_rps) / best_rps < 0.03:
            flat_steps += 1

        if errs == 0 and rps > zero_err_rps:
            zero_err_rps = rps
            zero_err_bw = bw
            zero_err_at_c = conc
        if errs == 0 and p99 <= p99_limit_ms and rps > sustain_rps:
            sustain_rps = rps
            sustain_at_c = conc
        if breaking_at_c is None and (errs > 0 or (steps_count >= 2 and best_rps > 0.0 and rps < best_rps * 0.85)):
            breaking_at_c = conc

        if error_rate > error_rate_stop or errs >= 50:
            stop_reason = "error_threshold"
            break
        if steps_count >= 2 and best_rps > 0.0 and rps < best_rps * 0.88:
            stop_reason = "degraded"
            break
        if flat_steps >= 2 and conc >= 64:
            stop_reason = "saturated"
            break

        next_c = int(round(conc * ramp_factor))
        if next_c <= conc:
            next_c = conc + 1
        if next_c > effective_max_c:
            stop_reason = "os_fd_limit" if effective_max_c < ramp_max else "max_cap_reached"
            break
        conc = next_c

    ceiling = {
        "peak_rps": round(best_rps, 2),
        "peak_bw_mb_s": round(best_bw, 2),
        "peak_at_c": best_at_c,
        "peak_p99_ms": round(best_p99, 2),
        "peak_pipeline": pipeline_depth,
        "zero_err_max_rps": round(zero_err_rps, 2),
        "zero_err_max_bw_mb_s": round(zero_err_bw, 2),
        "zero_err_at_c": zero_err_at_c,
        "sustainable_rps": round(sustain_rps, 2),
        "sustainable_at_c": sustain_at_c,
        "breaking_at_c": breaking_at_c,
        "max_tested_c": max_tested_c,
        "stop_reason": stop_reason,
    }
    return scen_map, ceiling


def benchmark_server(
    srv: dict[str, Any],
    expected: dict[str, Any],
    scenarios: list[dict[str, str]],
    concurrencies: list[int],
    duration_s: int,
    warmup_s: int,
    runs: int,
    client_threads: int,
    skip_oha: bool,
    skip_wrk: bool,
    wrk_pipeline: int,
    ramp: bool = False,
    ramp_start: int = 16,
    ramp_max: int = 16384,
    ramp_factor: float = 2.0,
    p99_limit_ms: float = 100.0,
    error_rate_stop: float = 0.01,
    pipeline_ramp: list[int] | None = None,
    effective_max_c: int = 16384,
) -> dict[str, Any]:
    host = srv.get("host", "127.0.0.1")
    port = int(srv["port"])
    bin_path = Path(srv["bin"])
    if not bin_path.is_file():
        raise FileNotFoundError(f"Server binary not found: {bin_path}")

    wait_port_free(host, port)
    cmd = [str(bin_path), *srv.get("args", [])]
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    rss_samples: list[int] = []
    stop_rss = threading.Event()
    rss_thread: threading.Thread | None = None
    lua_paths: list[str] = []

    try:
        wait_port_ready(host, port, proc)
        verify = verify_endpoints(host, port, expected, scenarios)

        rss_thread = threading.Thread(target=sample_rss_kb, args=(proc.pid, stop_rss, rss_samples), daemon=True)
        rss_thread.start()

        oha_results: dict[str, dict[str, Any]] = {}
        oha_ceilings: dict[str, dict[str, Any]] = {}
        if not skip_oha:
            for sc in scenarios:
                scen_name = sc["name"]
                url = f"http://{host}:{port}{sc['path']}"
                method = sc["method"]
                body = expected[sc["body_key"]] if "body_key" in sc else None
                body_file = str(expected[sc["body_file_key"]]) if "body_file_key" in sc else None
                ctype = "application/json" if method == "POST" else None

                def run_oha_conc(conc: int) -> dict[str, Any]:
                    print(f"[{srv['name']}] oha {scen_name} c={conc}: warmup {warmup_s}s + {runs}x{duration_s}s", file=sys.stderr, flush=True)
                    if warmup_s > 0:
                        _ = run_oha_once(url, conc, warmup_s, method=method, body=body, body_file=body_file, content_type=ctype)
                    trial_list = [
                        run_oha_once(url, conc, duration_s, method=method, body=body, body_file=body_file, content_type=ctype)
                        for _ in range(runs)
                    ]
                    return aggregate_runs(trial_list)

                if ramp:
                    scen_map, ceiling = run_adaptive_ramp(
                        run_oha_conc,
                        ramp_start=ramp_start,
                        ramp_max=ramp_max,
                        ramp_factor=ramp_factor,
                        effective_max_c=effective_max_c,
                        duration_s=duration_s,
                        runs=runs,
                        p99_limit_ms=p99_limit_ms,
                        error_rate_stop=error_rate_stop,
                    )
                    oha_results[scen_name] = scen_map
                    oha_ceilings[scen_name] = ceiling
                else:
                    scen_map = {str(conc): run_oha_conc(conc) for conc in concurrencies}
                    oha_results[scen_name] = scen_map

        wrk_results: dict[str, dict[str, Any]] = {}
        wrk_ceilings: dict[str, dict[str, Any]] = {}
        if not skip_wrk:
            pipe_depths = list(pipeline_ramp) if pipeline_ramp else [wrk_pipeline]
            wrk_scenarios = [sc for sc in scenarios if sc.get("wrk") == "1"]
            if len(pipe_depths) > 1 or pipe_depths[0] > 1:
                wrk_scenarios = wrk_scenarios[:1]
            for sc in wrk_scenarios:
                scen_name = sc["name"]
                url = f"http://{host}:{port}{sc['path']}"
                combined_map: dict[str, Any] = {}
                best_depth_ceiling: dict[str, Any] | None = None
                prev_depth_rps = 0.0
                flat_depths = 0

                for depth in pipe_depths:
                    lua_path = make_wrk_lua(depth) if depth > 1 else None
                    if lua_path:
                        lua_paths.append(lua_path)

                    def run_wrk_conc(conc: int, d: int = depth, lp: str | None = lua_path) -> dict[str, Any]:
                        print(f"[{srv['name']}] wrk {scen_name} pipe={d} t={client_threads} c={conc} d={duration_s}s", file=sys.stderr, flush=True)
                        if warmup_s > 0:
                            _ = run_wrk_once(url, client_threads, conc, warmup_s, d, lp)
                        trial_list = [
                            run_wrk_once(url, client_threads, conc, duration_s, d, lp)
                            for _ in range(runs)
                        ]
                        return aggregate_runs(trial_list)

                    if ramp:
                        depth_map, depth_ceil = run_adaptive_ramp(
                            run_wrk_conc,
                            ramp_start=ramp_start,
                            ramp_max=ramp_max,
                            ramp_factor=ramp_factor,
                            effective_max_c=effective_max_c,
                            duration_s=duration_s,
                            runs=runs,
                            p99_limit_ms=p99_limit_ms,
                            error_rate_stop=error_rate_stop,
                            pipeline_depth=depth if len(pipe_depths) > 1 else 1,
                        )
                        combined_map.update(depth_map)
                        if best_depth_ceiling is None or depth_ceil["peak_rps"] > best_depth_ceiling["peak_rps"]:
                            best_depth_ceiling = depth_ceil
                        if prev_depth_rps > 0.0:
                            if depth_ceil["peak_rps"] < prev_depth_rps * 0.90:
                                break
                            if (depth_ceil["peak_rps"] - prev_depth_rps) / prev_depth_rps < 0.03:
                                flat_depths += 1
                                if flat_depths >= 1 and depth >= 16:
                                    break
                            else:
                                flat_depths = 0
                        prev_depth_rps = max(prev_depth_rps, depth_ceil["peak_rps"])
                    else:
                        for conc in concurrencies:
                            key = str(conc) if len(pipe_depths) == 1 else f"p{depth}_c{conc}"
                            combined_map[key] = run_wrk_conc(conc)

                wrk_results[scen_name] = combined_map
                if best_depth_ceiling is not None:
                    wrk_ceilings[scen_name] = best_depth_ceiling

        return {
            "name": srv["name"],
            "label": srv.get("label", srv["name"]),
            "port": port,
            "bin": str(bin_path),
            "binary_bytes": bin_path.stat().st_size,
            "zig_version": srv.get("zig_version", "unknown"),
            "commit": srv.get("commit", ""),
            "notes": srv.get("notes", ""),
            "verified": verify,
            "rss_mb": {
                "median": round(statistics.median(rss_samples) / 1024.0, 2) if rss_samples else 0.0,
                "peak": round(max(rss_samples) / 1024.0, 2) if rss_samples else 0.0,
                "samples": len(rss_samples),
            },
            "oha": oha_results,
            "wrk": wrk_results,
            "ceilings": {
                "oha": oha_ceilings,
                "wrk": wrk_ceilings,
            },
        }
    finally:
        for lp in lua_paths:
            if os.path.exists(lp):
                os.unlink(lp)
        stop_rss.set()
        if rss_thread is not None:
            rss_thread.join(timeout=2)
        stop_server(proc)
        time.sleep(0.25)


def render_markdown(report: dict[str, Any]) -> str:
    env = report["environment"]
    cfg = report["config"]
    concurrencies = cfg["concurrencies"]
    is_ramp = bool(cfg.get("ramp"))
    proto_line = (
        f"- **Protocol**: warmup `{cfg['warmup_s']}s`, `{cfg['runs']}x{cfg['duration_s']}s`, "
        + (f"adaptive ramp `start={cfg.get('ramp_start')}, factor={cfg.get('ramp_factor')}, max={cfg.get('effective_max_c')}`" if is_ramp else f"concurrencies `{concurrencies}`")
        + f", client threads `{cfg['client_threads']}`"
    )
    lines: list[str] = [
        "# HTTP Gateway Benchmark Summary",
        "",
        f"- **Timestamp**: `{report['timestamp']}`",
        f"- **CPU**: `{env['cpu_brand']}` (`{env['ncpu']}` cores, `{env['ram_gb']} GB` RAM)",
        f"- **OS**: `{env['os']}` | `somaxconn={env['somaxconn']}` | `nofile={env['nofile']}` | `loadavg={env['loadavg']}`",
        f"- **Load Tools**: `{env['oha_version']}` | `{env['wrk_version']}`",
        proto_line,
        "",
        "## Server Inventory",
        "",
        "| Server | Zig | Binary Size | Peak RSS | Notes |",
        "| :--- | :--- | ---: | ---: | :--- |",
    ]
    for s in report["servers"]:
        lines.append(
            f"| `{s['name']}` ({s['label']}) | `{s['zig_version']}` | {s['binary_bytes']:,} B | {s['rss_mb']['peak']:.2f} MB | {s['notes']} |"
        )

    scen_names = [sc["name"] for sc in resolve_scenarios(cfg.get("suite", "micro"))]
    if is_ramp:
        for tool_key in ("oha", "wrk"):
            if (tool_key == "oha" and cfg.get("skip_oha")) or (tool_key == "wrk" and cfg["skip_wrk"]):
                continue
            lines.extend(["", f"## {tool_key.upper()} Ceiling Discovery Summary"])
            for scen in scen_names:
                if not any(s.get("ceilings", {}).get(tool_key, {}).get(scen) for s in report["servers"]):
                    continue
                lines.extend(["", f"### `{scen}`", ""])
                lines.extend([
                    "| Server | Peak RPS @ c | Zero-Err Max @ c | Peak MB/s | Sustain RPS (<=p99) | Breaking @ c | Stop Reason | Peak RSS |",
                    "| :--- | ---: | ---: | ---: | ---: | ---: | :--- | ---: |",
                ])
                for s in report["servers"]:
                    c = s.get("ceilings", {}).get(tool_key, {}).get(scen, {})
                    if not c:
                        continue
                    pipe_tag = f" p={c['peak_pipeline']}" if int(c.get("peak_pipeline", 1)) > 1 else ""
                    brk = f"c={c['breaking_at_c']}" if c.get("breaking_at_c") else "none"
                    lines.append(
                        f"| `{s['name']}` | **{c['peak_rps']:,.0f}** @ c={c['peak_at_c']}{pipe_tag} | "
                        f"{c['zero_err_max_rps']:,.0f} @ c={c['zero_err_at_c']} | {c['peak_bw_mb_s']:.1f} | "
                        f"{c['sustainable_rps']:,.0f} | {brk} | `{c['stop_reason']}` | {s['rss_mb']['peak']:.2f} MB |"
                    )
        lines.append("")
        return "\n".join(lines)

    for tool_key in ("oha", "wrk"):
        if tool_key == "oha" and cfg.get("skip_oha"):
            continue
        if tool_key == "wrk" and cfg["skip_wrk"]:
            continue
        lines.extend(["", f"## {tool_key.upper()} Results (Median RPS / MB/s / p99 ms / Errors)"])
        for scen in scen_names:
            if not any(s.get(tool_key, {}).get(scen) for s in report["servers"]):
                continue
            lines.extend(["", f"### `{scen}`", ""])
            header = "| Server | " + " | ".join(f"c={c} RPS (MB/s)" for c in concurrencies) + " | " + " | ".join(f"c={c} p99" for c in concurrencies) + " | Errs |"
            sep = "| :--- | " + " | ".join("---:" for _ in concurrencies) + " | " + " | ".join("---:" for _ in concurrencies) + " | ---: |"
            lines.extend([header, sep])
            for s in report["servers"]:
                s_data = s.get(tool_key, {}).get(scen, {})
                rps_cols = []
                lat_cols = []
                total_errs = 0
                for c in concurrencies:
                    entry = s_data.get(str(c), {})
                    rps_med = entry.get("rps_median", 0.0)
                    bw_med = entry.get("bw_mb_s_median", 0.0)
                    p99 = entry.get("median_run_latency_ms", {}).get("p99", 0.0)
                    total_errs += int(entry.get("errors_total", 0))
                    rps_cols.append(f"**{rps_med:,.0f}** ({bw_med:.1f} MB/s)")
                    lat_cols.append(f"{p99:.2f}ms")
                lines.append(f"| `{s['name']}` | " + " | ".join(rps_cols) + " | " + " | ".join(lat_cols) + f" | {total_errs} |")
    lines.append("")
    return "\n".join(lines)


def main() -> int:
    parser = argparse.ArgumentParser(description="Run reproducible HTTP Gateway benchmarks")
    parser.add_argument("--manifest", required=True, help="Path to servers.json manifest")
    parser.add_argument("--out", required=True, help="Output JSON report path")
    parser.add_argument("--markdown", help="Optional Markdown summary output path")
    parser.add_argument("--duration", type=int, default=8, help="Duration seconds per measured run")
    parser.add_argument("--warmup", type=int, default=2, help="Warmup seconds before each concurrency level")
    parser.add_argument("--runs", type=int, default=3, help="Measured runs per configuration")
    parser.add_argument("--concurrencies", default="64,256,1024", help="Comma-separated fixed concurrency levels")
    parser.add_argument("--ramp", action="store_true", help="Enable adaptive saturation / ceiling ramp")
    parser.add_argument("--ramp-start", type=int, default=16, help="Starting concurrency when --ramp is set")
    parser.add_argument("--ramp-max", type=int, default=16384, help="Hard concurrency cap when --ramp is set")
    parser.add_argument("--ramp-factor", type=float, default=2.0, help="Geometric multiplier per ramp step")
    parser.add_argument("--p99-limit-ms", type=float, default=100.0, help="p99 SLO ms for sustainable RPS metric")
    parser.add_argument("--error-rate-stop", type=float, default=0.01, help="Stop ramping when error rate exceeds threshold")
    parser.add_argument("--pipeline-ramp", default="", help="Comma-separated wrk pipeline depths to sweep (e.g. 8,16,32,64)")
    parser.add_argument("--client-threads", type=int, default=4, help="Client worker threads for wrk")
    parser.add_argument("--skip-oha", action="store_true", help="Skip oha runs")
    parser.add_argument("--skip-wrk", action="store_true", help="Skip wrk cross-check runs")
    parser.add_argument("--wrk-pipeline", type=int, default=1, help="HTTP/1.1 pipeline depth for wrk (1 = non-pipelined)")
    parser.add_argument("--suite", default="micro", choices=["micro", "business", "large", "all"], help="Benchmark workload tier")
    parser.add_argument("--only", default="", help="Comma-separated subset of server names to run")
    args = parser.parse_args()

    scenarios = resolve_scenarios(args.suite)
    if not args.skip_wrk and shutil.which("wrk") is None:
        print("[warn] wrk not found in PATH; auto-skipping wrk cross-check", file=sys.stderr, flush=True)
        args.skip_wrk = True

    nofile_soft, nofile_hard = raise_nofile_limit(65536)
    effective_max_c = min(args.ramp_max, max(args.ramp_start, nofile_soft // 3)) if nofile_soft > 0 else args.ramp_max
    manifest = json.loads(Path(args.manifest).read_text(encoding="utf-8"))
    concurrencies = [int(x.strip()) for x in args.concurrencies.split(",") if x.strip()]
    pipeline_ramp = [int(x.strip()) for x in args.pipeline_ramp.split(",") if x.strip()]
    only_set = {x.strip() for x in args.only.split(",") if x.strip()}

    servers = [s for s in manifest["servers"] if not only_set or s["name"] in only_set]
    if not servers:
        raise ValueError("No matching servers selected in manifest")

    env_info = collect_env_info(nofile_soft, nofile_hard)

    results = []
    for srv in servers:
        res = benchmark_server(
            srv=srv,
            expected=manifest["expected"],
            scenarios=scenarios,
            concurrencies=concurrencies,
            duration_s=args.duration,
            warmup_s=args.warmup,
            runs=args.runs,
            client_threads=args.client_threads,
            skip_oha=args.skip_oha,
            skip_wrk=args.skip_wrk,
            wrk_pipeline=args.wrk_pipeline,
            ramp=args.ramp,
            ramp_start=args.ramp_start,
            ramp_max=args.ramp_max,
            ramp_factor=args.ramp_factor,
            p99_limit_ms=args.p99_limit_ms,
            error_rate_stop=args.error_rate_stop,
            pipeline_ramp=pipeline_ramp or None,
            effective_max_c=effective_max_c,
        )
        results.append(res)

    report = {
        "timestamp": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
        "environment": env_info,
        "config": {
            "suite": args.suite,
            "duration_s": args.duration,
            "warmup_s": args.warmup,
            "runs": args.runs,
            "concurrencies": concurrencies,
            "ramp": args.ramp,
            "ramp_start": args.ramp_start,
            "ramp_max": args.ramp_max,
            "effective_max_c": effective_max_c,
            "ramp_factor": args.ramp_factor,
            "p99_limit_ms": args.p99_limit_ms,
            "error_rate_stop": args.error_rate_stop,
            "pipeline_ramp": pipeline_ramp,
            "client_threads": args.client_threads,
            "skip_oha": args.skip_oha,
            "skip_wrk": args.skip_wrk,
            "wrk_pipeline": args.wrk_pipeline,
        },
        "servers": results,
    }

    out_path = Path(args.out)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(report, indent=2), encoding="utf-8")

    md = render_markdown(report)
    if args.markdown:
        md_path = Path(args.markdown)
        md_path.parent.mkdir(parents=True, exist_ok=True)
        md_path.write_text(md, encoding="utf-8")
    print(md)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
