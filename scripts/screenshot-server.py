#!/usr/bin/env python3
"""Mock Sunshine server for App Store screenshots (Codemagic `ios-screenshots`).

A Debug build launched with `-screenshot <scene> -screenshotServer http://127.0.0.1:8765`
signs in here. Everything is made up: example.com partners, no real user data,
and alerts worded as the server words them, nothing explicit.

    python3 scripts/screenshot-server.py [port]
"""
import json
import sys
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

NOW = datetime.now(timezone.utc)


def at(**delta):
    return (NOW - timedelta(**delta)).strftime("%Y-%m-%dT%H:%M:%S.000Z")


SETTINGS = {
    "name": "Daniel",
    "tz": "America/Chicago",
    "digest_freq": "weekly",
    "digest_hour": 8,
    "thresholds": {"digest": 0.45, "urgent": 0.80},
    "test_until": None,
    "developer": False,
}

PARTNERS = [
    {"id": "p1", "email": "mark.ellis@example.com", "status": "active"},
    {"id": "p2", "email": "pastor.james@example.com", "status": "active"},
]

REPORTS = {
    "days": 30,
    "items": [
        {
            "id": "r1", "at": at(hours=3, minutes=12), "where": "Screen share — Browser",
            "what": "explicit content in an image", "evidence": "confirmed on a second look, two models agreed",
            "confidence": "very likely (88% confidence)", "tier": "urgent", "test": False,
            "status": "emailed", "reported_at": None, "false_alarm": False, "false_alarm_locked": False,
        },
        {
            "id": "r2", "at": at(days=1, hours=2), "where": "Safari — photos.example.com",
            "what": "swimwear in an image", "evidence": "seen once",
            "confidence": "likely (64% confidence)", "tier": "digest", "test": False,
            "status": "next_report", "reported_at": None, "false_alarm": True, "false_alarm_locked": False,
        },
        {
            "id": "r3", "at": at(days=2, hours=5), "where": "Safari — search.example.com",
            "what": "a listed word in a search", "evidence": "",
            "confidence": "", "tier": "digest", "test": False,
            "status": "next_report", "reported_at": None, "false_alarm": False, "false_alarm_locked": False,
        },
    ],
}

DEVICES = [
    {"id": "d1", "platform": "ios", "name": "iPhone", "sharing": True, "last_sync_at": at(seconds=20)},
    {"id": "d2", "platform": "ios", "name": "iPad", "sharing": True, "last_sync_at": at(minutes=14)},
    {"id": "d3", "platform": "macos", "name": "MacBook Air", "sharing": True, "last_sync_at": at(hours=1)},
    {"id": "d4", "platform": "windows", "name": "Family PC", "sharing": True, "last_sync_at": at(hours=3)},
]

ROUTES = {
    ("GET", "/v1/settings"): SETTINGS,
    ("PUT", "/v1/settings"): SETTINGS,
    ("POST", "/v1/sync"): {"settings": SETTINGS},
    ("GET", "/v1/partners"): {"items": PARTNERS},
    ("GET", "/v1/reports"): REPORTS,
    ("GET", "/v1/devices"): {"items": DEVICES},
    ("POST", "/v1/monitoring"): {"ok": True, "emailed": False},
}


class Handler(BaseHTTPRequestHandler):
    def answer(self, method):
        length = int(self.headers.get("Content-Length") or 0)
        if length:
            self.rfile.read(length)
        body = ROUTES.get((method, self.path.split("?")[0]))
        status = 200 if body is not None else 404
        data = json.dumps(body if body is not None else {"error": "not_found"}).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        self.answer("GET")

    def do_POST(self):
        self.answer("POST")

    def do_PUT(self):
        self.answer("PUT")

    def do_DELETE(self):
        self.answer("DELETE")


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8765
    ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
