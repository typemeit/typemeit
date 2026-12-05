#!/usr/bin/env python3
"""Serves web/ on localhost the way Cloudflare serves it (/models finds
models.html), and renders /models from a chosen dataset with a toggle at the
bottom of the page, so the page can be looked at with worst-case data. Nothing
in this folder ships: web/ is the site, and this sits outside it.

    python3 Scripts/break-ui/web/serve.py [port]
    open http://127.0.0.1:8795/models?data=worst

?data= picks the dataset: demo (docs/model-trials.json as it is), worst
(worst-case.json beside this file), empty, one, huge. Each goes through
Scripts/model-trials.py's load() and page(), the same path the real JSON takes.
"""
import html
import http.server
import importlib.util
import json
import pathlib
import sys
import tempfile
import threading
import urllib.parse
from datetime import date, timedelta

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent.parent.parent
WEB = ROOT / "web"
WORST = HERE / "worst-case.json"

spec = importlib.util.spec_from_file_location("model_trials", ROOT / "Scripts" / "model-trials.py")
model_trials = importlib.util.module_from_spec(spec)
spec.loader.exec_module(model_trials)
DEMO = model_trials.SOURCE

# Huge is the real log repeated, each copy a quarter older, as if the page had
# kept growing at its current rate.
HUGE_COPIES = 5
HUGE_SHIFT = timedelta(days=91)

# render() points model_trials.SOURCE at a temporary file; one request at a time.
SOURCE_LOCK = threading.Lock()

STATES = [("demo", "Demo"), ("worst", "Worst case"), ("empty", "Empty"), ("one", "One"), ("huge", "Huge")]


def dataset(state):
    demo = json.loads(DEMO.read_text())
    worst = json.loads(WORST.read_text())
    if state == "worst":
        return worst
    if state == "empty":
        return {**demo, "inUse": [], "trials": []}
    if state == "one":
        return {**worst, "inUse": worst["inUse"][:1], "trials": worst["trials"][:1]}
    if state == "huge":
        trials = [
            {**trial, "date": (date.fromisoformat(trial["date"]) - HUGE_SHIFT * copy).isoformat()}
            for copy in range(HUGE_COPIES) for trial in demo["trials"]
        ]
        return {**demo, "trials": trials}
    return demo


def toggle(current):
    links = "".join(
        f'<a href="?data={key}"{" aria-current=true" if key == current else ""}>{label}</a>'
        for key, label in STATES
    )
    return f"""<nav id="break-ui" aria-label="Data">{links}</nav>
<style>
#break-ui {{ position: fixed; left: 50%; bottom: 12px; transform: translateX(-50%); z-index: 2147483647;
  display: flex; gap: 2px; padding: 2px; border-radius: 8px; background: #e2e2e2;
  font: 500 12px/1 -apple-system, BlinkMacSystemFont, system-ui, sans-serif; letter-spacing: 0; }}
#break-ui a {{ padding: 6px 9px; border-radius: 6px; color: #5a5a5a; text-decoration: none; white-space: nowrap; transition: none; }}
#break-ui a[aria-current] {{ background: #fff; color: #111; box-shadow: 0 1px 2px rgba(0, 0, 0, 0.18); }}
</style>
"""


def render(state):
    """The models page built from the state's dataset, or the generator's
    refusal if it rejects the data."""
    with SOURCE_LOCK, tempfile.TemporaryDirectory() as folder:
        source = pathlib.Path(folder) / "model-trials.json"
        source.write_text(json.dumps(dataset(state), ensure_ascii=False))
        model_trials.SOURCE = source
        try:
            page = model_trials.page(model_trials.load())
        except (SystemExit, Exception) as error:
            message = html.escape(f"{type(error).__name__}: {error}")
            page = ('<!doctype html><html lang="en" data-theme="dark"><head><meta charset="utf-8">'
                    '<meta name="viewport" content="width=device-width, initial-scale=1">'
                    '<link rel="stylesheet" href="legal.css"></head><body><main>'
                    f'<p class="meta">Scripts/model-trials.py refused this data</p><p>{message}</p>'
                    '</main></body></html>')
        finally:
            model_trials.SOURCE = DEMO
    return page.replace("</body>", toggle(state) + "</body>")


class Handler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=str(WEB), **kwargs)

    def do_GET(self):
        url = urllib.parse.urlsplit(self.path)
        if url.path in ("/models", "/models.html"):
            state = urllib.parse.parse_qs(url.query).get("data", ["demo"])[0]
            body = render(state if state in dict(STATES) else "demo").encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if url.path != "/" and "." not in url.path.rsplit("/", 1)[-1] and (WEB / f"{url.path[1:]}.html").is_file():
            self.path = f"{url.path}.html" + (f"?{url.query}" if url.query else "")
        super().do_GET()

    def end_headers(self):
        self.send_header("Cache-Control", "no-store")
        super().end_headers()

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8795
    print(f"http://127.0.0.1:{port}/models?data=worst")
    http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
