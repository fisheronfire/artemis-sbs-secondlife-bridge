#!/usr/bin/env python3
"""Art-Net OpDmx -> Second Life bridge with persistent HTTPS, URL auto-sync, and low-latency WebRTC player."""

from __future__ import annotations

import argparse
import http.client
import http.server
import os
import re
import socket
import ssl
import struct
import sys
import threading
import time
import urllib.parse

ARTNET_HEADER = b"Art-Net\x00"
ARTNET_OP_DMX = 0x5000

SL_URL_RE = re.compile(
    r"^https://[a-z0-9-]+(?:\.[a-z0-9-]+)*\.(?:secondlife\.io|lindenlab\.com)(?::\d+)?/cap/[0-9a-f-]{36}/?$",
    re.IGNORECASE,
)

StateTuple = tuple[int, int, int, int, int, int, int, int, int]

PLAYER_HTML = """<!doctype html>
<html>
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width,initial-scale=1" />
  <style>
    html, body { margin: 0; padding: 0; width: 100%; height: 100%; background: #000; overflow: hidden; }
    #video { width: 100vw; height: 100vh; object-fit: fill; display: block; background: #000; }
    #msg {
      position: fixed; inset: 0; display: flex; align-items: center; justify-content: center;
      color: #6cf; font: 600 15px/1.4 sans-serif; text-shadow: 0 0 6px #000; pointer-events: none;
    }
  </style>
</head>
<body>
  <video id="video" autoplay playsinline></video>
  <div id="msg"></div>
  <script>
    const q = new URLSearchParams(location.search);
    const boolParam = (k, def) => {
      const v = (q.get(k) || "").toLowerCase();
      return v === "1" || v === "true" || v === "yes" ? true : (v === "0" || v === "false" || v === "no" ? false : def);
    };
    const mtxPort = q.get("port") || "__MTX_PORT__";
    const streamPath = q.get("path") || "mainscreen";
    const base = `${location.protocol}//${location.hostname}:${mtxPort}/${streamPath}`;

    const video = document.getElementById("video");
    const msg = document.getElementById("msg");
    video.muted = boolParam("muted", false);
    video.controls = boolParam("controls", false);

    const applyLowLatency = (receiver) => {
      if (!receiver) return;
      if ("playoutDelayHint" in receiver) receiver.playoutDelayHint = 0;
      if ("jitterBufferTarget" in receiver) {
        try { receiver.jitterBufferTarget = 0; } catch (_) {}
      }
    };

    const s = document.createElement("script");
    s.src = `${base}/reader.js`;
    s.onload = () => {
      new MediaMTXWebRTCReader({
        url: `${base}/whep`,
        onError: (err) => { msg.textContent = "Standby — awaiting Main Screen feed..."; },
        onTrack: (evt) => {
          msg.textContent = "";
          applyLowLatency(evt.receiver);
          video.srcObject = evt.streams[0];
          video.play().catch(() => {
            video.muted = true;
            video.play().catch(() => {});
          });
        },
      });
    };
    s.onerror = () => {
      msg.textContent = "Waiting for MediaMTX...";
      setTimeout(() => location.reload(), 2000);
    };
    document.head.appendChild(s);
  </script>
</body>
</html>
"""


def is_valid_sl_url(url: str) -> bool:
    """Validate that a capability URL belongs to Second Life over HTTPS (prevents SSRF)."""
    return bool(SL_URL_RE.match(url.strip()))


def parse_artnet_dmx(
    pkt: bytes,
    universe: int = 0,
    ambient_ch: int = 1,
    alert_ch: int = 4,
    fx_ch: int = 7,
) -> StateTuple | None:
    """Parse an Art-Net OpDmx packet and return (r1, g1, b1, r2, g2, b2, damage, impact, shield)."""
    if len(pkt) < 18 or pkt[:8] != ARTNET_HEADER:
        return None
    if struct.unpack_from("<H", pkt, 8)[0] != ARTNET_OP_DMX:
        return None
    pkt_universe = struct.unpack_from("<H", pkt, 14)[0] & 0x7FFF
    if pkt_universe != universe:
        return None
    dmx_len = struct.unpack_from(">H", pkt, 16)[0]
    if dmx_len < 1 or len(pkt) < 18 + dmx_len:
        return None

    needed_rgb = max(ambient_ch + 2, alert_ch + 2)
    if ambient_ch < 1 or alert_ch < 1 or dmx_len < needed_rgb:
        return None

    dmx = pkt[18 : 18 + dmx_len]
    a, b = ambient_ch - 1, alert_ch - 1
    if fx_ch >= 1 and dmx_len >= fx_ch + 2:
        f = fx_ch - 1
        fx = (dmx[f], dmx[f + 1], dmx[f + 2])
    else:
        fx = (0, 0, 0)
    return (dmx[a], dmx[a + 1], dmx[a + 2], dmx[b], dmx[b + 1], dmx[b + 2], fx[0], fx[1], fx[2])


