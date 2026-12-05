"use strict";
// Mounts the app's dot screen (dotCover in PUFF_GLSL, from puff.glsl.js) into
// a canvas: the puff's noise drawn as a halftone, dots in the page's ink that
// drift on a seamless loop. Options: `pitch`, CSS pixels between dots;
// `period`, seconds per loop; `seed`, which field. With reduced motion it
// draws one still frame.
(function () {
  const FRAG = `#version 300 es
precision highp float;
${PUFF_GLSL}
uniform vec2 uSize; uniform float uPitch; uniform float uPhase; uniform float uSeed; uniform vec3 uInk;
out vec4 fragColor;
void main() {
  vec2 p = vec2(gl_FragCoord.x, uSize.y - gl_FragCoord.y);
  fragColor = vec4(uInk, 1.0) * dotCover(p, uSize, uPitch, uPhase, uSeed);
}`;
  const VERT = `#version 300 es
in vec2 aPos; void main() { gl_Position = vec4(aPos, 0.0, 1.0); }`;
  const reduceMotion = matchMedia("(prefers-reduced-motion: reduce)").matches;

  // The page's ink as 0...1 rgb, read from the element so a theme switch shows.
  function ink(el) {
    const m = getComputedStyle(el).color.match(/[\d.]+/g) || ["10", "10", "10"];
    return m.slice(0, 3).map((v) => Number(v) / 255);
  }

  window.mountDots = function (canvas, opts = {}) {
    const gl = canvas.getContext("webgl2", { alpha: true, premultipliedAlpha: true, antialias: false });
    if (!gl) return;
    const sh = (type, src) => { const s = gl.createShader(type); gl.shaderSource(s, src); gl.compileShader(s); return s; };
    const prog = gl.createProgram();
    gl.attachShader(prog, sh(gl.VERTEX_SHADER, VERT)); gl.attachShader(prog, sh(gl.FRAGMENT_SHADER, FRAG));
    gl.linkProgram(prog); gl.useProgram(prog);
    gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
    const a = gl.getAttribLocation(prog, "aPos"); gl.enableVertexAttribArray(a); gl.vertexAttribPointer(a, 2, gl.FLOAT, false, 0, 0);
    const u = Object.fromEntries(["uSize", "uPitch", "uPhase", "uSeed", "uInk"].map((n) => [n, gl.getUniformLocation(prog, n)]));
    const pitch = opts.pitch || 9, period = opts.period || 40, seed = opts.seed || 0;
    let visible = false, start = performance.now(), last = 0;

    function draw(now) {
      const dpr = Math.min(devicePixelRatio || 1, 2);
      const w = Math.round(canvas.clientWidth * dpr), h = Math.round(canvas.clientHeight * dpr);
      if (canvas.width !== w || canvas.height !== h) { canvas.width = w; canvas.height = h; gl.viewport(0, 0, w, h); }
      const t = reduceMotion ? 0 : (now - start) / 1000;
      gl.clearColor(0, 0, 0, 0); gl.clear(gl.COLOR_BUFFER_BIT);
      gl.uniform2f(u.uSize, w, h);
      gl.uniform1f(u.uPitch, pitch * dpr);
      gl.uniform1f(u.uPhase, (t / period) * 2 * Math.PI);
      gl.uniform1f(u.uSeed, seed);
      gl.uniform3fv(u.uInk, ink(canvas));
      gl.drawArrays(gl.TRIANGLES, 0, 3);
    }
    // It drifts slowly, so 30 frames a second is plenty.
    function frame(now) {
      if (!visible) return;
      if (now - last > 33) { last = now; draw(now); }
      requestAnimationFrame(frame);
    }
    new IntersectionObserver(([en]) => {
      const was = visible; visible = en.isIntersecting;
      if (reduceMotion) { if (visible) draw(0); return; }
      if (visible && !was) requestAnimationFrame(frame);
    }).observe(canvas);
    addEventListener("resize", () => { if (reduceMotion && visible) draw(0); });
    matchMedia("(prefers-color-scheme: dark)").addEventListener("change", () => visible && draw(performance.now()));
  };
})();
