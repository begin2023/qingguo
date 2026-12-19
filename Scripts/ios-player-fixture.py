import json
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import re
import sys
import uuid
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
        if not self.authorized():
            self.respond({"error": "需要配对凭据"}, 401)
            return
        path = urlsplit(self.path).path
        match = re.fullmatch(r"/v1/media/(demo|demo-2)", path)
        if not match or match.group(1) in deleted:
            self.respond({"error": "视频不存在"}, 404)
            return
        media_id = match.group(1)
        deleted.add(media_id)
        records.pop(media_id, None)
        self.send_response(204)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def authorized(self):
        return session.get("approved") and self.headers.get("Authorization") == session.get("authorization")

    def do_POST(self):
        data = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
        if self.path == "/v1/connect":
            auth = self.headers.get("Authorization")
            if not auth or data.get("trustID") != trust_id or session.setdefault("authorization", auth) != auth:
                self.respond({"error": "设备不匹配"}, 403)
                return
            session["requests"] += 1
            if trust and session["requests"] < 5:
                self.respond({"confirmation": "5732"}, 202)
                return
            session["approved"] = True
            self.send_response(204)
            self.end_headers()
        elif not self.authorized():
            self.respond({"error": "未授权"}, 401)
        elif self.path == "/v1/sync":
            if trust:
                drama = dict(id="demo-online", title="接力测试", count=6, score="", synopsis="", cover="")
                record = dict(drama=drama, episode=3, seconds=21, duration=90, updatedAt=812345678.75)
                data["history"] = [dict(id=drama["id"], value=record, updatedAt=record["updatedAt"])]
            self.respond({"revision": 1, "snapshot": data})
        elif self.path == "/v1/playback":
            self.log_message("playing=%s", data["playing"])
            self.send_response(204)
            self.end_headers()
        elif self.path == "/v1/progress":
            media_id = data["mediaID"]
            revision = records.get(media_id, {}).get("revision", 0)
            concurrent_updates = {0: 10, 1: 20, 3: 30}
            if handoff and media_id == "demo-2" and revision in concurrent_updates:
                records[media_id] = mac_record(media_id, revision + 1, concurrent_updates[revision])
                revision += 1
            if data.get("baseRevision", 0) != revision:
                self.respond({"error": "进度已更新", "current": records.get(media_id)}, 409)
                return
            record = dict(data, revision=revision + 1, updatedAt=timestamp, updatedBy="sim")
            records[media_id] = record
            self.respond(record)
        else:
            self.send_error(404)

    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/v1/info":
            self.respond({"name": "测试 Mac", "protocolVersion": 3, "trustID": trust_id})
        elif not self.authorized() and urlsplit(self.path).query != "token=" + str(session.get("authorization", ""))[7:]:
            self.respond({"error": "未授权"}, 401)
        elif path == "/v1/media":
            items = [
                {"id": "demo", "name": "Demo.mp4", "relativePath": "Demo.mp4",
                 "size": len(clip), "modifiedAt": timestamp},
                {"id": "demo-2", "name": "Demo-2.mp4", "relativePath": "Demo-2.mp4",
                 "size": len(clip), "modifiedAt": timestamp},
            ]
            self.respond({"items": [] if trust else [item for item in items if item["id"] not in deleted]})
        elif path == "/v1/progress":
            previous = records.get("demo")
            if handoff and previous and previous["updatedBy"] == "sim" and previous["seconds"] < 35:
                records["demo"] = mac_record("demo", previous["revision"] + 1, 35)
            self.respond({"items": list(records.values())})
            if handoff and not records:
                records["demo"] = mac_record("demo", 1, 15)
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


def mac_record(media_id, revision, seconds):
    return dict(mediaID=media_id, revision=revision, seconds=seconds, duration=45,
                completed=False, updatedAt=timestamp, updatedBy="mac")


if __name__ == "__main__":
    timestamp = "2026-01-01T00:00:00Z"
    handoff = "--handoff" in sys.argv[2:]
    trust = "--trust" in sys.argv[2:]
    trust_id = str(uuid.uuid4())
    session = {"requests": 0}
    records = {}
    deleted = set()
    clip = Path(sys.argv[1]).read_bytes()
    with HTTPServer(("127.0.0.1", 0), PlayerFixture) as server:
        print(server.server_port, flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