class SLClient:
    """Persistent keep-alive HTTPS client with latest-state-wins background worker."""

    def __init__(self, url: str = "", token: str = "", url_file: str = "") -> None:
        self._cond = threading.Condition()
        self._url = url.strip()
        self._token = token
        self._url_file = url_file
        self._legacy_6ch = False
        self._pending: StateTuple | None = None
        self._last_sent: StateTuple | None = None
        self._stop = False
        self._conn: http.client.HTTPSConnection | None = None
        self._conn_key: tuple[str, int] | None = None
        self._ssl_ctx = ssl.create_default_context()

    def set_url(self, new_url: str) -> None:
        clean = new_url.strip()
        if not is_valid_sl_url(clean):
            raise ValueError(f"Rejected non-SL URL: {clean}")
        if self._url_file:
            tmp = f"{self._url_file}.tmp"
            with open(tmp, "w", encoding="ascii") as fh:
                fh.write(clean + "\n")
            os.replace(tmp, self._url_file)
        with self._cond:
            self._url = clean
            self._legacy_6ch = False
            if self._last_sent is not None and self._pending is None:
                self._pending = self._last_sent
            self._last_sent = None
            self._cond.notify_all()
        print(f"Updated SL target URL: {clean}", flush=True)

    def submit(self, state: StateTuple) -> None:
        with self._cond:
            if state != self._last_sent:
                self._pending = state
                self._cond.notify()

    def close(self) -> None:
        with self._cond:
            self._stop = True
            self._cond.notify_all()
        self._drop_conn()

    def _drop_conn(self) -> None:
        if self._conn is not None:
            try:
                self._conn.close()
            except OSError:
                pass
            self._conn = None
            self._conn_key = None

    def _send_once(self, url: str, values: tuple[int, ...]) -> int:
        parsed = urllib.parse.urlsplit(url)
        host = parsed.hostname or ""
        port = parsed.port or 443
        path = parsed.path or "/"
        if self._token:
            q = f"{parsed.query}&token={urllib.parse.quote(self._token)}" if parsed.query else f"token={urllib.parse.quote(self._token)}"
            path = f"{path}?{q}"
        elif parsed.query:
            path = f"{path}?{parsed.query}"

        key = (host, port)
        if self._conn is None or self._conn_key != key:
            self._drop_conn()
            self._conn = http.client.HTTPSConnection(host, port, timeout=2.5, context=self._ssl_ctx)
            self._conn_key = key

        payload = ",".join(str(v) for v in values).encode("ascii")
        headers = {
            "Content-Type": "text/plain",
            "Content-Length": str(len(payload)),
            "Connection": "keep-alive",
        }
        if self._token:
            headers["X-Bridge-Token"] = self._token

        assert self._conn is not None
        self._conn.request("POST", path, body=payload, headers=headers)
        resp = self._conn.getresponse()
        resp.read()  # Drain body so the keep-alive socket can be reused.
        return resp.status

    def post_now(self, state: StateTuple) -> bool:
        with self._cond:
            url = self._url
            legacy = self._legacy_6ch
        if not url:
            return False

        values: tuple[int, ...] = state[:6] if legacy else state
        # shortcut: reconnect once per send on stale keep-alive socket; worker loop retries on next state change if sim is offline.
        for attempt in range(2):
            try:
                status = self._send_once(url, values)
                if status == 400 and not legacy:
                    print(
                        "SL returned 400 for 9-channel payload; falling back to 6-channel CSV until LSL is updated.",
                        file=sys.stderr,
                        flush=True,
                    )
                    with self._cond:
                        self._legacy_6ch = True
                    legacy = True
                    values = state[:6]
                    status = self._send_once(url, values)
                return 200 <= status < 300
            except (http.client.HTTPException, ssl.SSLError, TimeoutError, OSError) as exc:
                self._drop_conn()
                if attempt == 1:
                    print(f"SL POST failed: {exc}", file=sys.stderr, flush=True)
        return False

    def run_worker(self, hz: float) -> None:
        min_interval = 1.0 / hz
        last_send_ts = 0.0
        while True:
            with self._cond:
                while not self._stop and (self._pending is None or not self._url):
                    self._cond.wait(timeout=0.5)
                if self._stop:
                    return
                wait_for = min_interval - (time.monotonic() - last_send_ts)
                if wait_for > 0:
                    self._cond.wait(timeout=wait_for)
                    if self._stop:
                        return
                state = self._pending
                if state is None or not self._url:
                    continue

            if self.post_now(state):
                with self._cond:
                    self._last_sent = state
                    if self._pending == state:
                        self._pending = None
            last_send_ts = time.monotonic()


