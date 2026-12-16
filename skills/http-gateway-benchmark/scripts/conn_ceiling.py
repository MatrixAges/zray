#!/usr/bin/env python3
"""Cross-platform connection capacity ceiling prober (ramping live Keep-Alive connections until failure or guard limit)."""

from __future__ import annotations

import argparse
import errno
import json
import os
import platform
import socket
import subprocess
import sys
import time
from pathlib import Path
from typing import Any

try:
    import resource
except ImportError:
    resource = None  # type: ignore[assignment]


REQ_PING = b"GET /plaintext HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: keep-alive\r\n\r\n"


def raise_nofile(target: int = 131072) -> tuple[int, int]:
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


def sample_rss_kb(pid: int) -> int:
    sys_name = platform.system()
    try:
        if sys_name == "Linux":
            for line in Path(f"/proc/{pid}/status").read_text(encoding="utf-8", errors="ignore").splitlines():
                if line.startswith("VmRSS:"):
                    return int(line.split()[1])
        elif sys_name == "Windows":
            out = subprocess.check_output(
                ["tasklist", "/FI", f"PID eq {pid}", "/FO", "CSV", "/NH"],
                text=True,
                stderr=subprocess.DEVNULL,
            ).strip()
            if out and "," in out:
                digits = "".join(ch for ch in out.splitlines()[0].split('","')[-1] if ch.isdigit())
                if digits:
                    return int(digits)
        else:
            out = subprocess.check_output(["ps", "-o", "rss=", "-p", str(pid)], text=True, stderr=subprocess.DEVNULL).strip()
            if out:
                return int(out.splitlines()[0].strip())
    except Exception:
        return 0
    return 0


def wait_port_ready(host: str, port: int, proc: subprocess.Popen[bytes] | None, timeout_s: float = 10.0) -> None:
    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        if proc is not None and proc.poll() is not None:
            stderr = proc.stderr.read().decode("utf-8", errors="replace") if proc.stderr else ""
            raise RuntimeError(f"Server exited early (rc={proc.returncode}): {stderr}")
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
            sock.settimeout(0.2)
            if sock.connect_ex((host, port)) == 0:
                return
        time.sleep(0.05)
    raise RuntimeError(f"Timed out waiting for {host}:{port}")


def stop_server(proc: subprocess.Popen[bytes]) -> None:
    if proc.poll() is not None:
        return
    proc.terminate()
    try:
        proc.wait(timeout=5)
    except subprocess.TimeoutExpired:
        proc.kill()
        proc.wait(timeout=5)


def send_ping(sock: socket.socket) -> bool:
    try:
        sock.settimeout(3.0)
        sock.sendall(REQ_PING)
        buf = bytearray()
        while True:
            hdr_end = buf.find(b"\r\n\r\n")
            if hdr_end != -1:
                head = bytes(buf[:hdr_end]).decode("ascii", errors="replace")
                if "200 OK" not in head:
                    return False
                clen = 0
                for line in head.split("\r\n")[1:]:
                    if line.lower().startswith("content-length:"):
                        clen = int(line.split(":", 1)[1].strip())
                if len(buf) >= hdr_end + 4 + clen:
                    return True
            chunk = sock.recv(4096)
            if not chunk:
                return False
            buf.extend(chunk)
    except Exception:
        return False


def classify_error(exc: BaseException) -> str:
    err_no = getattr(exc, "errno", None)
    if err_no in (errno.EMFILE, errno.ENFILE, errno.EADDRNOTAVAIL, errno.ENOBUFS):
        return "client_emfile_or_ports"
    return "server_limit_or_reset"


