"""Fake IPTV panel for the HLS stabilizer tests (local only, no real data).

Usage: python3 scripts/fake_hls_panel.py <dir with seg0.ts ... segN.ts> [port=8791]
The segments are 10 s MPEG-TS files, e.g. the first 16 of the public Mux
stream listed in samples/demo.m3u.

/live/<id>.m3u8?mode=<mode>  -> 302 to /hls/<session>/index.m3u8
/hls/<session>/index.m3u8    -> live window of 3 x 10 s segments
    querytoken: like a real panel: fixed path, fresh token in the query on
                every reload (AVPlayer alone fails with -12312)
    token:      fresh token in the segment's directory on every reload
    tokenname:  fresh token inside the segment's file name
    renumber:   stable URIs, every other reload shifts MEDIA-SEQUENCE
    hevc:       segments start with a PAT/PMT declaring HEVC + AAC
/seg/...                     -> media segments
"""
import os
import secrets
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

MEDIA = sys.argv[1]
PORT = int(sys.argv[2]) if len(sys.argv) > 2 else 8791
COUNT = len([f for f in os.listdir(MEDIA) if f.endswith(".ts")])
WINDOW, DURATION = 3, 10
sessions = {}  # session -> [t0, mode, reloads]


def ts_packet(pid, section):
    head = bytes([0x47, 0x40 | (pid >> 8), pid & 0xFF, 0x10, 0x00])
    return head + section + b"\xff" * (188 - len(head) - len(section))


# A PAT + PMT declaring HEVC (0x24) + AAC (0x0f), put before each "hevc"
# segment: the first PMT the app reads says HEVC.
HEVC_TABLES = ts_packet(0, bytes([0x00, 0xB0, 13, 0, 1, 0xC1, 0, 0, 0, 1, 0xE1, 0x00, 0, 0, 0, 0])) + ts_packet(
    0x100, bytes([0x02, 0xB0, 23, 0, 1, 0xC1, 0, 0, 0xE1, 0x01, 0xF0, 0,
                  0x24, 0xE1, 0x01, 0xF0, 0, 0x0F, 0xE1, 0x02, 0xF0, 0, 0, 0, 0, 0]))


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        sys.stderr.write("%s\n" % (fmt % args))

    def send(self, code, body=b"", ctype="text/plain", headers=None):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        url = urlparse(self.path)
        parts = [p for p in url.path.split("/") if p]
        if url.path == "/health":
            return self.send(200, b"ok")
        if parts[:1] == ["live"]:
            mode = parse_qs(url.query).get("mode", ["token"])[0]
            session = secrets.token_hex(6)
            sessions[session] = [time.time(), mode, 0]
            return self.send(302, headers={"Location": "/hls/%s/index.m3u8" % session})
        if parts[:1] == ["hls"] and len(parts) == 3 and parts[1] in sessions:
            t0, mode, reloads = sessions[parts[1]]
            sessions[parts[1]][2] = reloads + 1
            first = min(int((time.time() - t0) / DURATION), COUNT - WINDOW)
            sequence = first + (1 if mode == "renumber" and reloads % 2 == 1 else 0)
            lines = ["#EXTM3U", "#EXT-X-VERSION:3", "#EXT-X-TARGETDURATION:%d" % DURATION,
                     "#EXT-X-MEDIA-SEQUENCE:%d" % sequence]
            for n in range(first, first + WINDOW):
                token = secrets.token_hex(4) if mode in ("token", "tokenname") else "fixed"
                name = "seg_%d_%s.ts" % (n, token) if mode == "tokenname" else "seg_%d.ts" % n
                if mode == "hevc":
                    uri = "/seg/hevc/seg_%d.ts" % n
                elif mode == "querytoken":
                    uri = "/seg/fixed/stream.ts?tok=%s&s=%d" % (secrets.token_hex(16), n)
                else:
                    uri = "/seg/%s/%s" % (token, name)
                lines += ["#EXTINF:%d.000," % DURATION, uri]
            return self.send(200, ("\n".join(lines) + "\n").encode(), "application/vnd.apple.mpegurl")
        if parts[:1] == ["seg"] and len(parts) == 3 and (parts[2].startswith("seg_") or parts[2] == "stream.ts"):
            if parts[2] == "stream.ts":
                n = int(parse_qs(url.query)["s"][0])
            else:
                n = int(parts[2][4:-3].split("_")[0])
            with open(os.path.join(MEDIA, "seg%d.ts" % n), "rb") as f:
                data = f.read()
            if parts[1] == "hevc":
                data = HEVC_TABLES + data
            return self.send(200, data, "video/mp2t")
        return self.send(404)


ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
