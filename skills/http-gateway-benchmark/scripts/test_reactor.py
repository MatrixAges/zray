#!/usr/bin/env python3
"""Cross-platform functional, edge-case, and SHA-256 parity tests for zray_reactor."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import platform
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

from protocol_checks import PROTOCOL_TESTS


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return int(s.getsockname()[1])


def free_udp_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.bind(("127.0.0.1", 0))
        return int(s.getsockname()[1])


def make_128k() -> str:
    return "0123456789abcdef" * 8192


def build_payloads() -> dict[str, bytes]:
    items = []
    cats = ["compute", "storage", "network", "gateway"]
    for idx in range(32):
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
    biz_submit = {
        "customer_id": "cust-88412",
        "items": items[:16],
        "note": "Cross-region failover capacity reservation batch for Gateway tier benchmarking",
        "order_id": "ord-20261215-0091",
    }
    large_post = {
        "data": make_128k()[:65536],
        "id": 987654,
    }
    return {
        "echo": b'{"count":42,"message":"zray"}',
        "biz_submit": json.dumps(biz_submit, separators=(",", ":")).encode("utf-8"),
        "large_post": json.dumps(large_post, separators=(",", ":")).encode("utf-8"),
    }


def start_and_wait_ready(
    cmd: list[str], port: int, timeout_s: float = 15.0, is_udp: bool = False
) -> tuple[subprocess.Popen[bytes], str, list[str]]:
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    lines: list[str] = []
    ready_line: str | None = None
    done_evt = threading.Event()

    def _reader() -> None:
        nonlocal ready_line
        assert proc.stdout is not None
        while True:
            raw = proc.stdout.readline()
            if not raw:
                break
            txt = raw.decode("utf-8", errors="replace").strip()
            lines.append(txt)
            if txt.startswith("READY ") and ready_line is None:
                ready_line = txt
                done_evt.set()

    t = threading.Thread(target=_reader, daemon=True)
    t.start()

    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        if done_evt.wait(timeout=0.05):
            break
        if proc.poll() is not None:
            raise RuntimeError(f"Server exited early code={proc.returncode} stdout={lines}")

    if ready_line is None:
        stop_proc(proc)
        raise RuntimeError(f"Timed out waiting READY line on port {port}; stdout={lines}")

    if is_udp:
        time.sleep(0.02)
        return proc, ready_line, lines

    # Wait briefly until TCP accepts cleanly.
    end = time.monotonic() + 5.0
    while time.monotonic() < end:
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
            s.settimeout(0.2)
            if s.connect_ex(("127.0.0.1", port)) == 0:
                return proc, ready_line, lines
        time.sleep(0.02)
    stop_proc(proc)
    raise RuntimeError(f"Server printed READY ({ready_line}) but port {port} did not accept")


def stop_proc(proc: subprocess.Popen[bytes]) -> None:
    if proc.poll() is not None:
        return
    proc.terminate()
    try:
        proc.wait(timeout=3)
    except subprocess.TimeoutExpired:
        proc.kill()
        proc.wait(timeout=3)


def http_call(port: int, method: str, path: str, body: bytes | None = None) -> tuple[int, bytes]:
    url = f"http://127.0.0.1:{port}{path}"
    headers = {"Content-Type": "application/json"} if body is not None else {}
    req = urllib.request.Request(url, data=body, method=method, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            return resp.status, resp.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()


def recv_until_close(sock: socket.socket, limit: int = 512 * 1024) -> bytes:
    chunks = []
    total = 0
    while total < limit:
        data = sock.recv(16384)
        if not data:
            break
        chunks.append(data)
        total += len(data)
    return b"".join(chunks)


def recv_http_responses(sock: socket.socket, count: int) -> list[tuple[int, bytes]]:
    buf = bytearray()
    results: list[tuple[int, bytes]] = []
    while len(results) < count:
        idx = buf.find(b"\r\n\r\n")
        while idx == -1:
            chunk = sock.recv(16384)
            if not chunk:
                raise RuntimeError(f"Unexpected EOF after {len(results)}/{count} pipelined responses")
            buf.extend(chunk)
            idx = buf.find(b"\r\n\r\n")
        head = bytes(buf[:idx]).decode("ascii", errors="replace")
        body_start = idx + 4
        lines = head.split("\r\n")
        status = int(lines[0].split(" ")[1])
        clen = 0
        for ln in lines[1:]:
            if ":" in ln:
                k, v = ln.split(":", 1)
                if k.strip().lower() == "content-length":
                    clen = int(v.strip())
        while len(buf) < body_start + clen:
            chunk = sock.recv(16384)
            if not chunk:
                raise RuntimeError(f"Truncated pipelined body ({len(buf) - body_start}/{clen})")
            buf.extend(chunk)
        body = bytes(buf[body_start : body_start + clen])
        del buf[: body_start + clen]
        results.append((status, body))
    return results


def test_raw_edge_cases(port: int, payloads: dict[str, bytes], expected_large_post: bytes) -> None:
    # 1. 404 Not Found + 400 Bad Request
    st404, b404 = http_call(port, "GET", "/does-not-exist")
    assert st404 == 404 and b404 == b"Not Found", f"404 mismatch: {st404} {b404!r}"

    for bad_path in ("/echo", "/biz/submit", "/large"):
        st400, b400 = http_call(port, "POST", bad_path, b"{bad_json")
        assert st400 == 400 and b400 == b'{"error":"json"}', f"400 on {bad_path}: {st400} {b400!r}"

    # 2. Connection: close closes cleanly after single response
    with socket.create_connection(("127.0.0.1", port), timeout=5) as s:
        s.sendall(b"GET /plaintext HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n")
        raw = recv_until_close(s)
        assert b"200 OK" in raw and raw.endswith(b'"Hello, World!"'), f"close mismatch: {raw!r}"

    # 3. 16-request HTTP/1.1 pipeline in a single TCP segment
    with socket.create_connection(("127.0.0.1", port), timeout=10) as s:
        batch = b"".join([b"GET /json HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"] * 16)
        s.sendall(batch)
        resps = recv_http_responses(s, 16)
        for i, (st, bd) in enumerate(resps):
            assert st == 200 and bd == b'{"message":"Hello, World!"}', f"pipeline[{i}] failed: {st} {bd!r}"

    # 4. Fragmented headers + 64KB large POST body across tiny writes
    with socket.create_connection(("127.0.0.1", port), timeout=10) as s:
        lp = payloads["large_post"]
        req = (
            f"POST /large HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\nContent-Length: {len(lp)}\r\n\r\n".encode("ascii")
            + lp
        )
        # Split into small asymmetric chunks (including mid-header and mid-body)
        pos = 0
        steps = [5, 11, 23, 37]
        idx = 0
        while pos < len(req):
            step = steps[idx] if idx < len(steps) else 1024
            s.sendall(req[pos : pos + step])
            pos += step
            idx += 1
            if idx <= 12:
                time.sleep(0.002)
        resps = recv_http_responses(s, 1)
        assert resps[0][0] == 200 and resps[0][1] == expected_large_post, (
            f"fragmented 64KB POST mismatch: len={len(resps[0][1])} vs {len(expected_large_post)}"
        )

    # 5. 50-connection abrupt disconnect storm (RST/FIN + partial requests)
    for i in range(50):
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        s.settimeout(2)
        try:
            s.connect(("127.0.0.1", port))
            if i % 2 == 1:
                s.sendall(b"POST /biz/submit HTTP/1.1\r\nContent-Length: 999\r\n\r\n{\"partial\":")
        finally:
            s.close()

    # Verify post-storm recovery
    st, bd = http_call(port, "POST", "/large", payloads["large_post"])
    assert st == 200 and bd == expected_large_post, "post-storm health check failed"


def collect_baseline(baseline_bin: str, payloads: dict[str, bytes]) -> dict[str, tuple[bytes, str]]:
    port = free_port()
    proc, ready, _ = start_and_wait_ready([baseline_bin, f"--port={port}"], port)
    try:
        assert "backend=zig_std" in ready, f"unexpected baseline ready: {ready}"
        routes = [
            ("plaintext", "GET", "/plaintext", None),
            ("json_get", "GET", "/json", None),
            ("json_post", "POST", "/echo", payloads["echo"]),
            ("biz_get", "GET", "/biz/list", None),
            ("biz_post", "POST", "/biz/submit", payloads["biz_submit"]),
            ("large_get", "GET", "/large", None),
            ("large_post", "POST", "/large", payloads["large_post"]),
        ]
        out: dict[str, tuple[bytes, str]] = {}
        for name, method, path, body in routes:
            st, raw = http_call(port, method, path, body)
            assert st == 200, f"baseline {name} HTTP {st}"
            out[name] = (raw, hashlib.sha256(raw).hexdigest())
        return out
    finally:
        stop_proc(proc)


def test_extra_protocols(reactor_bin: str, backend: str, workers: int, echo_payload: bytes) -> None:
    for proto, is_udp, fn in PROTOCOL_TESTS:
        port = free_udp_port() if is_udp else free_port()
        cmd = [reactor_bin, f"--port={port}", f"--workers={workers}", f"--backend={backend}", f"--protocol={proto}"]
        proc, ready, _ = start_and_wait_ready(cmd, port, is_udp=is_udp)
        try:
            if backend != "auto":
                assert f"backend={backend} " in ready, f"expected backend={backend} for {proto}, got {ready!r}"
            fn(port, echo_payload)
            print(f"  [PASS] backend={backend} protocol={proto}", flush=True)
        finally:
            stop_proc(proc)


def test_pqc_security_modes(reactor_bin: str, workers: int) -> None:
    p1 = free_port()
    proc1, _, _ = start_and_wait_ready(
        [reactor_bin, f"--port={p1}", f"--workers={workers}", "--security=pqc_envelope"], p1
    )
    try:
        st, raw = http_call(p1, "POST", "/echo", b"plaintext")
        assert st == 426 and raw.startswith(b"ZPQE"), f"pqc_envelope expected 426 ZPQE, got {st} {raw[:16]!r}"
        print("  [PASS] live security=pqc_envelope rejected plaintext with 426 ZPQE alert", flush=True)
    finally:
        stop_proc(proc1)

    p2 = free_port()
    proc2, _, _ = start_and_wait_ready(
        [reactor_bin, f"--port={p2}", f"--workers={workers}", "--security=tls_pqc_hybrid"], p2
    )
    try:
        with socket.create_connection(("127.0.0.1", p2), timeout=5.0) as s:
            s.sendall(b"GET / HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
            resp = recv_until_close(s)
        assert resp == bytes([0x15, 0x03, 0x03, 0x00, 0x02, 0x02, 0x0A]), f"tls_pqc_hybrid unexpected alert: {resp!r}"
        print("  [PASS] live security=tls_pqc_hybrid rejected plaintext with TLS 1.3 fatal alert", flush=True)
    finally:
        stop_proc(proc2)


def default_backends() -> list[str]:
    sys_name = platform.system()
    if sys_name == "Linux":
        return ["auto", "io_uring", "epoll"]
    if sys_name == "Windows":
        return ["auto", "rio", "iocp"]
    return ["auto", "kqueue"]


def main() -> int:
    parser = argparse.ArgumentParser(description="Verify cross-platform zray_reactor behavior and SHA-256 parity")
    parser.add_argument("--reactor", required=True, help="Path to zray_reactor executable")
    parser.add_argument("--baseline", required=True, help="Path to zig_std_baseline executable")
    parser.add_argument("--backends", default="", help="Comma-separated backends to verify (default: OS backends)")
    parser.add_argument("--workers", type=int, default=4, help="Worker thread count for zray_reactor")
    args = parser.parse_args()

    backends = [x.strip() for x in args.backends.split(",") if x.strip()] or default_backends()
    payloads = build_payloads()

    print(f"[test_reactor] capturing baseline SHA-256 hashes from {args.baseline}...", flush=True)
    expected = collect_baseline(args.baseline, payloads)
    for k, (raw, sha) in expected.items():
        print(f"  baseline {k:10s}: {len(raw):7d} B  sha256={sha[:16]}...", flush=True)

    # First verify edge cases against baseline itself (excluding 16x pipeline if std.http behaves sequentially - still fine)
    for backend in backends:
        port = free_port()
        cmd = [args.reactor, f"--port={port}", f"--workers={args.workers}", f"--backend={backend}"]
        print(f"[test_reactor] testing backend={backend} on port={port}...", flush=True)
        proc, ready, _ = start_and_wait_ready(cmd, port)
        try:
            print(f"  {ready}", flush=True)
            if backend != "auto":
                assert f"backend={backend} " in ready, f"expected backend={backend}, got {ready!r}"
            else:
                sys_name = platform.system()
                allowed = {
                    "Linux": ("backend=io_uring ", "backend=epoll "),
                    "Windows": ("backend=rio ", "backend=iocp "),
                    "Darwin": ("backend=kqueue ",),
                }.get(sys_name, ("backend=",))
                assert any(tok in ready for tok in allowed), f"unexpected auto backend: {ready!r}"

            # 7-route SHA-256 parity
            routes = [
                ("plaintext", "GET", "/plaintext", None),
                ("json_get", "GET", "/json", None),
                ("json_post", "POST", "/echo", payloads["echo"]),
                ("biz_get", "GET", "/biz/list", None),
                ("biz_post", "POST", "/biz/submit", payloads["biz_submit"]),
                ("large_get", "GET", "/large", None),
                ("large_post", "POST", "/large", payloads["large_post"]),
            ]
            for name, method, path, body in routes:
                st, raw = http_call(port, method, path, body)
                exp_raw, exp_sha = expected[name]
                got_sha = hashlib.sha256(raw).hexdigest()
                assert st == 200 and len(raw) == len(exp_raw) and got_sha == exp_sha, (
                    f"backend={backend} route={name} mismatch: status={st} len={len(raw)}/{len(exp_raw)} sha={got_sha}/{exp_sha}"
                )

            test_raw_edge_cases(port, payloads, expected["large_post"][0])
            print(f"  [PASS] backend={backend} passed 7-route SHA-256 + 404/400/close/pipe16/frag64K/disconnect-storm", flush=True)
        finally:
            stop_proc(proc)

    extra_backends = [b for b in backends if b != "auto"] or backends
    for backend in extra_backends:
        print(f"[test_reactor] testing 7 multi-protocol adapters on backend={backend}...", flush=True)
        test_extra_protocols(args.reactor, backend, args.workers, payloads["echo"])

    print("[test_reactor] running PQC crypto & AEAD throughput probe...", flush=True)
    pqc_res = subprocess.run([args.reactor, "--pqc-bench"], capture_output=True, text=True, timeout=60, check=True)
    print(f"  {pqc_res.stdout.strip()}", flush=True)
    assert "PQC_BENCH " in pqc_res.stdout and "aegis256_mbps=" in pqc_res.stdout, f"unexpected --pqc-bench output: {pqc_res.stdout!r}"

    test_pqc_security_modes(args.reactor, args.workers)

    print("[test_reactor] ALL BACKENDS & PROTOCOLS PASSED", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
