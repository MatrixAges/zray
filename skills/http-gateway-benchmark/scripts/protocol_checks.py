#!/usr/bin/env python3
"""Pure-stdlib multi-protocol verification helpers for WebSocket, TCP, MQTT, gRPC, UDP, KCP, and QUIC."""

from __future__ import annotations

import base64
import hashlib
import json
import os
import socket
import struct
from typing import Callable


def recv_exact(sock: socket.socket, n: int) -> bytes:
    buf = bytearray()
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise RuntimeError(f"Unexpected EOF reading {n} bytes (got {len(buf)})")
        buf.extend(chunk)
    return bytes(buf)


def ws_masked_frame(opcode: int, payload: bytes, fin: bool = True) -> bytes:
    mask = os.urandom(4)
    hdr = bytearray([((0x80 if fin else 0) | opcode)])
    plen = len(payload)
    if plen < 126:
        hdr.append(0x80 | plen)
    elif plen <= 65535:
        hdr.append(0x80 | 126)
        hdr.extend(struct.pack("!H", plen))
    else:
        hdr.append(0x80 | 127)
        hdr.extend(struct.pack("!Q", plen))
    hdr.extend(mask)
    masked = bytes(b ^ mask[i & 3] for i, b in enumerate(payload))
    return bytes(hdr) + masked


def ws_read_frame(sock: socket.socket) -> tuple[int, bytes]:
    b0, b1 = recv_exact(sock, 2)
    opcode = b0 & 0x0F
    plen = b1 & 0x7F
    if plen == 126:
        plen = struct.unpack("!H", recv_exact(sock, 2))[0]
    elif plen == 127:
        plen = struct.unpack("!Q", recv_exact(sock, 8))[0]
    return opcode, recv_exact(sock, plen)


def check_websocket(port: int, echo_payload: bytes) -> None:
    key = base64.b64encode(os.urandom(16)).decode("ascii")
    expected_accept = base64.b64encode(
        hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode("ascii")).digest()
    ).decode("ascii")
    with socket.create_connection(("127.0.0.1", port), timeout=10) as s:
        req = (
            f"GET /echo HTTP/1.1\r\n"
            f"Host: 127.0.0.1:{port}\r\n"
            "Upgrade: websocket\r\n"
            "Connection: Upgrade\r\n"
            f"Sec-WebSocket-Key: {key}\r\n"
            "Sec-WebSocket-Version: 13\r\n\r\n"
        ).encode("ascii")
        s.sendall(req)
        head = bytearray()
        while b"\r\n\r\n" not in head:
            c = s.recv(4096)
            if not c:
                raise RuntimeError("EOF during WS upgrade")
            head.extend(c)
        head_txt = bytes(head).decode("ascii", errors="replace")
        assert "101 Switching Protocols" in head_txt and expected_accept in head_txt, f"bad WS upgrade: {head_txt!r}"

        s.sendall(ws_masked_frame(0x1, echo_payload))
        op, body = ws_read_frame(s)
        assert op == 0x1 and json.loads(body) == json.loads(echo_payload), f"WS echo mismatch: {op} {body!r}"

        big = json.dumps({"count": 77, "message": "W" * 65536}, separators=(",", ":")).encode("utf-8")
        s.sendall(ws_masked_frame(0x1, big))
        op2, body2 = ws_read_frame(s)
        assert op2 == 0x1 and json.loads(body2) == json.loads(big), "WS 64KB echo mismatch"

        s.sendall(ws_masked_frame(0x9, b"ping"))
        op_pong, body_pong = ws_read_frame(s)
        assert op_pong == 0xA and body_pong == b"ping", f"WS pong mismatch: {op_pong} {body_pong!r}"

        s.sendall(ws_masked_frame(0x8, struct.pack("!H", 1000)))
        op_close, _ = ws_read_frame(s)
        assert op_close == 0x8


def tcp_frame(payload: bytes) -> bytes:
    return struct.pack("!I", len(payload)) + payload


def tcp_read_frame(sock: socket.socket) -> bytes:
    (plen,) = struct.unpack("!I", recv_exact(sock, 4))
    return recv_exact(sock, plen)


