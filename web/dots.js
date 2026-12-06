"use strict";
// Draws the app's dot screen (tone and dotCover in PUFF_GLSL, from
// puff.glsl.js) behind a page's panels, across the window's full width. It is
// one field over the whole page, so the dots run on across the borders between
// panels and each panel shows its own part of it; it fades out where the run
// of panels starts and ends. Dots shrink to nothing near the elements matching
// `clear`, so the words sit on clean paper. The field slides slowly across
// the page while it changes shape, so the dots swell and shrink where they
// stand and the clear space round the words never moves; with reduced motion
// it holds still.
//
// One WebGL context draws every panel: a pass at one texel per dot works out
// each dot's size, a pass per pixel draws the dots, and the result is copied
// into the panel's own canvas. Only panels near the window are drawn, and a
// panel's canvas is emptied once it is off screen.
(function () {
  const FADE = 140;     // CSS px from a cleared element over which dots shrink to nothing
  const EDGE = 48;      // the same where the run of panels starts and ends
  const FIELD = 900;    // CSS px per unit of the noise field
  const PERIOD = 24;    // seconds per loop of the field's change of shape
  const DRIFT = [18, -6]; // CSS px a second the field slides: right and up
  const FRAME_MS = 33;  // it drifts slowly, so 30 frames a second is plenty
  const MAX_CLEARS = 16;
  // iOS Safari refuses a canvas larger than 4096 x 4096 pixels.
  const MAX_PIXELS = 4096 * 4096;
  const reduceMotion = matchMedia("(prefers-reduced-motion: reduce)").matches;

  const VERT = `#version 300 es
in vec2 aPos; void main() { gl_Position = vec4(aPos, 0.0, 1.0); }`;
  // One texel per dot, for the panel's rows of cells from uRow0 down: the
  // dot's area at its cell's centre on the page, in device pixels.
  const TONE = `#version 300 es
precision highp float;
${PUFF_GLSL}
uniform float uPitch; uniform float uRow0; uniform vec2 uSpan; uniform vec2 uEdges;
uniform float uField; uniform vec2 uDrift; uniform float uPhase; uniform float uSeed;
uniform float uFade; uniform vec4 uClear[${MAX_CLEARS}]; uniform int uClears;
out vec4 fragColor;
// 0 inside a cleared box (x, y, width, height), rising to 1 at uFade outside the nearest.
float clearance(vec2 p) {
  float d = uFade;
  for (int i = 0; i < uClears; i++) {
    vec2 extent = 0.5 * uClear[i].zw;
    d = min(d, length(max(abs(p - uClear[i].xy - extent) - extent, 0.0)));
  }
  return smoothstep(0.0, uFade, d);
}
// 0 at the panel's edge rising to 1 over len, or 1 throughout where len is 0.
float rise(float d, float len) { return len > 0.0 ? smoothstep(0.0, len, d) : 1.0; }
void main() {
  vec2 centre = (floor(gl_FragCoord.xy) + vec2(0.5, uRow0 + 0.5)) * uPitch;
  float edge = rise(centre.y - uSpan.x, uEdges.x) * rise(uSpan.y - centre.y, uEdges.y);
  fragColor = vec4(tone((centre - uDrift) / uField, uPhase, uSeed) * clearance(centre) * edge);
}`;
  // The panel's pixels: each dot at the size the tone pass gave its cell.
  const DOTS = `#version 300 es
precision highp float;
${PUFF_GLSL}
uniform sampler2D uTone; uniform float uPitch; uniform float uRow0; uniform float uTop; uniform float uHeight; uniform vec4 uInk;
out vec4 fragColor;
void main() {
  vec2 page = vec2(gl_FragCoord.x, uTop + uHeight - gl_FragCoord.y);
  ivec2 cell = ivec2(floor(page / uPitch)) - ivec2(0, int(uRow0));
  fragColor = uInk * dotCover(page, uPitch, texelFetch(uTone, cell, 0).r);
}`;

  window.paintDots = function (selector, { clear, pitch = 8, seed = 0 }) {
    const gl = document.createElement("canvas").getContext("webgl2", { antialias: false });
    if (!gl) return;
    function build(frag, names) {
      const prog = gl.createProgram();
      for (const [type, src] of [[gl.VERTEX_SHADER, VERT], [gl.FRAGMENT_SHADER, frag]]) {
        const s = gl.createShader(type); gl.shaderSource(s, src); gl.compileShader(s); gl.attachShader(prog, s);
      }
      gl.bindAttribLocation(prog, 0, "aPos");
      gl.linkProgram(prog);
      return { prog, u: Object.fromEntries(names.map((n) => [n, gl.getUniformLocation(prog, n)])) };
    }
    const tonePass = build(TONE, ["uPitch", "uRow0", "uSpan", "uEdges", "uField", "uDrift", "uPhase", "uSeed", "uFade", "uClear", "uClears"]);
    const dotPass = build(DOTS, ["uTone", "uPitch", "uRow0", "uTop", "uHeight", "uInk"]);
    gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
    gl.enableVertexAttribArray(0); gl.vertexAttribPointer(0, 2, gl.FLOAT, false, 0, 0);
    const tones = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, tones);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
    const toneTarget = gl.createFramebuffer();
    let toneCols = 0, toneRows = 0;

    const panels = [...document.querySelectorAll(selector)].map((el) => {
      const canvas = Object.assign(document.createElement("canvas"), { className: "dots" });
      canvas.setAttribute("aria-hidden", "true");
      el.prepend(canvas);
      el.classList.add("dotted");
      return { el, canvas, ctx: canvas.getContext("2d"), near: false, box: null };
    });
    // What every panel was measured in: device pixels per CSS pixel, the
    // window's width, and the ink (premultiplied) read from the canvas's color.
    let scale = 1, width = 0, ink = [0, 0, 0, 0];

    function measure() {
      width = document.documentElement.clientWidth;
      const boxes = panels.map(({ el }) => {
        const r = el.getBoundingClientRect();
        return { left: r.left, top: r.top + scrollY + el.clientTop, height: el.clientHeight };
      });
      const tallest = Math.max(...boxes.map((b) => b.height));
      scale = Math.min(devicePixelRatio || 1, 2, Math.sqrt(MAX_PIXELS / (width * tallest)));
      const clears = [...document.querySelectorAll(clear)].map((el) => {
        const r = el.getBoundingClientRect();
        return [r.left, r.top + scrollY, r.width, r.height];
      });
      boxes.forEach((box, i) => {
        // A border another panel continues across is not faded.
        const above = boxes[i - 1], below = boxes[i + 1];
        box.edges = [
          above && box.top - (above.top + above.height) < 4 ? 0 : EDGE,
          below && below.top - (box.top + box.height) < 4 ? 0 : EDGE,
        ];
        box.clears = clears.filter(([, y, , h]) => y < box.top + box.height + FADE && y + h > box.top - FADE).slice(0, MAX_CLEARS);
        Object.assign(panels[i].canvas.style, { left: `${-box.left}px`, width: `${width}px`, height: `${box.height}px` });
        panels[i].box = box;
      });
      const [r, g, b, a = 1] = (getComputedStyle(panels[0].canvas).color.match(/[\d.]+/g) || []).map(Number);
      ink = [(r / 255) * a, (g / 255) * a, (b / 255) * a, a];
    }

    // Draws the panel as the field stands `seconds` after the page opened.
    function draw(panel, seconds) {
      const { box, canvas, ctx } = panel;
      const W = Math.round(width * scale), H = Math.round(box.height * scale);
      if (!W || !H) return;
      if (canvas.width !== W || canvas.height !== H) { canvas.width = W; canvas.height = H; }
      const step = pitch * scale, top = box.top * scale, row0 = Math.floor(top / step);
      const cols = Math.ceil(W / step), rows = Math.floor((top + H) / step) - row0 + 1;

      gl.bindFramebuffer(gl.FRAMEBUFFER, toneTarget);
      if (cols > toneCols || rows > toneRows) {
        toneCols = Math.max(cols, toneCols); toneRows = Math.max(rows, toneRows);
        gl.texImage2D(gl.TEXTURE_2D, 0, gl.R8, toneCols, toneRows, 0, gl.RED, gl.UNSIGNED_BYTE, null);
        gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, tones, 0);
      }
      gl.viewport(0, 0, cols, rows);
      gl.useProgram(tonePass.prog);
      const t = tonePass.u;
      gl.uniform1f(t.uPitch, step);
      gl.uniform1f(t.uRow0, row0);
      gl.uniform2f(t.uSpan, top, top + H);
      gl.uniform2f(t.uEdges, box.edges[0] * scale, box.edges[1] * scale);
      gl.uniform1f(t.uField, FIELD * scale);
      gl.uniform2f(t.uDrift, DRIFT[0] * seconds * scale, DRIFT[1] * seconds * scale);
      gl.uniform1f(t.uPhase, ((seconds / PERIOD) % 1) * 2 * Math.PI);
      gl.uniform1f(t.uSeed, seed);
      gl.uniform1f(t.uFade, FADE * scale);
      const clears = new Float32Array(MAX_CLEARS * 4);
      box.clears.forEach((c, i) => clears.set(c.map((v) => v * scale), i * 4));
      gl.uniform4fv(t.uClear, clears);
      gl.uniform1i(t.uClears, box.clears.length);
      gl.drawArrays(gl.TRIANGLES, 0, 3);

      gl.bindFramebuffer(gl.FRAMEBUFFER, null);
      if (gl.canvas.width < W || gl.canvas.height < H) {
        gl.canvas.width = Math.max(W, gl.canvas.width); gl.canvas.height = Math.max(H, gl.canvas.height);
      }
      gl.viewport(0, 0, W, H);
      gl.clearColor(0, 0, 0, 0); gl.clear(gl.COLOR_BUFFER_BIT);
      gl.useProgram(dotPass.prog);
      const d = dotPass.u;
      gl.uniform1i(d.uTone, 0);
      gl.uniform1f(d.uPitch, step);
      gl.uniform1f(d.uRow0, row0);
      gl.uniform1f(d.uTop, top);
      gl.uniform1f(d.uHeight, H);
      gl.uniform4fv(d.uInk, ink);
      gl.drawArrays(gl.TRIANGLES, 0, 3);
      ctx.clearRect(0, 0, W, H);
      ctx.drawImage(gl.canvas, 0, gl.canvas.height - H, W, H, 0, 0, W, H);
    }

    const start = performance.now();
    const elapsed = (now) => reduceMotion ? 0 : (now - start) / 1000;
    let running = false, last = 0;
    function frame(now) {
      const near = panels.filter((p) => p.near);
      if (!near.length) { running = false; return; }
      requestAnimationFrame(frame);
      if (now - last < FRAME_MS) return;
      last = now;
      for (const p of near) draw(p, elapsed(now));
    }

    measure();
    const seen = new IntersectionObserver((entries) => {
      for (const entry of entries) {
        const panel = panels.find((p) => p.el === entry.target);
        panel.near = entry.isIntersecting;
        if (panel.near) draw(panel, elapsed(performance.now()));
        else panel.canvas.width = panel.canvas.height = 0;
      }
      if (!running && !reduceMotion) { running = true; requestAnimationFrame(frame); }
    }, { rootMargin: "200px 0px" });
    let pending = 0;
    const remeasure = () => {
      clearTimeout(pending);
      pending = setTimeout(() => { measure(); for (const p of panels) if (p.near) draw(p, elapsed(performance.now())); }, 100);
    };
    const resized = new ResizeObserver(remeasure);
    for (const p of panels) { seen.observe(p.el); resized.observe(p.el); }
    addEventListener("resize", remeasure);
    document.fonts.ready.then(remeasure);
    matchMedia("(prefers-color-scheme: dark)").addEventListener("change", remeasure);
  };
})();
