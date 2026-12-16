#!/usr/bin/env python3
"""Cross-platform 3-tier benchmark runner for CI (Linux io_uring/epoll, Windows RIO/IOCP, macOS kqueue)."""

from __future__ import annotations

import argparse
import json
import os
import platform
import shutil
import socket
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any


SCRIPT_DIR = Path(__file__).resolve().parent
RUN_BENCH = SCRIPT_DIR / "run_bench.py"
CONN_CEILING = SCRIPT_DIR / "conn_ceiling.py"


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return int(s.getsockname()[1])


def emit_notice(title: str, body: str) -> None:
    if os.environ.get("GITHUB_ACTIONS") == "true":
        clean = body.replace("%", "%25").replace("\r", "%0D").replace("\n", " | ")
        print(f"::notice title={title}::{clean}", flush=True)


def make_128k() -> str:
    return "0123456789abcdef" * 8192


def write_body_files(tmp: Path) -> tuple[Path, Path]:
    cats = ["compute", "storage", "network", "gateway"]
    items = []
    for idx in range(16):
        item_id = idx + 1
        items.append(
            {
                "active": (idx % 2) == 0,
                "category": cats[idx % 4],
                "id": item_id,
                "price_cents": 1000 + item_id * 125,
                "qty": (idx % 4) + 1,
                "sku": "SKU-BENCH-ITEM-0001",
                "title": "High-performance zray Gateway cloud compute instance unit",
            }
        )
    biz_post_path = tmp / "biz_submit_body.json"
    biz_post_path.write_text(
        json.dumps(
            {
                "customer_id": "cust-88412",
                "items": items,
                "note": "Cross-region failover capacity reservation batch for Gateway tier benchmarking",
                "order_id": "ord-20261215-0091",
            },
            separators=(",", ":"),
        ),
        encoding="utf-8",
    )
    large_post_path = tmp / "large_post_body.json"
    large_post_path.write_text(
        json.dumps({"data": make_128k()[:65536], "id": 987654}, separators=(",", ":")),
        encoding="utf-8",
    )
    return biz_post_path, large_post_path


def run_suite(
    manifest: Path,
    suite: str,
    out_json: Path,
    client_threads: int,
    concurrencies: str = "64,256",
    extra: list[str] | None = None,
) -> dict[str, Any]:
    cmd = [
        sys.executable,
        str(RUN_BENCH),
        "--manifest",
        str(manifest),
        "--suite",
        suite,
        "--concurrencies",
        concurrencies,
        "--duration",
        "4",
        "--warmup",
        "1",
        "--runs",
        "2",
        "--client-threads",
        str(client_threads),
        "--out",
        str(out_json),
    ]
    if extra:
        cmd.extend(extra)
    proc = subprocess.run(cmd, check=False)
    if proc.returncode != 0:
        raise RuntimeError(f"run_bench.py failed for suite={suite} extra={extra} (code={proc.returncode})")
    return json.loads(out_json.read_text(encoding="utf-8"))


def run_conn_ceiling_all(servers: list[dict[str, Any]], tmp: Path) -> dict[str, Any]:
    results: dict[str, Any] = {}
    for srv in servers:
        name = srv["name"]
        out_path = tmp / f"conn_{name}.json"
        cmd = [
            sys.executable,
            str(CONN_CEILING),
            "--bin",
            srv["bin"],
            "--port",
            str(srv["port"]),
            "--start",
            "1000",
            "--step-factor",
            "1.5",
            "--max-conns",
            "32768",
            "--max-rss-mb",
            "512",
            "--out",
            str(out_path),
        ]
        for a in srv.get("args", []):
            cmd.extend(["--server-arg", str(a)])
        proc = subprocess.run(cmd, check=False)
        if proc.returncode != 0:
            raise RuntimeError(f"conn_ceiling.py failed for {name} (code={proc.returncode})")
        results[name] = json.loads(out_path.read_text(encoding="utf-8"))
    return results