def check_tcp(port: int, echo_payload: bytes) -> None:
    with socket.create_connection(("127.0.0.1", port), timeout=10) as s:
        big = json.dumps({"count": 88, "message": "T" * 65536}, separators=(",", ":")).encode("utf-8")
        s.sendall(tcp_frame(b"/plaintext\n") + tcp_frame(b"/echo\n" + echo_payload) + tcp_frame(b"/echo\n" + big))
        assert tcp_read_frame(s) == b'"Hello, World!"'
        assert json.loads(tcp_read_frame(s)) == json.loads(echo_payload)
        assert json.loads(tcp_read_frame(s)) == json.loads(big)


def mqtt_varint(val: int) -> bytes:
    out = bytearray()
    while True:
        b = val % 128
        val //= 128
        if val > 0:
            b |= 0x80
        out.append(b)
        if val == 0:
            return bytes(out)


def mqtt_utf8(txt: str) -> bytes:
    raw = txt.encode("utf-8")
    return struct.pack("!H", len(raw)) + raw


def mqtt_read_packet(sock: socket.socket) -> tuple[int, int, bytes]:
    first = recv_exact(sock, 1)[0]
    mult = 1
    rem = 0
    for _ in range(4):
        b = recv_exact(sock, 1)[0]
        rem += (b & 0x7F) * mult
        if (b & 0x80) == 0:
            break
        mult *= 128
    body = recv_exact(sock, rem) if rem > 0 else b""
    return first >> 4, first & 0x0F, body


def check_mqtt(port: int, echo_payload: bytes) -> None:
    # MQTT 3.1.1 CONNECT -> CONNACK, PINGREQ -> PINGRESP, QoS 1 /echo -> PUBACK + PUBLISH
    with socket.create_connection(("127.0.0.1", port), timeout=10) as s:
        conn_body = mqtt_utf8("MQTT") + bytes([4, 0x02, 0, 60]) + mqtt_utf8("ci-311")
        s.sendall(bytes([0x10]) + mqtt_varint(len(conn_body)) + conn_body)
        pt, _, body = mqtt_read_packet(s)
        assert pt == 2 and body == b"\x00\x00", f"CONNACK 311: {pt} {body!r}"

        s.sendall(b"\xC0\x00")
        pt_p, _, bp = mqtt_read_packet(s)
        assert pt_p == 13 and bp == b""

        pub_body = mqtt_utf8("/echo") + struct.pack("!H", 11) + echo_payload
        s.sendall(bytes([0x32]) + mqtt_varint(len(pub_body)) + pub_body)
        pt1, _, b1 = mqtt_read_packet(s)
        assert pt1 == 4 and b1 == struct.pack("!H", 11)
        pt2, _, b2 = mqtt_read_packet(s)
        assert pt2 == 3
        tlen = struct.unpack("!H", b2[:2])[0]
        assert b2[2 : 2 + tlen] == b"/echo" and json.loads(b2[2 + tlen :]) == json.loads(echo_payload)
        s.sendall(b"\xE0\x00")

    # MQTT 5.0 Response Topic routing
    with socket.create_connection(("127.0.0.1", port), timeout=10) as s:
        conn_body = mqtt_utf8("MQTT") + bytes([5, 0x02, 0, 60, 0x00]) + mqtt_utf8("ci-50")
        s.sendall(bytes([0x10]) + mqtt_varint(len(conn_body)) + conn_body)
        pt, _, body = mqtt_read_packet(s)
        assert pt == 2 and body == b"\x00\x00\x00", f"CONNACK 50: {pt} {body!r}"

        props = bytes([0x08]) + mqtt_utf8("ci/reply")
        pub_body = mqtt_utf8("/echo") + mqtt_varint(len(props)) + props + echo_payload
        s.sendall(bytes([0x30]) + mqtt_varint(len(pub_body)) + pub_body)
        pt_rep, _, b_rep = mqtt_read_packet(s)
        assert pt_rep == 3
        tlen = struct.unpack("!H", b_rep[:2])[0]
        assert b_rep[2 : 2 + tlen] == b"ci/reply"
        p = 2 + tlen + 1  # skip 0x00 props len
        assert json.loads(b_rep[p:]) == json.loads(echo_payload)
        s.sendall(b"\xE0\x00")


def h2_frame(ftype: int, flags: int, sid: int, payload: bytes) -> bytes:
    n = len(payload)
    return bytes([(n >> 16) & 0xFF, (n >> 8) & 0xFF, n & 0xFF, ftype, flags]) + struct.pack("!I", sid) + payload


