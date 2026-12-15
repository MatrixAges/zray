#!/usr/bin/env python3
"""Reproducible HTTP Gateway benchmark runner using oha + wrk."""

from __future__ import annotations

import argparse
import json
import os
import platform
import re
import resource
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


def raise_nofile_limit(target: int = 16384) -> tuple[int, int]:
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


def verify_endpoints(host: str, port: int, expected: dict[str, str]) -> dict[str, Any]:
    base = f"http://{host}:{port}"
    checks: dict[str, Any] = {}

    for key, path in (("plaintext", "/plaintext"), ("json_get", "/json")):
        req = urllib.request.Request(f"{base}{path}", method="GET")
        with urllib.request.urlopen(req, timeout=5) as resp:
            body = resp.read().decode("utf-8")
            ctype = resp.headers.get("Content-Type", "")
            if resp.status != 200:
                raise RuntimeError(f"{base}{path} returned HTTP {resp.status}")
            if body != expected[key]:
                raise RuntimeError(f"{base}{path} body mismatch: got {body!r}, expected {expected[key]!r}")
            checks[key] = {"status": resp.status, "content_type": ctype, "bytes": len(body.encode("utf-8"))}

    post_data = expected["json_post_body"].encode("utf-8")
    post_req = urllib.request.Request(
        f"{base}/echo",
        data=post_data,
        method="POST",
        headers={"Content-Type": "application/json"},
    )
    with urllib.request.urlopen(post_req, timeout=5) as resp:
        body = resp.read().decode("utf-8")
        ctype = resp.headers.get("Content-Type", "")
        if resp.status != 200:
            raise RuntimeError(f"{base}/echo returned HTTP {resp.status}")
        if body != expected["json_post_response"]:
            raise RuntimeError(f"{base}/echo body mismatch: got {body!r}, expected {expected['json_post_response']!r}")
        checks["json_post"] = {"status": resp.status, "content_type": ctype, "bytes": len(body.encode("utf-8"))}

    return checks


def sample_rss_kb(pid: int, stop_event: threading.Event, samples: list[int]) -> None:
    while not stop_event.is_set():
        try:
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
    if body is not None:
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

    return {
        "rps": float(summary.get("requestsPerSec", 0.0)),
        "total_reqs": total_ok + total_errs,
        "ok_200": total_ok,
        "errors": total_errs,
        "deadline_aborts": deadline_aborts,
        "error_detail": err_dist,
        "status_detail": status_dist,
        "latency_ms": {
            "avg": float(summary.get("average", 0.0)) * 1000.0,
            "p50": float(pct.get("p50", 0.0)) * 1000.0,
            "p95": float(pct.get("p95", 0.0)) * 1000.0,
            "p99": float(pct.get("p99", 0.0)) * 1000.0,
            "p99_9": float(pct.get("p99.9", pct.get("p99_9", 0.0))) * 1000.0,
            "max": float(summary.get("slowest", 0.0)) * 1000.0,
        },
        "size_per_sec_bytes": float(summary.get("sizePerSec", 0.0)),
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
        "errors_total": sum(r["errors"] for r in runs),
        "median_run_latency_ms": med_run["latency_ms"],
        "runs": runs,
    }


def benchmark_server(
    srv: dict[str, Any],
    expected: dict[str, str],
    concurrencies: list[int],
    duration_s: int,
    warmup_s: int,
    runs: int,
    client_threads: int,
    skip_oha: bool,
    skip_wrk: bool,
    wrk_pipeline: int,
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
    lua_path: str | None = None

    try:
        wait_port_ready(host, port, proc)
        verify = verify_endpoints(host, port, expected)

        rss_thread = threading.Thread(target=sample_rss_kb, args=(proc.pid, stop_rss, rss_samples), daemon=True)
        rss_thread.start()

        scenarios = [
            ("plaintext", "/plaintext", "GET", None, None),
            ("json_get", "/json", "GET", None, None),
            ("json_post", "/echo", "POST", expected["json_post_body"], "application/json"),
        ]

        oha_results: dict[str, dict[str, Any]] = {}
        if not skip_oha:
            for scen_name, path, method, body, ctype in scenarios:
                url = f"http://{host}:{port}{path}"
                scen_map: dict[str, Any] = {}
                for conc in concurrencies:
                    print(f"[{srv['name']}] oha {scen_name} c={conc}: warmup {warmup_s}s + {runs}x{duration_s}s", file=sys.stderr, flush=True)
                    if warmup_s > 0:
                        _ = run_oha_once(url, conc, warmup_s, method=method, body=body, content_type=ctype)
                    trial_list = []
                    for _ in range(runs):
                        trial_list.append(run_oha_once(url, conc, duration_s, method=method, body=body, content_type=ctype))
                    scen_map[str(conc)] = aggregate_runs(trial_list)
                oha_results[scen_name] = scen_map

        wrk_results: dict[str, dict[str, Any]] = {}
        if not skip_wrk:
            if wrk_pipeline > 1:
                import tempfile
                fd, lua_path = tempfile.mkstemp(prefix="wrk_pipe_", suffix=".lua")
                with os.fdopen(fd, "w", encoding="utf-8") as fh:
                    fh.write(
                        "function init(args)\n"
                        "  local r = {}\n"
                        f"  for i = 1, {wrk_pipeline} do\n"
                        "    r[i] = wrk.format()\n"
                        "  end\n"
                        "  req = table.concat(r)\n"
                        "end\n"
                        "function request()\n"
                        "  return req\n"
                        "end\n"
                    )
            wrk_scenarios = (("plaintext", "/plaintext"),) if wrk_pipeline > 1 else (("plaintext", "/plaintext"), ("json_get", "/json"))
            for scen_name, path in wrk_scenarios:
                url = f"http://{host}:{port}{path}"
                scen_map = {}
                for conc in concurrencies:
                    print(f"[{srv['name']}] wrk {scen_name} pipe={wrk_pipeline} t={client_threads} c={conc} d={duration_s}s", file=sys.stderr, flush=True)
                    if warmup_s > 0:
                        _ = run_wrk_once(url, client_threads, conc, warmup_s, wrk_pipeline, lua_path)
                    trial_list = []
                    for _ in range(runs):
                        trial_list.append(run_wrk_once(url, client_threads, conc, duration_s, wrk_pipeline, lua_path))
                    scen_map[str(conc)] = aggregate_runs(trial_list)
                wrk_results[scen_name] = scen_map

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
        }
    finally:
        if lua_path and os.path.exists(lua_path):
            os.unlink(lua_path)
        stop_rss.set()
        if rss_thread is not None:
            rss_thread.join(timeout=2)
        stop_server(proc)
        time.sleep(0.25)