def start_http_server(
    bind: str,
    port: int,
    client: SLClient,
    token: str,
    mtx_port: int = 8889,
) -> http.server.ThreadingHTTPServer:
    """Serve GET /player (low-latency WebRTC wrapper) and POST /register (SL URL auto-sync)."""
    rendered_html = PLAYER_HTML.replace("__MTX_PORT__", str(mtx_port)).encode("utf-8")

    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, fmt: str, *args: object) -> None:
            return

        def do_GET(self) -> None:
            path = urllib.parse.urlsplit(self.path).path
            if path in ("/", "/player", "/mainscreen"):
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Content-Length", str(len(rendered_html)))
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                self.wfile.write(rendered_html)
            elif path == "/health":
                self.send_response(200)
                self.send_header("Content-Type", "text/plain")
                self.end_headers()
                self.wfile.write(b"ok")
            else:
                self.send_error(404)

        def do_POST(self) -> None:
            split = urllib.parse.urlsplit(self.path)
            if split.path != "/register":
                self.send_error(404)
                return
            qs = urllib.parse.parse_qs(split.query)
            provided = self.headers.get("X-Bridge-Token", "") or (qs.get("token", [""])[0])
            if token and provided != token:
                self.send_error(403, "Forbidden")
                return
            length = int(self.headers.get("Content-Length", "0") or "0")
            if length <= 0 or length > 512:
                self.send_error(400, "Invalid length")
                return
            raw_url = self.rfile.read(length).decode("utf-8", errors="replace").strip()
            try:
                client.set_url(raw_url)
            except ValueError as exc:
                self.send_error(400, str(exc))
                return
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.end_headers()
            self.wfile.write(b"OK")

    srv = http.server.ThreadingHTTPServer((bind, port), Handler)
    t = threading.Thread(target=srv.serve_forever, daemon=True)
    t.start()
    return srv


def run_demo(client: SLClient) -> int:
    """Send sample lighting + FX states (Cruising, Shields+Sparks, Red Alert+Fire+Hit, Off) to SL."""
    samples: list[tuple[str, StateTuple]] = [
        ("Normal cruise", (95, 110, 135, 0, 20, 65, 0, 0, 0)),
        ("Shields up + 20% damage sparks", (55, 90, 175, 0, 130, 255, 20, 0, 64)),
        ("Red alert + 60% fire + hull hit", (45, 6, 6, 255, 0, 0, 60, 200, 128)),
        ("All off", (0, 0, 0, 0, 0, 0, 0, 0, 0)),
    ]
    for label, state in samples:
        print(f"Sending {label}: {state}")
        if not client.post_now(state):
            return 1
        time.sleep(4.0)
    return 0


def run_bridge(args: argparse.Namespace, client: SLClient) -> int:
    """Bind Art-Net UDP socket and dispatch parsed states to background SL worker."""
    srv = None
    if args.http_port > 0:
        srv = start_http_server(args.bind, args.http_port, client, args.token, args.mtx_port)
        print(f"HTTP server listening on {args.bind}:{args.http_port} (/player, /register)", flush=True)

    worker = threading.Thread(target=client.run_worker, args=(args.hz,), daemon=True)
    worker.start()

    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind((args.bind, args.port))
    sock.settimeout(0.5)

    print(
        f"Listening for Art-Net UDP on {args.bind}:{args.port} "
        f"(universe={args.universe}, ambient={args.ambient_ch}, alert={args.alert_ch}, fx={args.fx_ch}, max_hz={args.hz})",
        flush=True,
    )
    try:
        while True:
            try:
                pkt, _ = sock.recvfrom(1024)
                parsed = parse_artnet_dmx(pkt, args.universe, args.ambient_ch, args.alert_ch, args.fx_ch)
                if parsed is not None:
                    client.submit(parsed)
            except TimeoutError:
                pass
    except KeyboardInterrupt:
        return 0
    finally:
        sock.close()
        client.close()
        if srv is not None:
            srv.shutdown()


def _make_packet(universe: int, dmx: bytes, opcode: int = ARTNET_OP_DMX) -> bytes:
    return (
        ARTNET_HEADER
        + struct.pack("<HHBBH", opcode, 14, 0, 0, universe)
        + struct.pack(">H", len(dmx))
        + dmx
    )