def h2_read_frame(sock: socket.socket) -> tuple[int, int, int, bytes]:
    hdr = recv_exact(sock, 9)
    n = (hdr[0] << 16) | (hdr[1] << 8) | hdr[2]
    ftype = hdr[3]
    flags = hdr[4]
    sid = struct.unpack("!I", hdr[5:9])[0] & 0x7FFF_FFFF
    return ftype, flags, sid, (recv_exact(sock, n) if n > 0 else b"")


def hpack_lit(name: str, val: str, name_idx: int | None = None) -> bytes:
    out = bytearray()
    if name_idx is not None:
        assert name_idx < 15
        out.append(name_idx)
    else:
        nb = name.encode("ascii")
        out.extend([0x00, len(nb)])
        out.extend(nb)
    vb = val.encode("utf-8")
    out.append(len(vb))
    out.extend(vb)
    return bytes(out)


def check_grpc(port: int, echo_payload: bytes) -> None:
    with socket.create_connection(("127.0.0.1", port), timeout=10) as s:
        s.sendall(b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n" + h2_frame(4, 0, 0, b""))
        seen_settings = False
        seen_ack = False
        while not (seen_settings and seen_ack):
            ft, fl, _, _ = h2_read_frame(s)
            if ft == 4:
                if fl & 1:
                    seen_ack = True
                else:
                    seen_settings = True
                    s.sendall(h2_frame(4, 1, 0, b""))

        s.sendall(h2_frame(6, 0, 0, b"12345678"))
        ft_p, fl_p, _, pl_p = h2_read_frame(s)
        assert ft_p == 6 and (fl_p & 1) != 0 and pl_p == b"12345678"

        # Stream 1: /echo JSON; Stream 3: /plaintext
        hdr1 = bytes([0x83]) + hpack_lit(":path", "/echo", 4) + bytes([0x0F, 0x10, 16]) + b"application/grpc"
        hdr3 = bytes([0x83]) + hpack_lit(":path", "/plaintext", 4) + bytes([0x0F, 0x10, 16]) + b"application/grpc"
        g1 = struct.pack("!BI", 0, len(echo_payload)) + echo_payload
        g3 = struct.pack("!BI", 0, 0)
        s.sendall(
            h2_frame(1, 0x04, 1, hdr1)
            + h2_frame(1, 0x04, 3, hdr3)
            + h2_frame(0, 0x01, 1, g1)
            + h2_frame(0, 0x01, 3, g3)
        )

        s1_data = bytearray()
        s3_data = bytearray()
        done = set()
        while len(done) < 2:
            ft, fl, sid, pl = h2_read_frame(s)
            if sid in (1, 3):
                if ft == 0:
                    (s1_data if sid == 1 else s3_data).extend(pl)
                elif ft == 1 and (fl & 0x01):
                    done.add(sid)

        assert json.loads(bytes(s1_data[5:])) == json.loads(echo_payload)
        assert bytes(s3_data[5:]) == b'"Hello, World!"'


def check_udp(port: int, echo_payload: bytes) -> None:
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.settimeout(5)
        s.sendto(b"/echo\n" + echo_payload, ("127.0.0.1", port))
        rep, _ = s.recvfrom(8192)
        assert json.loads(rep) == json.loads(echo_payload)
        s.sendto(b"/plaintext\n", ("127.0.0.1", port))
        rep2, _ = s.recvfrom(8192)
        assert rep2 == b'"Hello, World!"'


def kcp_hdr(conv: int, cmd: int, frg: int, wnd: int, ts: int, sn: int, una: int, length: int) -> bytes:
    return struct.pack("<IBBHIIII", conv, cmd, frg, wnd, ts, sn, una, length)


def kcp_roundtrip(sock: socket.socket, port: int, conv: int, payload: bytes) -> bytes:
    mss = 1400 - 24
    count = 1 if len(payload) <= mss else (len(payload) + mss - 1) // mss
    for i in range(count):
        seg = payload[i * mss : min((i + 1) * mss, len(payload))]
        sock.sendto(kcp_hdr(conv, 81, count - 1 - i, 128, 100, i, 0, len(seg)) + seg, ("127.0.0.1", port))

    chunks: dict[int, bytes] = {}
    total: int | None = None
    while total is None or len(chunks) < total:
        pkt, _ = sock.recvfrom(8192)
        pos = 0
        while pos + 24 <= len(pkt):
            p_conv, cmd, frg, _, ts, sn, _, plen = struct.unpack("<IBBHIIII", pkt[pos : pos + 24])
            data = pkt[pos + 24 : pos + 24 + plen]
            pos += 24 + plen
            if p_conv == conv and cmd == 81:
                if frg == 0:
                    total = sn + 1
                if sn not in chunks:
                    chunks[sn] = data
                sock.sendto(kcp_hdr(conv, 82, 0, 128, ts, sn, 0, 0), ("127.0.0.1", port))
    return b"".join(chunks[i] for i in range(total))


def check_kcp(port: int, echo_payload: bytes) -> None:
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.settimeout(5)
        r1 = kcp_roundtrip(s, port, 0x3344, b"/echo\n" + echo_payload)
        assert json.loads(r1) == json.loads(echo_payload)
        big = json.dumps({"count": 16, "message": "K" * 16384}, separators=(",", ":")).encode("utf-8")
        r2 = kcp_roundtrip(s, port, 0x3345, b"/echo\n" + big)
        assert json.loads(r2) == json.loads(big)


def quic_varint(val: int) -> bytes:
    if val <= 63:
        return bytes([val])
    if val <= 16383:
        return struct.pack("!H", val | 0x4000)
    return struct.pack("!I", val | 0x8000_0000)


def quic_decode_varint(buf: bytes, off: int) -> tuple[int, int]:
    tag = buf[off] >> 6
    ln = 1 << tag
    val = buf[off] & 0x3F
    for i in range(1, ln):
        val = (val << 8) | buf[off + i]
    return val, ln


def check_quic(port: int, echo_payload: bytes) -> None:
    cli_cid = b"ciclient"
    init_cid = b"initcid0"
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.settimeout(5)
        # Initial packet carrying PING
        init_pkt = (
            bytes([0xC3, 0, 0, 0, 1, len(init_cid)])
            + init_cid
            + bytes([len(cli_cid)])
            + cli_cid
            + b"\x00"
            + quic_varint(5)
            + struct.pack("!I", 1)
            + b"\x01"
        )
        s.sendto(init_pkt, ("127.0.0.1", port))
        hs, _ = s.recvfrom(4096)
        assert (hs[0] & 0x80) != 0
        dlen = hs[5]
        slen = hs[6 + dlen]
        srv_cid = hs[7 + dlen : 7 + dlen + slen]

        msg = b"/echo\n" + echo_payload
        stream_f = bytes([0x0B]) + quic_varint(0) + quic_varint(len(msg)) + msg
        dgram_f = bytes([0x31]) + quic_varint(len(b"/plaintext\n")) + b"/plaintext\n"
        short_pkt = bytes([0x43]) + srv_cid + struct.pack("!I", 2) + stream_f + dgram_f
        s.sendto(short_pkt, ("127.0.0.1", port))

        got_stream = False
        got_dgram = False
        while not (got_stream and got_dgram):
            pkt, _ = s.recvfrom(4096)
            body = pkt[1 + len(cli_cid) + 4 :]
            ft = body[0]
            if ft == 0x31:
                dv, db = quic_decode_varint(body, 1)
                assert body[1 + db : 1 + db + dv] == b'"Hello, World!"'
                got_dgram = True
            elif 0x08 <= ft <= 0x0F:
                pos = 1
                _, sb = quic_decode_varint(body, pos)
                pos += sb
                if ft & 0x04:
                    _, ob = quic_decode_varint(body, pos)
                    pos += ob
                lv, lb = quic_decode_varint(body, pos)
                pos += lb
                assert json.loads(body[pos : pos + lv]) == json.loads(echo_payload)
                got_stream = True


PROTOCOL_TESTS: list[tuple[str, bool, Callable[[int, bytes], None]]] = [
    ("websocket", False, check_websocket),
    ("tcp", False, check_tcp),
    ("mqtt", False, check_mqtt),
    ("grpc", False, check_grpc),
    ("udp", True, check_udp),
    ("kcp", True, check_kcp),
    ("quic", True, check_quic),
]