def render_markdown(report: dict[str, Any]) -> str:
    env = report["environment"]
    concurrencies = report["config"]["concurrencies"]
    lines: list[str] = [
        "# HTTP Gateway Benchmark Summary",
        "",
        f"- **Timestamp**: `{report['timestamp']}`",
        f"- **CPU**: `{env['cpu_brand']}` (`{env['ncpu']}` cores, `{env['ram_gb']} GB` RAM)",
        f"- **OS**: `{env['os']}` | `somaxconn={env['somaxconn']}` | `nofile={env['nofile']}` | `loadavg={env['loadavg']}`",
        f"- **Load Tools**: `{env['oha_version']}` | `{env['wrk_version']}`",
        f"- **Protocol**: warmup `{report['config']['warmup_s']}s`, `{report['config']['runs']}x{report['config']['duration_s']}s`, concurrencies `{concurrencies}`, client threads `{report['config']['client_threads']}`",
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

    for tool_key, scen_list in (("oha", ("plaintext", "json_get", "json_post")), ("wrk", ("plaintext", "json_get"))):
        if tool_key == "oha" and report["config"].get("skip_oha"):
            continue
        if tool_key == "wrk" and report["config"]["skip_wrk"]:
            continue
        lines.extend(["", f"## {tool_key.upper()} Results (Median RPS / p99 ms / Errors)"])
        for scen in scen_list:
            if not any(s.get(tool_key, {}).get(scen) for s in report["servers"]):
                continue
            lines.extend(["", f"### `{scen}`", ""])
            header = "| Server | " + " | ".join(f"c={c} RPS (min–max)" for c in concurrencies) + " | " + " | ".join(f"c={c} p99" for c in concurrencies) + " | Errs |"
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
                    rps_min = entry.get("rps_min", 0.0)
                    rps_max = entry.get("rps_max", 0.0)
                    p99 = entry.get("median_run_latency_ms", {}).get("p99", 0.0)
                    total_errs += int(entry.get("errors_total", 0))
                    rps_cols.append(f"**{rps_med:,.0f}** ({rps_min:,.0f}–{rps_max:,.0f})")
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
    parser.add_argument("--concurrencies", default="64,256,1024", help="Comma-separated concurrency levels")
    parser.add_argument("--client-threads", type=int, default=4, help="Client worker threads for wrk")
    parser.add_argument("--skip-oha", action="store_true", help="Skip oha runs")
    parser.add_argument("--skip-wrk", action="store_true", help="Skip wrk cross-check runs")
    parser.add_argument("--wrk-pipeline", type=int, default=1, help="HTTP/1.1 pipeline depth for wrk (1 = non-pipelined)")
    parser.add_argument("--only", default="", help="Comma-separated subset of server names to run")
    args = parser.parse_args()

    nofile_soft, nofile_hard = raise_nofile_limit(16384)
    manifest = json.loads(Path(args.manifest).read_text(encoding="utf-8"))
    concurrencies = [int(x.strip()) for x in args.concurrencies.split(",") if x.strip()]
    only_set = {x.strip() for x in args.only.split(",") if x.strip()}

    servers = [s for s in manifest["servers"] if not only_set or s["name"] in only_set]
    if not servers:
        raise ValueError("No matching servers selected in manifest")

    mem_bytes = int(get_sysctl("hw.memsize")) if get_sysctl("hw.memsize").isdigit() else 0
    env_info = {
        "cpu_brand": get_sysctl("machdep.cpu.brand_string"),
        "ncpu": get_sysctl("hw.ncpu"),
        "ram_gb": round(mem_bytes / (1024**3), 2),
        "os": f"{platform.system()} {platform.mac_ver()[0]} ({platform.machine()})",
        "somaxconn": get_sysctl("kern.ipc.somaxconn"),
        "nofile": f"{nofile_soft}/{nofile_hard}",
        "loadavg": " ".join(f"{x:.2f}" for x in os.getloadavg()),
        "oha_version": get_tool_version(["oha", "-V"]),
        "wrk_version": get_tool_version(["wrk", "--version"]),
    }

    results = []
    for srv in servers:
        res = benchmark_server(
            srv=srv,
            expected=manifest["expected"],
            concurrencies=concurrencies,
            duration_s=args.duration,
            warmup_s=args.warmup,
            runs=args.runs,
            client_threads=args.client_threads,
            skip_oha=args.skip_oha,
            skip_wrk=args.skip_wrk,
            wrk_pipeline=args.wrk_pipeline,
        )
        results.append(res)

    report = {
        "timestamp": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
        "environment": env_info,
        "config": {
            "duration_s": args.duration,
            "warmup_s": args.warmup,
            "runs": args.runs,
            "concurrencies": concurrencies,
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
