"use strict";
// Draws smoke behind a page's panels, across the window's full width, made
// from the app's puff (flowNoise and billow in PUFF_GLSL, from puff.glsl.js):
// banks of smoke with clear paper between them, carved into the puff's wisps
// and billows. It is one field over the whole page, so the smoke runs on
// across the borders between panels and each panel shows its own part of it;
// it fades out where the run of panels starts and ends. The smoke thins to
// nothing near the elements matching `clear`, so the words sit on clean paper.
// It flows slowly across the page, on a heading that starts at random and
// wanders, and churns as it goes; its flow leans the way the pointer moves.
// With reduced motion it holds still.
//
// One WebGL context draws every panel: a pass at one texel per few CSS pixels
// works out the smoke's density, a pass per pixel smooths that over the
// panel's pixels, and the result is copied into the panel's own canvas. Only
// panels near the window are drawn, and a panel's canvas is emptied once it is
// off screen.
(function () {
  const CELL = 4;       // CSS px per texel of the density pass
  const FADE = 140;     // CSS px from a cleared element over which the smoke thins to nothing
  const EDGE = 48;      // the same where the run of panels starts and ends
  const FIELD = 1400;   // CSS px across one unit of the puff's noise
  const DRIFT = 18;     // CSS px a second the smoke flows while the pointer is still
  // Two slow swings of its heading: how far each turns it either way, in
  // radians, and its period in seconds. The periods never line up, so the
  // heading never settles into a pattern.
  const SWINGS = [[1.6, 140], [1.1, 370]];
  const STEER = 0.06;   // share of the pointer's speed the flow takes on
  const MAX_STEER = 40; // CSS px a second the flow leans by at most
  const SWAY = 0.8;     // seconds the flow takes to turn with the pointer, and back
  const FRAME_MS = 33;  // it moves slowly, so 30 frames a second is plenty
  const MAX_CLEARS = 16;
  // iOS Safari refuses a canvas larger than 4096 x 4096 pixels.
  const MAX_PIXELS = 4096 * 4096;
  const reduceMotion = matchMedia("(prefers-reduced-motion: reduce)").matches;

  const VERT = `#version 300 es
in vec2 aPos; void main() { gl_Position = vec4(aPos, 0.0, 1.0); }`;
  // One texel per cell, for the panel's rows of cells from uRow0 down: the
  // smoke's opacity at the cell's centre on the page, in device pixels.
  const DENSITY = `#version 300 es
precision highp float;
${PUFF_GLSL}
uniform float uCell; uniform float uRow0; uniform vec2 uSpan; uniform vec2 uEdges;
uniform float uField; uniform vec2 uDrift; uniform float uTime; uniform float uSeed;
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
// Opacity of the smoke at 'uv', 0...1. Broad, slow noise says where the banks
// of smoke lie; the puff's noise eats into them, hardest where they are thin,
// and its billows round off what is left, as the puff's own body does.
float smoke(vec2 uv, float time) {
  float bank = smoothstep(-0.5, 0.2, fbm(vec3(uv * 0.9, 5.0 + time * 0.03)));
  float n = flowNoise(uv, 0.0, time, radius(0.5));
  float density = bank * (1.0 - (0.38 + 0.55 * (1.0 - bank)) * (1.0 - n));
  return 1.0 - exp(-1.9 * billow(uv, time, max(0.0, density - 0.05)));
}
void main() {
  vec2 centre = (floor(gl_FragCoord.xy) + vec2(0.5, uRow0 + 0.5)) * uCell;
  float edge = rise(centre.y - uSpan.x, uEdges.x) * rise(uSpan.y - centre.y, uEdges.y);
  vec2 uv = (centre - uDrift) / uField + vec2(13.1, 7.7) * uSeed;
  fragColor = vec4(smoke(uv, uTime) * clearance(centre) * edge);
}`;
  // The panel's pixels: the density pass's texels blended between, in the ink.
  const PAINT = `#version 300 es
precision highp float;
${PUFF_GLSL}
uniform sampler2D uDensity; uniform float uCell; uniform float uRow0; uniform vec2 uLast;
uniform float uTop; uniform float uHeight; uniform vec4 uInk;
out vec4 fragColor;
void main() {
  vec2 page = vec2(gl_FragCoord.x, uTop + uHeight - gl_FragCoord.y);
  vec2 texel = clamp(page / uCell - vec2(0.5, uRow0 + 0.5), vec2(0.0), uLast);
  float s = texture(uDensity, (texel + 0.5) / vec2(textureSize(uDensity, 0))).r;
  // Half a step of 8-bit alpha either way, so the soft gradients don't band.
  float a = s > 0.0 ? max(0.0, uInk.a * s + (hash33(vec3(gl_FragCoord.xy, 0.0)).x - 0.5) / 255.0) : 0.0;
  fragColor = vec4(uInk.rgb, 1.0) * a;
}`;

  window.paintSmoke = function (selector, { clear, seed = 0 }) {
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
    const densityPass = build(DENSITY, ["uCell", "uRow0", "uSpan", "uEdges", "uField", "uDrift", "uTime", "uSeed", "uFade", "uClear", "uClears"]);
    const paintPass = build(PAINT, ["uDensity", "uCell", "uRow0", "uLast", "uTop", "uHeight", "uInk"]);
    gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
    gl.enableVertexAttribArray(0); gl.vertexAttribPointer(0, 2, gl.FLOAT, false, 0, 0);
    const densities = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, densities);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    const densityTarget = gl.createFramebuffer();
    let densityCols = 0, densityRows = 0;

    const panels = [...document.querySelectorAll(selector)].map((el) => {
      const canvas = Object.assign(document.createElement("canvas"), { className: "smoke" });
      canvas.setAttribute("aria-hidden", "true");
      el.prepend(canvas);
      el.classList.add("smoky");
      return { el, canvas, ctx: canvas.getContext("2d"), near: false, box: null };
    });
    // What every panel was measured in: device pixels per CSS pixel, the
    // window's width, and the ink (its colour and alpha) read from the canvas's color.
    let scale = 1, width = 0, ink = [0, 0, 0, 0];

    function measure() {
      width = document.documentElement.clientWidth;
      // From the bounding box, not clientHeight, which rounds: two panels'
      // canvases then meet without a gap or an overlap.
      const boxes = panels.map(({ el }) => {
        const r = el.getBoundingClientRect(), top = r.top + scrollY + el.clientTop;
        return { left: r.left, top, bottom: top + r.height - (el.offsetHeight - el.clientHeight) };
      });
      const tallest = Math.max(...boxes.map((b) => b.bottom - b.top));
      scale = Math.min(devicePixelRatio || 1, 2, Math.sqrt(MAX_PIXELS / (width * tallest)));
      const clears = [...document.querySelectorAll(clear)].map((el) => {
        const r = el.getBoundingClientRect();
        return [r.left, r.top + scrollY, r.width, r.height];
      });
      boxes.forEach((box, i) => {
        // A border another panel continues across is not faded.
        const above = boxes[i - 1], below = boxes[i + 1];
        const joinsAbove = above && box.top - above.bottom < 4, joinsBelow = below && below.top - box.bottom < 4;
        box.edges = [joinsAbove ? 0 : EDGE, joinsBelow ? 0 : EDGE];
        // The device pixel rows the canvas covers: whole rows, ending where
        // the next panel's start.
        box.rows = [Math.round(box.top * scale), Math.round((joinsBelow ? below.top : box.bottom) * scale)];
        box.clears = clears.filter(([, y, , h]) => y < box.bottom + FADE && y + h > box.top - FADE).slice(0, MAX_CLEARS);
        Object.assign(panels[i].canvas.style, {
          left: `${-box.left}px`, top: `${box.rows[0] / scale - box.top}px`,
          width: `${width}px`, height: `${(box.rows[1] - box.rows[0]) / scale}px`,
        });
        panels[i].box = box;
      });
      const [r, g, b, a = 1] = (getComputedStyle(panels[0].canvas).color.match(/[\d.]+/g) || []).map(Number);
      ink = [r / 255, g / 255, b / 255, a];
    }

    // Draws the panel with the smoke `seconds` old and flowed as far as `flow` says.
    function draw(panel, seconds) {
      const { box, canvas, ctx } = panel;
      const [top, bottom] = box.rows;
      const W = Math.round(width * scale), H = bottom - top;
      if (!W || !H) return;
      if (canvas.width !== W || canvas.height !== H) { canvas.width = W; canvas.height = H; }
      // From the row above the first pixel's centre to the row below the
      // last's, so every pixel blends between two rows of this pass.
      const step = CELL * scale, row0 = Math.floor(top / step - 0.5);
      const cols = Math.ceil(W / step) + 1, rows = Math.ceil(bottom / step - 0.5) - row0 + 1;

      gl.bindFramebuffer(gl.FRAMEBUFFER, densityTarget);
      if (cols > densityCols || rows > densityRows) {
        densityCols = Math.max(cols, densityCols); densityRows = Math.max(rows, densityRows);
        gl.texImage2D(gl.TEXTURE_2D, 0, gl.R8, densityCols, densityRows, 0, gl.RED, gl.UNSIGNED_BYTE, null);
        gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, densities, 0);
      }
      gl.viewport(0, 0, cols, rows);
      gl.useProgram(densityPass.prog);
      const d = densityPass.u;
      gl.uniform1f(d.uCell, step);
      gl.uniform1f(d.uRow0, row0);
      gl.uniform2f(d.uSpan, top, bottom);
      gl.uniform2f(d.uEdges, box.edges[0] * scale, box.edges[1] * scale);
      gl.uniform1f(d.uField, FIELD * scale);
      gl.uniform2f(d.uDrift, flow.offset[0] * scale, flow.offset[1] * scale);
      gl.uniform1f(d.uTime, seconds);
      gl.uniform1f(d.uSeed, seed);
      gl.uniform1f(d.uFade, FADE * scale);
      const clears = new Float32Array(MAX_CLEARS * 4);
      box.clears.forEach((c, i) => clears.set(c.map((v) => v * scale), i * 4));
      gl.uniform4fv(d.uClear, clears);
      gl.uniform1i(d.uClears, box.clears.length);
      gl.drawArrays(gl.TRIANGLES, 0, 3);

      gl.bindFramebuffer(gl.FRAMEBUFFER, null);
      if (gl.canvas.width < W || gl.canvas.height < H) {
        gl.canvas.width = Math.max(W, gl.canvas.width); gl.canvas.height = Math.max(H, gl.canvas.height);
      }
      gl.viewport(0, 0, W, H);
      gl.clearColor(0, 0, 0, 0); gl.clear(gl.COLOR_BUFFER_BIT);
      gl.useProgram(paintPass.prog);
      const p = paintPass.u;
      gl.uniform1i(p.uDensity, 0);
      gl.uniform1f(p.uCell, step);
      gl.uniform1f(p.uRow0, row0);
      gl.uniform2f(p.uLast, cols - 1, rows - 1);
      gl.uniform1f(p.uTop, top);
      gl.uniform1f(p.uHeight, H);
      gl.uniform4fv(p.uInk, ink);
      gl.drawArrays(gl.TRIANGLES, 0, 3);
      ctx.clearRect(0, 0, W, H);
      ctx.drawImage(gl.canvas, 0, gl.canvas.height - H, W, H, 0, 0, W, H);
    }

    const start = performance.now();
    const elapsed = (now) => reduceMotion ? 0 : (now - start) / 1000;
    // How far the smoke has flowed, in CSS px; where its heading and each of
    // its swings start, at random; the lean the pointer gives its flow, in CSS
    // px a second; and the pointer's movement since the last frame.
    const flow = {
      offset: [0, 0], heading: Math.random() * 2 * Math.PI, swings: SWINGS.map(() => Math.random() * 2 * Math.PI),
      lean: [0, 0], moved: [0, 0], pointer: null,
    };
    if (!reduceMotion) {
      addEventListener("pointermove", (e) => {
        if (e.pointerType === "touch") return;
        if (flow.pointer) { flow.moved[0] += e.clientX - flow.pointer[0]; flow.moved[1] += e.clientY - flow.pointer[1]; }
        flow.pointer = [e.clientX, e.clientY];
      });
    }
    // Turns the lean towards the pointer's velocity, and carries the smoke on
    // along its heading as it stands `seconds` after the page opened.
    function stream(dt, seconds) {
      const ease = 1 - Math.exp(-dt / SWAY);
      let [x, y] = flow.lean.map((lean, i) => lean + ((flow.moved[i] / dt) * STEER - lean) * ease);
      const speed = Math.hypot(x, y);
      if (speed > MAX_STEER) { x *= MAX_STEER / speed; y *= MAX_STEER / speed; }
      flow.lean = [x, y];
      const heading = SWINGS.reduce((h, [turn, period], i) => h + turn * Math.sin((2 * Math.PI * seconds) / period + flow.swings[i]), flow.heading);
      const drift = [DRIFT * Math.cos(heading), DRIFT * Math.sin(heading)];
      flow.offset = flow.offset.map((o, i) => o + (drift[i] + flow.lean[i]) * dt);
      flow.moved = [0, 0];
    }
    let running = false, last = 0;
    function frame(now) {
      const near = panels.filter((p) => p.near);
      if (!near.length) { running = false; return; }
      requestAnimationFrame(frame);
      if (now - last < FRAME_MS) return;
      stream(Math.min((now - last) / 1000, 0.1), elapsed(now));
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
