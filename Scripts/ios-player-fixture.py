import json
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import re
import sys
from urllib.parse import urlsplit


class PlayerFixture(BaseHTTPRequestHandler):
    def respond(self, data, status=200):
        body = json.dumps(data).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_DELETE(self):
        if self.headers.get("Authorization") != "Bearer fixture":
            self.respond({"error": "需要配对凭据"}, 401)
            return
        path = urlsplit(self.path).path
        match = re.fullmatch(r"/v1/media/(demo|demo-2)", path)
        if not match or match.group(1) in deleted:
            self.respond({"error": "视频不存在"}, 404)
            return
        media_id = match.group(1)
        deleted.add(media_id)
        records[:] = [record for record in records if record.get("mediaID") != media_id]
        self.send_response(204)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_POST(self):
        data = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
        if self.path == "/v1/connect":
            self.respond({"device": {"id": "sim", "name": "Simulator", "pairedAt": timestamp}, "token": "fixture"})
        elif self.path == "/v1/progress":
            record = dict(data, revision=len(records) + 1, updatedAt=timestamp, updatedBy="sim")
            records.append(record)
            self.respond(record)
        else:
            self.send_error(404)

    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/v1/info":
            self.respond({"name": "Test Mac", "protocolVersion": 1, "requiresPairing": False, "directConnect": True})
        elif path == "/v1/media":
            items = [
                {"id": "demo", "name": "Demo.mp4", "relativePath": "Demo.mp4",
                 "size": len(clip), "modifiedAt": timestamp},
                {"id": "demo-2", "name": "Demo-2.mp4", "relativePath": "Demo-2.mp4",
                 "size": len(clip), "modifiedAt": timestamp},
            ]
            self.respond({"items": [item for item in items if item["id"] not in deleted]})
        elif path == "/v1/progress":
            self.respond({"items": [
                record for record in records if record.get("mediaID") not in deleted
            ][-1:]})
        elif re.fullmatch(r"/v1/media/(demo|demo-2)/stream", path):
            media_id = path.split("/")[3]
            if media_id in deleted:
                self.respond({"error": "视频不存在"}, 404)
                return
            interval = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range", ""))
            start = int(interval[1]) if interval else 0
            end = min(len(clip) - 1, int(interval[2])) if interval and interval[2] else len(clip) - 1
            if start > end:
                self.send_error(416)
                return
            self.send_response(206 if interval else 200)
            if interval:
                self.send_header("Content-Range", f"bytes {start}-{end}/{len(clip)}")
            self.send_header("Content-Type", "video/mp4")
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Length", str(end - start + 1))
            self.end_headers()
            try:
                self.wfile.write(clip[start:end + 1])
            except BrokenPipeError:
                pass
        else:
            self.send_error(404)


if __name__ == "__main__":
    timestamp = "2026-01-01T00:00:00Z"
    records = []
    deleted = set()
    clip = Path(sys.argv[1]).read_bytes()
    with HTTPServer(("127.0.0.1", 0), PlayerFixture) as server:
        print(server.server_port, flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