def collect_tier_errors(data: dict[str, Any]) -> list[str]:
    failures: list[str] = []
    for srv in data.get("servers", []):
        name = srv["name"]
        for tool in ("oha", "wrk"):
            tool_map = srv.get(tool, {})
            if not isinstance(tool_map, dict):
                continue
            for route, concs_map in tool_map.items():
                if not isinstance(concs_map, dict):
                    continue
                for conc, entry in concs_map.items():
                    if not isinstance(entry, dict):
                        continue
                    errs = int(entry.get("errors_total", 0))
                    if errs > 0:
                        failures.append(f"{name}/{tool}/{route}/c={conc}: errors_total={errs}")
    return failures


def collect_ceiling_zero_err_failures(data: dict[str, Any], suite_name: str) -> list[str]:
    failures: list[str] = []
    for srv in data.get("servers", []):
        name = srv["name"]
        for tool, scen_map in srv.get("ceilings", {}).items():
            for route, ceil in scen_map.items():
                if float(ceil.get("zero_err_max_rps", 0.0)) <= 0.0:
                    failures.append(f"{suite_name}/{name}/{tool}/{route}: zero_err_max_rps == 0")
    return failures


def collect_tier_rss_failures(data: dict[str, Any], max_rss_mb: float = 256.0) -> list[str]:
    failures: list[str] = []
    for srv in data.get("servers", []):
        name = str(srv.get("name", ""))
        if not name.startswith("zray_"):
            continue
        peak_mb = float(srv.get("rss_mb", {}).get("peak", 0.0))
        if peak_mb > max_rss_mb:
            failures.append(f"{name}: peak_rss_mb={peak_mb:.2f} > {max_rss_mb:.2f}")
    return failures


def summarize_tier(title: str, data: dict[str, Any], tool: str, routes: list[str], conc: str) -> list[str]:
    lines = [
        f"### {title} (`{tool}`, `c={conc}`)",
        "",
        "| Backend / Server | " + " | ".join(f"`{r}` RPS (MB/s, p99)" for r in routes) + " | Peak RSS | Errs |",
        "| :--- | " + " | ".join("---:" for _ in routes) + " | ---: | ---: |",
    ]
    notice_parts: list[str] = []
    for srv in data.get("servers", []):
        name = srv["name"]
        rss = srv.get("rss_mb", {}).get("peak", 0.0)
        tool_map = srv.get(tool, {})
        cols = []
        tot_err = 0
        route_snippets = []
        for r in routes:
            entry = tool_map.get(r, {}).get(conc, {})
            rps = entry.get("rps_median", 0.0)
            bw = entry.get("bw_mb_s_median", 0.0)
            p99 = entry.get("median_run_latency_ms", {}).get("p99", 0.0)
            errs = int(entry.get("errors_total", 0))
            tot_err += errs
            cols.append(f"**{rps:,.0f}** ({bw:.1f} MB/s, {p99:.2f}ms)")
            route_snippets.append(f"{r}={rps:,.0f}({bw:.0f}MB/s,p99={p99:.2f}ms)")
        lines.append(f"| `{name}` | " + " | ".join(cols) + f" | {rss:.2f} MB | {tot_err} |")
        notice_parts.append(f"{name}: " + ", ".join(route_snippets) + f", RSS={rss:.2f}MB, errs={tot_err}")
    lines.append("")
    emit_notice(title, " ; ".join(notice_parts))
    return lines


