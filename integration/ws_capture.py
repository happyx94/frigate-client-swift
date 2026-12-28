#!/usr/bin/env python3
"""Records frames from a real Frigate's /ws for the message decoder tests.

Usage: ws_capture.py BASE_URL OUT_FILE

Connects to BASE_URL/ws (the unauthenticated port), opens a manual event on test_cam, ends it, and
writes every text frame it saw as one JSON line each. It waits for a reviews message that carries the
event ("new", or "update" when an earlier review item is still open), then for its "end", up to a
time limit. Standard library only.
"""

import base64
import json
import os
import socket
import struct
import sys
import threading
import time
import urllib.parse
import urllib.request

base, out = sys.argv[1].rstrip("/"), sys.argv[2]
u = urllib.parse.urlparse(base)
host, port = u.hostname, u.port or 80
host_header = f"[{host}]:{port}" if ":" in host else f"{host}:{port}"

frames = []
lock = threading.Lock()
send_lock = threading.Lock()


def send_frame(sock, opcode, payload=b""):
    # Client frames must be masked.
    mask = os.urandom(4)
    head = bytes([0x80 | opcode])
    n = len(payload)
    if n < 126:
        head += bytes([0x80 | n])
    elif n < 65536:
        head += bytes([0x80 | 126]) + struct.pack(">H", n)
    else:
        head += bytes([0x80 | 127]) + struct.pack(">Q", n)
    with send_lock:
        sock.sendall(head + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(payload)))


def connect():
    sock = socket.create_connection((host, port), timeout=30)
    key = base64.b64encode(os.urandom(16)).decode()
    sock.sendall(
        (
            f"GET /ws HTTP/1.1\r\nHost: {host_header}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
            f"Sec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n"
        ).encode()
    )
    resp = b""
    while b"\r\n\r\n" not in resp:
        chunk = sock.recv(4096)
        if not chunk:
            raise EOFError("closed during handshake")
        resp += chunk
    head, _, rest = resp.partition(b"\r\n\r\n")
    status = head.split(b"\r\n")[0]
    if b" 101 " not in status + b" ":
        raise RuntimeError(f"handshake failed: {status!r}")
    return sock, rest


def reader(sock, pending):
    data = pending
    message, msg_op = b"", None

    def take(n):
        nonlocal data
        while len(data) < n:
            chunk = sock.recv(65536)
            if not chunk:
                raise EOFError("connection closed")
            data += chunk
        part, data = data[:n], data[n:]
        return part

    try:
        while True:
            b0, b1 = take(2)
            fin, op = b0 & 0x80, b0 & 0x0F
            n = b1 & 0x7F
            if n == 126:
                n = struct.unpack(">H", take(2))[0]
            elif n == 127:
                n = struct.unpack(">Q", take(8))[0]
            mask = take(4) if b1 & 0x80 else None
            payload = take(n)
            if mask:
                payload = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
            if op == 0x9:
                send_frame(sock, 0xA, payload)
                continue
            if op == 0x8:
                return
            if op in (0x1, 0x2):
                message, msg_op = payload, op
            elif op == 0x0:
                message += payload
            else:
                continue
            if fin and msg_op == 0x1:
                with lock:
                    frames.append(message.decode("utf-8", errors="replace"))
    except (EOFError, OSError):
        return
    except Exception as e:  # noqa: BLE001
        print(f"websocket reader stopped: {e!r}", file=sys.stderr)


def api(method, path, body=None):
    req = urllib.request.Request(base + path, method=method)
    data = None
    if body is not None:
        data = json.dumps(body).encode()
        req.add_header("Content-Type", "application/json")
    with urllib.request.urlopen(req, data=data, timeout=30) as r:
        return json.loads(r.read() or b"null")


def reviews_seen(kinds, event_id):
    with lock:
        snapshot = list(frames)
    for f in snapshot:
        try:
            env = json.loads(f)
            if env.get("topic") != "reviews":
                continue
            p = env.get("payload")
            p = json.loads(p) if isinstance(p, str) else p
            after = p.get("after", {})
            if (
                p.get("type") in kinds
                and after.get("camera") == "test_cam"
                and event_id in after.get("data", {}).get("detections", [])
            ):
                return True
        except (ValueError, AttributeError):
            continue
    return False


def wait_for(kinds, event_id, seconds):
    end = time.time() + seconds
    while time.time() < end:
        if reviews_seen(kinds, event_id):
            return True
        time.sleep(0.5)
    return False


sock, pending = connect()
sock.settimeout(None)
t = threading.Thread(target=reader, args=(sock, pending), daemon=True)
t.start()
time.sleep(1)

event = api("POST", "/api/events/test_cam/ws_check/create", {"duration": None, "sub_label": "capture"})
event_id = event["event_id"]
got_start = wait_for(("new", "update"), event_id, 60)
time.sleep(2)
api("PUT", f"/api/events/{event_id}/end", {})
got_end = wait_for(("end",), event_id, 90)

try:
    send_frame(sock, 0x8, struct.pack(">H", 1000))
except OSError:
    pass
time.sleep(0.5)
sock.close()

with lock, open(out, "w") as f:
    for frame in frames:
        f.write(json.dumps(frame) + "\n")
topics = {}
with lock:
    for frame in frames:
        try:
            topic = json.loads(frame).get("topic", "?")
        except ValueError:
            topic = "?"
        topics[topic] = topics.get(topic, 0) + 1
print(f"captured {len(frames)} frames: {topics}; reviews start={got_start} end={got_end}")
try:
    api("DELETE", f"/api/events/{event_id}")
except OSError as e:
    print(f"could not delete the capture event: {e}")
if not (got_start or got_end):
    sys.exit("no reviews message for the capture event")