def probe_ceiling(
    host: str,
    port: int,
    pid: int | None,
    start: int,
    step_factor: float,
    max_conns: int,
    max_rss_mb: float,
    nofile_soft: int,
) -> dict[str, Any]:
    client_fd_cap = max(start, nofile_soft - 256) if nofile_soft > 256 else max_conns
    effective_cap = min(max_conns, client_fd_cap)

    live: list[socket.socket] = []
    waves: list[dict[str, Any]] = []
    peak_rss_mb = 0.0
    max_verified = 0
    stop_reason = "max_cap_reached"
    target = max(1, start)

    try:
        while True:
            t0 = time.monotonic()
            failures = 0
            last_fail_kind = ""
            need = max(0, target - len(live))
            batch_target = len(live) + need

            for _ in range(need):
                try:
                    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
                    sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                    sock.settimeout(3.0)
                    sock.connect((host, port))
                    if send_ping(sock):
                        live.append(sock)
                    else:
                        sock.close()
                        failures += 1
                        last_fail_kind = "handshake_failed"
                except BaseException as exc:
                    failures += 1
                    last_fail_kind = classify_error(exc)
                    try:
                        sock.close()  # type: ignore[possibly-undefined]
                    except Exception:
                        pass
                if failures >= 25 and failures > max(5, int(need * 0.05)):
                    break

            # Liveness sweep across sample of held connections (first 64 + last 64)
            liveness_fails = 0
            sample_indices = list(range(min(64, len(live))))
            if len(live) > 64:
                sample_indices.extend(range(max(64, len(live) - 64), len(live)))
            for idx in sample_indices:
                if not send_ping(live[idx]):
                    liveness_fails += 1

            elapsed_ms = round((time.monotonic() - t0) * 1000.0, 2)
            rss_kb = sample_rss_kb(pid) if pid else 0
            rss_mb = round(rss_kb / 1024.0, 2)
            peak_rss_mb = max(peak_rss_mb, rss_mb)
            kb_per_conn = round(rss_kb / len(live), 2) if (rss_kb > 0 and live) else 0.0

            waves.append(
                {
                    "target": batch_target,
                    "live_conns": len(live),
                    "connect_failures": failures,
                    "liveness_failures": liveness_fails,
                    "connect_ms": elapsed_ms,
                    "rss_mb": rss_mb,
                    "kb_per_conn": kb_per_conn,
                }
            )
            print(
                f"[conn_ceiling] target={batch_target} live={len(live)} fails={failures} live_fails={liveness_fails} rss={rss_mb:.2f}MB ({kb_per_conn:.2f}KB/conn)",
                file=sys.stderr,
                flush=True,
            )

            fail_rate = failures / max(1, need)
            if fail_rate > 0.02 or failures >= 25:
                stop_reason = last_fail_kind or "connect_failures"
                break
            if liveness_fails > max(2, int(len(sample_indices) * 0.05)):
                stop_reason = "liveness_dropped"
                break

            max_verified = len(live)
            if peak_rss_mb > max_rss_mb:
                stop_reason = "rss_guard"
                break

            next_target = int(round(target * step_factor))
            if next_target <= target:
                next_target = target + max(1, start)
            if target >= effective_cap:
                stop_reason = "client_os_fd_limit" if effective_cap < max_conns else "max_cap_reached"
                break
            target = min(next_target, effective_cap)
    finally:
        for sock in live:
            try:
                sock.close()
            except Exception:
                pass

    last_kb_per_conn = waves[-1]["kb_per_conn"] if waves else 0.0
    return {
        "max_live_conns": max_verified,
        "peak_rss_mb": round(peak_rss_mb, 2),
        "kb_per_conn": last_kb_per_conn,
        "stop_reason": stop_reason,
        "effective_cap": effective_cap,
        "waves": waves,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Probe maximum concurrent live Keep-Alive connections and memory per connection")
    parser.add_argument("--bin", default="", help="Path to server binary (optional if --skip-start)")
    parser.add_argument("--server-arg", action="append", default=[], help="Argument passed to server binary (repeatable)")
    parser.add_argument("--host", default="127.0.0.1", help="Target host")
    parser.add_argument("--port", type=int, required=True, help="Target port")
    parser.add_argument("--start", type=int, default=1000, help="Initial concurrent connections wave")
    parser.add_argument("--step-factor", type=float, default=1.5, help="Geometric growth multiplier per wave")
    parser.add_argument("--max-conns", type=int, default=65536, help="Hard safety connection cap")
    parser.add_argument("--max-rss-mb", type=float, default=2048.0, help="Stop if server RSS exceeds this MB threshold")
    parser.add_argument("--skip-start", action="store_true", help="Probe already-running server instead of launching --bin")
    parser.add_argument("--out", required=True, help="JSON output report path")
    args = parser.parse_args()

    nofile_soft, nofile_hard = raise_nofile(max(131072, args.max_conns + 1024))
    proc: subprocess.Popen[bytes] | None = None
    try:
        if not args.skip_start:
            if not args.bin:
                raise ValueError("--bin is required unless --skip-start is set")
            proc = subprocess.Popen([args.bin, *args.server_arg], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            wait_port_ready(args.host, args.port, proc)
        else:
            wait_port_ready(args.host, args.port, None)

        res = probe_ceiling(
            host=args.host,
            port=args.port,
            pid=proc.pid if proc is not None else None,
            start=args.start,
            step_factor=args.step_factor,
            max_conns=args.max_conns,
            max_rss_mb=args.max_rss_mb,
            nofile_soft=nofile_soft,
        )
        res["nofile"] = f"{nofile_soft}/{nofile_hard}"
        out_path = Path(args.out)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        out_path.write_text(json.dumps(res, indent=2), encoding="utf-8")
        print(
            f"[conn_ceiling] max_live_conns={res['max_live_conns']} peak_rss={res['peak_rss_mb']:.2f}MB "
            f"kb_per_conn={res['kb_per_conn']:.2f} stop_reason={res['stop_reason']}",
            flush=True,
        )
        return 0 if res["max_live_conns"] > 0 else 1
    finally:
        if proc is not None:
            stop_server(proc)


if __name__ == "__main__":
    raise SystemExit(main())
