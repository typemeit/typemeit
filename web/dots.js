"use strict";
// Paints a still dot screen behind each of a page's panels: the app's dot
// screen (tone, dotCentre and dotCover in PUFF_GLSL, from puff.glsl.js), a
// different field in each panel, across the full width of the window. Dots
// shrink to nothing near the elements matching `clear`, so the words sit on
// clean paper. Each screen is drawn once with WebGL into an image that the
// panel's ::before uses as a mask over the ink (see .dotted in the page), so
// nothing runs while the page scrolls and a theme switch needs no redraw. It
// is drawn again when the layout changes.
(function () {
  const FADE = 140;    // CSS px from a cleared element over which dots shrink to nothing
  const EDGE = 24;     // the same at a panel's top and bottom
  const FIELD = 900;   // CSS px per unit of the noise field
  const MAX_CLEARS = 16;
  // iOS Safari refuses a canvas larger than 4096 x 4096 pixels; a taller panel is drawn at a lower resolution.
  const MAX_PIXELS = 4096 * 4096;

  const FRAG = `#version 300 es
precision highp float;
${PUFF_GLSL}
uniform vec2 uSize; uniform float uPitch; uniform float uField; uniform float uSeed;
uniform float uFade; uniform float uEdge; uniform vec4 uClear[${MAX_CLEARS}]; uniform int uClears;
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
void main() {
  vec2 p = vec2(gl_FragCoord.x, uSize.y - gl_FragCoord.y);
  vec2 centre = dotCentre(p, uPitch);
  float edge = smoothstep(0.0, uEdge, min(centre.y, uSize.y - centre.y));
  float area = tone(centre / uField, 0.0, uSeed) * clearance(centre) * edge;
  fragColor = vec4(dotCover(p, uPitch, area));
}`;
  const VERT = `#version 300 es
in vec2 aPos; void main() { gl_Position = vec4(aPos, 0.0, 1.0); }`;

  window.paintDots = function (panels, { clear, pitch = 8, seed = 0 }) {
    const canvas = document.createElement("canvas");
    const gl = canvas.getContext("webgl2", { preserveDrawingBuffer: true, antialias: false });
    if (!gl) return;
    const sh = (type, src) => { const s = gl.createShader(type); gl.shaderSource(s, src); gl.compileShader(s); return s; };
    const prog = gl.createProgram();
    gl.attachShader(prog, sh(gl.VERTEX_SHADER, VERT)); gl.attachShader(prog, sh(gl.FRAGMENT_SHADER, FRAG));
    gl.linkProgram(prog); gl.useProgram(prog);
    gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
    gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
    const a = gl.getAttribLocation(prog, "aPos"); gl.enableVertexAttribArray(a); gl.vertexAttribPointer(a, 2, gl.FLOAT, false, 0, 0);
    const u = Object.fromEntries(["uSize", "uPitch", "uField", "uSeed", "uFade", "uEdge", "uClear", "uClears"].map((n) => [n, gl.getUniformLocation(prog, n)]));

    const list = [...document.querySelectorAll(panels)];
    // Per panel: the layout its screen was drawn for, how many draws it has
    // had (a slow encode must not land over a newer one), and its image.
    const shown = new Map(), draws = new Map(), urls = new Map();

    function paint(panel, index) {
      const box = panel.getBoundingClientRect();
      const top = box.top + panel.clientTop;
      const width = document.documentElement.clientWidth, height = panel.clientHeight;
      if (!height) return;
      const clears = [...panel.querySelectorAll(clear)].slice(0, MAX_CLEARS).map((el) => {
        const r = el.getBoundingClientRect();
        return [r.left, r.top - top, r.width, r.height];
      });
      const dpr = Math.min(devicePixelRatio || 1, 2);
      const layout = JSON.stringify([width, height, dpr, clears]);
      if (shown.get(panel) === layout) return;
      shown.set(panel, layout);
      const draw = (draws.get(panel) || 0) + 1;
      draws.set(panel, draw);

      const scale = Math.min(dpr, Math.sqrt(MAX_PIXELS / (width * height)));
      canvas.width = Math.round(width * scale); canvas.height = Math.round(height * scale);
      gl.viewport(0, 0, canvas.width, canvas.height);
      gl.uniform2f(u.uSize, canvas.width, canvas.height);
      gl.uniform1f(u.uPitch, pitch * scale);
      gl.uniform1f(u.uField, FIELD * scale);
      gl.uniform1f(u.uSeed, seed + index * 1.7);
      gl.uniform1f(u.uFade, FADE * scale);
      gl.uniform1f(u.uEdge, EDGE * scale);
      const boxes = new Float32Array(MAX_CLEARS * 4);
      clears.forEach((r, i) => boxes.set(r.map((v) => v * scale), i * 4));
      gl.uniform4fv(u.uClear, boxes);
      gl.uniform1i(u.uClears, clears.length);
      gl.clearColor(0, 0, 0, 0); gl.clear(gl.COLOR_BUFFER_BIT);
      gl.drawArrays(gl.TRIANGLES, 0, 3);

      // toBlob copies the canvas now and encodes later, so the next panel can draw at once.
      canvas.toBlob(async (blob) => {
        if (!blob) return;
        const url = URL.createObjectURL(blob);
        const img = new Image();
        img.src = url;
        await img.decode().catch(() => {});
        if (draws.get(panel) !== draw) { URL.revokeObjectURL(url); return; }
        panel.style.setProperty("--dots", `url(${url})`);
        panel.style.setProperty("--dots-x", `${-box.left}px`);
        panel.style.setProperty("--dots-w", `${width}px`);
        panel.classList.add("dotted");
        if (urls.has(panel)) URL.revokeObjectURL(urls.get(panel));
        urls.set(panel, url);
      });
    }

    let pending = 0;
    const paintAll = () => { clearTimeout(pending); pending = setTimeout(() => list.forEach(paint), 100); };
    const resized = new ResizeObserver(paintAll);
    for (const panel of list) resized.observe(panel);
    addEventListener("resize", paintAll);
    document.fonts.ready.then(paintAll);
  };
})();