def run_self_test() -> int:
    """Verify Art-Net OpDmx 6/9-channel parsing, URL SSRF guard, and /register + /player HTTP server."""
    dmx9 = bytes([10, 20, 30, 255, 0, 128, 60, 200, 128])
    assert parse_artnet_dmx(_make_packet(0, dmx9)) == (10, 20, 30, 255, 0, 128, 60, 200, 128)

    dmx6 = bytes([10, 20, 30, 255, 0, 128])
    assert parse_artnet_dmx(_make_packet(0, dmx6)) == (10, 20, 30, 255, 0, 128, 0, 0, 0)

    assert parse_artnet_dmx(_make_packet(0, dmx9), ambient_ch=4, alert_ch=7, fx_ch=1) == (
        255, 0, 128, 60, 200, 128, 10, 20, 30
    )
    assert parse_artnet_dmx(_make_packet(1, dmx9), universe=0) is None
    assert parse_artnet_dmx(_make_packet(0, dmx9, opcode=0x2000)) is None
    assert parse_artnet_dmx(b"Art-Net\x00\x00\x50") is None
    assert parse_artnet_dmx(_make_packet(0, bytes([1, 2, 3]))) is None

    ok_url = "https://simhost-047c5572144daf8e2.agni.secondlife.io:12043/cap/0328fe52-9af7-3abc-aae2-fb28aa8728ee"
    assert is_valid_sl_url(ok_url)
    assert not is_valid_sl_url("http://simhost-047c5572144daf8e2.agni.secondlife.io:12043/cap/0328fe52-9af7-3abc-aae2-fb28aa8728ee")
    assert not is_valid_sl_url("https://192.168.0.2:8006/cap/0328fe52-9af7-3abc-aae2-fb28aa8728ee")
    assert not is_valid_sl_url("https://evil.example.com/cap/0328fe52-9af7-3abc-aae2-fb28aa8728ee")

    client = SLClient(token="secret123")
    srv = start_http_server("127.0.0.1", 0, client, token="secret123", mtx_port=8889)
    port = srv.server_address[1]
    try:
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
        conn.request("GET", "/player")
        r = conn.getresponse()
        body = r.read().decode("utf-8")
        assert r.status == 200 and "playoutDelayHint" in body and "object-fit: fill" in body

        conn.request("POST", "/register", body=ok_url.encode(), headers={"X-Bridge-Token": "wrong"})
        r = conn.getresponse()
        r.read()
        assert r.status == 403

        conn.request("POST", "/register", body=b"https://127.0.0.1/bad", headers={"X-Bridge-Token": "secret123"})
        r = conn.getresponse()
        r.read()
        assert r.status == 400

        conn.request("POST", "/register?token=secret123", body=ok_url.encode())
        r = conn.getresponse()
        r.read()
        assert r.status == 200 and client._url == ok_url
        conn.close()
    finally:
        srv.shutdown()
        client.close()

    print("self-test passed")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Bridge Artemis Art-Net DMX to Second Life.")
    parser.add_argument("--url", default="", help="Initial Second Life llRequestSecureURL HTTPS endpoint")
    parser.add_argument("--url-file", default="", help="File storing persisted SL HTTPS endpoint")
    parser.add_argument("--token", default="", help="Optional X-Bridge-Token shared secret")
    parser.add_argument("--bind", default="0.0.0.0", help="Bind address (default: 0.0.0.0)")
    parser.add_argument("--port", type=int, default=6454, help="Art-Net UDP port (default: 6454)")
    parser.add_argument("--http-port", type=int, default=8890, help="HTTP port for /player & /register (0 to disable)")
    parser.add_argument("--mtx-port", type=int, default=8889, help="MediaMTX WebRTC port for /player (default: 8889)")
    parser.add_argument("--universe", type=int, default=0, help="Art-Net universe (default: 0)")
    parser.add_argument("--ambient-ch", type=int, default=1, help="1-based start channel for ambient RGB")
    parser.add_argument("--alert-ch", type=int, default=4, help="1-based start channel for alert RGB")
    parser.add_argument("--fx-ch", type=int, default=7, help="1-based start channel for FX (damage, impact, shield)")
    parser.add_argument("--hz", type=float, default=12.0, help="Max SL HTTP updates/sec (default: 12.0)")
    parser.add_argument("--demo", action="store_true", help="Send sample lighting + FX states and exit")
    parser.add_argument("--self-test", action="store_true", help="Run self-tests and exit")
    args = parser.parse_args(argv)

    if args.self_test:
        return run_self_test()
    if args.hz <= 0:
        parser.error("--hz must be positive")

    initial_url = args.url.strip()
    if not initial_url and args.url_file and os.path.exists(args.url_file):
        with open(args.url_file, encoding="ascii", errors="ignore") as fh:
            initial_url = fh.read().strip()

    if initial_url and not is_valid_sl_url(initial_url):
        parser.error(f"Invalid Second Life capability URL: {initial_url}")
    if not initial_url and args.http_port <= 0:
        parser.error("Provide --url, --url-file, or enable --http-port for /register")

    client = SLClient(url=initial_url, token=args.token, url_file=args.url_file)
    if args.demo:
        if not initial_url:
            parser.error("--demo requires --url or --url-file")
        try:
            return run_demo(client)
        finally:
            client.close()
    return run_bridge(args, client)


if __name__ == "__main__":
    sys.exit(main())
