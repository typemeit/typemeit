#!/usr/bin/env python3
"""HTTP sidecar for LvW-Dictate-Cleanup-0.9B on llama-server, using the model card's own dictate_gguf.py.

  sidecar_lvw.py <dictate_gguf.py> <model.gguf> <port> <pidfile>

POST /clean {"text", "guards": "ours" | "card"}: "ours" returns the model's raw output chunk by chunk (the app's
guards judge it); "card" runs the card's deletion check and word-count fallback as well.
"""
import importlib.util
import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

script, gguf, port, pidfile = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]
spec = importlib.util.spec_from_file_location("dictate_gguf", script)
card = importlib.util.module_from_spec(spec)
spec.loader.exec_module(card)
llama = card.Server("llama-server", gguf)
open(pidfile, "w").write(str(llama.proc.pid))


def clean(text, guards):
    if guards == "card":
        return card.clean_transcript(text, llama.generate)["text"]
    parts = [llama.generate(card.render(c), min(768, 3 * len(c.split()) + 24)).split(card.END)[0].strip()
             for c in card.chunks(text)]
    return " ".join(parts)


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.end_headers(); self.wfile.write(b"ok")

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        out = json.dumps({"text": clean(body["text"], body.get("guards", "ours"))}).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json"); self.end_headers()
        self.wfile.write(out)

    def log_message(self, *args):
        pass


HTTPServer(("127.0.0.1", port), Handler).serve_forever()
