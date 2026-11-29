#!/usr/bin/env python3
"""A local stand-in for api.trakt.tv, for QA of Settings > Trakt and scrobbling (#2957). 127.0.0.1 only.

  python3 Scripts/qa-trakt-server.py [port] [logfile]   (then -qaTrakt http://127.0.0.1:<port>)

Device sign-in: /oauth/device/code hands out a code; /oauth/device/token answers 400 (pending) until
POST /qa/approve (or /qa/deny), then the tokens. Every request is appended to the log as one JSON line
(method, path, auth header, body), so a scrobble can be checked after playing.
"""
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8791
LOG = sys.argv[2] if len(sys.argv) > 2 else "trakt-mock.jsonl"
state = {"approved": False, "denied": False, "codes": 0, "tokens": 0}


class Handler(BaseHTTPRequestHandler):
    def _send(self, status, body=None):
        data = json.dumps(body).encode() if body is not None else b""
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _record(self, body):
        entry = {"t": round(time.time(), 3), "method": self.command, "path": self.path,
                 "auth": self.headers.get("Authorization"), "key": self.headers.get("trakt-api-key"), "body": body}
        with open(LOG, "a") as f:
            f.write(json.dumps(entry, ensure_ascii=False) + "\n")
        print(json.dumps(entry, ensure_ascii=False), flush=True)

    def _body(self):
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length else b""
        try:
            return json.loads(raw) if raw else None
        except ValueError:
            return raw.decode(errors="replace")

    def _tokens(self):
        state["tokens"] += 1
        n = state["tokens"]
        return {"access_token": f"access-{n}", "refresh_token": f"refresh-{n}", "expires_in": 86400,
                "token_type": "bearer", "scope": "public", "created_at": int(time.time())}

    def do_GET(self):
        self._record(None)
        if self.path == "/users/settings":
            return self._send(200, {"user": {"username": "yingxia-qa", "name": "Yingxia QA"}})
        if self.path == "/qa/state":
            return self._send(200, state)
        self._send(404, {"error": "not found"})

    def do_POST(self):
        body = self._body()
        self._record(body)
        path = self.path
        if path == "/oauth/device/code":
            state["codes"] += 1
            state["approved"] = state["denied"] = False
            return self._send(200, {"device_code": f"device-{state['codes']}", "user_code": "5A8C2F1D",
                                    "verification_url": "https://trakt.tv/activate", "expires_in": 600, "interval": 2})
        if path == "/oauth/device/token":
            if state["denied"]:
                return self._send(418)
            if not state["approved"]:
                return self._send(400)
            state["approved"] = False
            return self._send(200, self._tokens())
        if path == "/oauth/token":
            return self._send(200, self._tokens())
        if path == "/oauth/revoke":
            return self._send(200, {})
        if path.startswith("/scrobble/"):
            action = path.rsplit("/", 1)[-1]
            return self._send(201, {"id": 1, "action": "scrobble" if action == "stop" and (body or {}).get("progress", 0) >= 80 else action,
                                    "progress": (body or {}).get("progress")})
        if path == "/qa/approve":
            state["approved"] = True
            return self._send(200, state)
        if path == "/qa/deny":
            state["denied"] = True
            return self._send(200, state)
        self._send(404, {"error": "not found"})

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