def summarize_ceiling_tier(title: str, data: dict[str, Any], tool: str, routes: list[str]) -> list[str]:
    lines = [
        f"### {title} Ceiling (`{tool}` adaptive ramp)",
        "",
        "| Backend / Server | " + " | ".join(f"`{r}` Peak (0-Err Max, MB/s, Stop)" for r in routes) + " | Peak RSS |",
        "| :--- | " + " | ".join("---:" for _ in routes) + " | ---: |",
    ]
    notice_parts: list[str] = []
    for srv in data.get("servers", []):
        name = srv["name"]
        rss = srv.get("rss_mb", {}).get("peak", 0.0)
        c_map = srv.get("ceilings", {}).get(tool, {})
        cols = []
        snippets = []
        for r in routes:
            c = c_map.get(r, {})
            pk = c.get("peak_rps", 0.0)
            pk_c = c.get("peak_at_c", 0)
            pk_p = int(c.get("peak_pipeline", 1))
            ze = c.get("zero_err_max_rps", 0.0)
            ze_c = c.get("zero_err_at_c", 0)
            bw = c.get("peak_bw_mb_s", 0.0)
            reason = c.get("stop_reason", "n/a")
            ptag = f"/p={pk_p}" if pk_p > 1 else ""
            cols.append(f"**{pk:,.0f}**@c={pk_c}{ptag} (0err={ze:,.0f}@c={ze_c}, {bw:.0f}MB/s, `{reason}`)")
            snippets.append(f"{r}={pk:,.0f}@c={pk_c}{ptag}(0err={ze:,.0f},{bw:.0f}MB/s,{reason})")
        lines.append(f"| `{name}` | " + " | ".join(cols) + f" | {rss:.2f} MB |")
        notice_parts.append(f"{name}: " + ", ".join(snippets) + f", RSS={rss:.2f}MB")
    lines.append("")
    emit_notice(title, " ; ".join(notice_parts))
    return lines


def summarize_conn_ceiling(title: str, conn_map: dict[str, Any]) -> list[str]:
    lines = [
        f"### {title} Connection Capacity Ceiling",
        "",
        "| Backend / Server | Max Verified Conns | Peak RSS | KB / Conn | Stop Reason |",
        "| :--- | ---: | ---: | ---: | :--- |",
    ]
    notice_parts: list[str] = []
    for name, c in conn_map.items():
        lines.append(
            f"| `{name}` | **{c['max_live_conns']:,}** | {c['peak_rss_mb']:.2f} MB | {c['kb_per_conn']:.2f} KB | `{c['stop_reason']}` |"
        )
        notice_parts.append(f"{name}: max_conns={c['max_live_conns']:,}, RSS={c['peak_rss_mb']:.2f}MB ({c['kb_per_conn']:.2f}KB/conn), reason={c['stop_reason']}")
    lines.append("")
    emit_notice(title, " ; ".join(notice_parts))
    return lines


