#!/usr/bin/env python3
"""HTTP sidecar for the Fleet-Clean tagger, using the model card's own fleet_clean.py (PyTorch).

  sidecar_fleet.py <fleet_clean.py> <port> <pidfile> [device]

POST /clean {"text"}: the transcript with the words the tagger deletes removed and its punctuation and case
fixes applied. The tagger has no guard of its own beyond never writing a word, so "ours" and "card" are the same.
"""
import importlib.util
import json
import os
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

script, port, pidfile = sys.argv[1], int(sys.argv[2]), sys.argv[3]
device = sys.argv[4] if len(sys.argv) > 4 else None
spec = importlib.util.spec_from_file_location("fleet_clean", script)
card = importlib.util.module_from_spec(spec)
spec.loader.exec_module(card)
tagger = card.Tagger(device=device)
open(pidfile, "w").write(str(os.getpid()))
print("device", tagger.device, flush=True)


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.end_headers(); self.wfile.write(b"ok")

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        out = json.dumps({"text": tagger.clean(body["text"])[0]}).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers()
        self.wfile.write(out)

    def log_message(self, *args):
        pass


HTTPServer(("127.0.0.1", port), Handler).serve_forever()
