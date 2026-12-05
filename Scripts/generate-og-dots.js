#!/usr/bin/env node
// Draws the dot-screen link previews, from the app's own shader
// (web/puff.glsl.js) through Scripts/og/dots.html in headless Chromium:
//   web/og-dots.mp4  a seamless 10 s loop, 1280 x 672 at 30 fps; dots barely
//                    compress, so it is smaller than og.mp4 to stay a few MB
//   web/og-dots.png  its first frame, 2400 x 1260
// Requires: node with playwright, ffmpeg. Run from anywhere.
const { chromium } = require("playwright");
const { execFileSync } = require("child_process");
const fs = require("fs"), path = require("path"), http = require("http"), os = require("os");

const ROOT = path.resolve(__dirname, "..");
const FPS = 30, SECONDS = 10;

const server = http.createServer((req, res) => {
  const file = path.join(ROOT, decodeURIComponent(req.url.split("?")[0]));
  if (!file.startsWith(ROOT) || !fs.existsSync(file)) { res.writeHead(404); return res.end(); }
  res.writeHead(200, { "content-type": file.endsWith(".html") ? "text/html" : "text/javascript" });
  fs.createReadStream(file).pipe(res);
});

async function render(browser, query, phases, each) {
  const page = await browser.newPage({ viewport: { width: 400, height: 300 } });
  await page.goto(`http://127.0.0.1:${server.address().port}/Scripts/og/dots.html?${query}`);
  await page.waitForFunction(() => window.ready === true);
  for (let i = 0; i < phases.length; i++) {
    const url = await page.evaluate((p) => window.frame(p), phases[i]);
    each(i, Buffer.from(url.split(",")[1], "base64"));
  }
  await page.close();
}

(async () => {
  await new Promise((r) => server.listen(0, "127.0.0.1", r));
  const browser = await chromium.launch({ args: ["--use-gl=angle", "--use-angle=swiftshader", "--enable-unsafe-swiftshader"] });
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "og-dots-"));
  try {
    const n = FPS * SECONDS;
    // Frame n would be frame 0 again, so the loop stops one short of it.
    const phases = Array.from({ length: n }, (_, i) => (i / n) * 2 * Math.PI);
    await render(browser, "w=1280&h=672&pitch=20", phases, (i, png) => {
      fs.writeFileSync(path.join(tmp, `f${String(i).padStart(4, "0")}.png`), png);
      if (i % 30 === 0) process.stdout.write(`frame ${i}/${n}\r`);
    });
    execFileSync("ffmpeg", ["-y", "-loglevel", "error", "-framerate", String(FPS), "-i", path.join(tmp, "f%04d.png"),
      "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "28", "-preset", "slow", "-g", "300", "-movflags", "+faststart",
      path.join(ROOT, "web/og-dots.mp4")]);
    await render(browser, "w=2400&h=1260&pitch=27", [0], (_, png) => fs.writeFileSync(path.join(ROOT, "web/og-dots.png"), png));
    for (const f of ["web/og-dots.mp4", "web/og-dots.png"]) console.log(`wrote ${f} (${fs.statSync(path.join(ROOT, f)).size} bytes)`);
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
    await browser.close(); server.close();
  }
})();