def main() -> int:
    parser = argparse.ArgumentParser(description="Run cross-platform 3-tier CI benchmarks (ceiling or fixed)")
    parser.add_argument("--reactor", required=True, help="Path to zray_reactor executable")
    parser.add_argument("--baseline", required=True, help="Path to zig_std_baseline executable")
    parser.add_argument("--out-json", required=True, help="Combined JSON output path")
    parser.add_argument("--out-md", required=True, help="Markdown summary output path")
    parser.add_argument("--workers", type=int, default=0, help="Worker count for zray_reactor (0 = adaptive 2/3 cores)")
    parser.add_argument("--mode", default="ceiling", choices=["ceiling", "fixed"], help="Benchmark mode: adaptive ceiling discovery vs fixed points")
    args = parser.parse_args()

    cpus = os.cpu_count() or 4
    workers = args.workers if args.workers > 0 else max(2, (cpus * 2) // 3)
    client_threads = max(2, cpus - workers)

    sys_name = platform.system()
    if sys_name == "Linux":
        backends = ["io_uring", "epoll"]
    elif sys_name == "Windows":
        backends = ["rio", "iocp"]
    else:
        backends = ["kqueue"]

    with tempfile.TemporaryDirectory(prefix="zray_ci_bench_") as td:
        tmp = Path(td)
        biz_post_file, large_post_file = write_body_files(tmp)

        servers = []
        for b in backends:
            p = free_port()
            servers.append(
                {
                    "name": f"zray_{b}",
                    "label": f"zray Gateway ({b})",
                    "port": p,
                    "bin": str(Path(args.reactor).resolve()),
                    "args": [f"--workers={workers}", f"--backend={b}", f"--port={p}"],
                    "zig_version": "0.17.1",
                }
            )

        std_port = free_port()
        servers.append(
            {
                "name": "zig_std",
                "label": "Zig std.http.Server",
                "port": std_port,
                "bin": str(Path(args.baseline).resolve()),
                "args": [f"--port={std_port}"],
                "zig_version": "0.17.1",
            }
        )

        manifest = {
            "expected": {
                "plaintext": '"Hello, World!"',
                "json_get": '{"message":"Hello, World!"}',
                "json_post_body": '{"count":42,"message":"zray"}',
                "json_post_response": '{"count":42,"message":"zray"}',
                "biz_post_body_file": str(biz_post_file),
                "large_post_body_file": str(large_post_file),
            },
            "servers": servers,
        }
        manifest_path = tmp / "manifest.json"
        manifest_path.write_text(json.dumps(manifest, indent=2), encoding="utf-8")

        has_wrk = shutil.which("wrk") is not None
        runner_tag = f"{sys_name}-{platform.machine()}"

        if args.mode == "ceiling":
            micro = run_suite(
                manifest_path,
                "micro",
                tmp / "micro.json",
                client_threads,
                extra=["--ramp", "--ramp-start", "32", "--ramp-factor", "2", "--skip-wrk"],
            )
            business = run_suite(
                manifest_path,
                "business",
                tmp / "business.json",
                client_threads,
                extra=["--ramp", "--ramp-start", "16", "--ramp-factor", "2", "--skip-wrk"],
            )
            large = run_suite(
                manifest_path,
                "large",
                tmp / "large.json",
                client_threads,
                extra=["--ramp", "--ramp-start", "8", "--ramp-factor", "2", "--skip-wrk"],
            )
            pipe_ramp: dict[str, Any] | None = None
            if has_wrk:
                pipe_ramp = run_suite(
                    manifest_path,
                    "micro",
                    tmp / "pipe_ramp.json",
                    client_threads,
                    extra=["--ramp", "--ramp-start", "32", "--ramp-factor", "2", "--pipeline-ramp", "8,16,32,64", "--skip-oha"],
                )
            conn_ceil = run_conn_ceiling_all(servers, tmp)

            env = micro["environment"]
            md_lines = [
                f"## Cross-Platform Gateway Ceiling Benchmark (`{sys_name} / {platform.machine()}`)",
                "",
                f"- **CPU**: `{env['cpu_brand']}` (`{env['ncpu']}` cores: `{workers}` server workers / `{client_threads}` client threads, `{env['ram_gb']} GB` RAM)",
                f"- **OS**: `{env['os']}` | `nofile={env['nofile']}` | **Tools**: `{env['oha_version']}` | `{env['wrk_version']}`",
                "",
            ]
            md_lines.extend(summarize_ceiling_tier(f"{runner_tag} Micro", micro, "oha", ["plaintext", "json_post"]))
            if pipe_ramp is not None:
                md_lines.extend(summarize_ceiling_tier(f"{runner_tag} PipeSweep", pipe_ramp, "wrk", ["plaintext"]))
            md_lines.extend(summarize_ceiling_tier(f"{runner_tag} Business", business, "oha", ["biz_get", "biz_post"]))
            md_lines.extend(summarize_ceiling_tier(f"{runner_tag} Large", large, "oha", ["large_get", "large_post"]))
            md_lines.extend(summarize_conn_ceiling(f"{runner_tag} Conns", conn_ceil))

            combined: dict[str, Any] = {
                "mode": "ceiling",
                "platform": sys_name,
                "arch": platform.machine(),
                "workers": workers,
                "client_threads": client_threads,
                "backends": backends,
                "micro": micro,
                "business": business,
                "large": large,
                "pipe_ramp": pipe_ramp,
                "conn_ceiling": conn_ceil,
            }
            suites_to_check = (("micro", micro), ("business", business), ("large", large), ("pipe_ramp", pipe_ramp))
        else:
            micro = run_suite(manifest_path, "micro", tmp / "micro.json", client_threads, concurrencies="64,256")
            business = run_suite(manifest_path, "business", tmp / "business.json", client_threads, concurrencies="64,256")
            large = run_suite(manifest_path, "large", tmp / "large.json", client_threads, concurrencies="16,64")
            pipe16: dict[str, Any] | None = None
            if has_wrk:
                pipe16 = run_suite(
                    manifest_path,
                    "micro",
                    tmp / "pipe16.json",
                    client_threads,
                    concurrencies="64,256",
                    extra=["--skip-oha", "--wrk-pipeline", "16"],
                )
            env = micro["environment"]
            md_lines = [
                f"## Cross-Platform Reactor Benchmark (`{sys_name} / {platform.machine()}`)",
                "",
                f"- **CPU**: `{env['cpu_brand']}` (`{env['ncpu']}` cores, `{env['ram_gb']} GB` RAM)",
                f"- **OS**: `{env['os']}` | **Tools**: `{env['oha_version']}` | `{env['wrk_version']}`",
                "",
            ]
            md_lines.extend(summarize_tier(f"{runner_tag} Micro", micro, "oha", ["plaintext", "json_post"], "64"))
            if pipe16 is not None:
                md_lines.extend(summarize_tier(f"{runner_tag} Pipe16", pipe16, "wrk", ["plaintext"], "256"))
            md_lines.extend(summarize_tier(f"{runner_tag} Business", business, "oha", ["biz_get", "biz_post"], "64"))
            md_lines.extend(summarize_tier(f"{runner_tag} Large", large, "oha", ["large_get", "large_post"], "64"))
            if has_wrk:
                md_lines.extend(summarize_tier(f"{runner_tag} Large (wrk)", large, "wrk", ["large_get", "large_post"], "64"))

            combined = {
                "mode": "fixed",
                "platform": sys_name,
                "arch": platform.machine(),
                "backends": backends,
                "micro": micro,
                "business": business,
                "large": large,
                "pipe16": pipe16,
            }
            suites_to_check = (("micro", micro), ("business", business), ("large", large), ("pipe16", pipe16))

        md_text = "\n".join(md_lines)
        out_md = Path(args.out_md)
        out_md.parent.mkdir(parents=True, exist_ok=True)
        out_md.write_text(md_text, encoding="utf-8")

        step_summary = os.environ.get("GITHUB_STEP_SUMMARY")
        if step_summary:
            with open(step_summary, "a", encoding="utf-8") as fh:
                fh.write("\n" + md_text + "\n")

        out_json = Path(args.out_json)
        out_json.parent.mkdir(parents=True, exist_ok=True)
        out_json.write_text(json.dumps(combined, indent=2), encoding="utf-8")
        print(md_text, flush=True)

        err_failures: list[str] = []
        rss_failures: list[str] = []
        for suite_name, suite_data in suites_to_check:
            if suite_data is None:
                continue
            if args.mode == "ceiling":
                err_failures.extend(collect_ceiling_zero_err_failures(suite_data, suite_name))
            else:
                err_failures.extend(collect_tier_errors(suite_data))
            rss_failures.extend([f"{suite_name}/{item}" for item in collect_tier_rss_failures(suite_data)])
        if err_failures:
            raise RuntimeError("CI benchmark observed ceiling/error failures: " + "; ".join(err_failures))
        if rss_failures:
            raise RuntimeError("CI benchmark exceeded zray RSS budget: " + "; ".join(rss_failures))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
