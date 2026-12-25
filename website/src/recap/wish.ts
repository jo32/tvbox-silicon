// The closing wish, in soda: bubbles rise, run together into the greeting and go on fizzing inside it. A tap pops it and it
// forms again. The letters are one distance field and every bubble a circle, so they melt into each other like drops.
import { LETTERS } from "./letters";
import { fit } from "../../worker/recap-text";
import { clamp, seeded } from "./util";

const SEEDS = 36, HOLES = 14, LOOSE = 8, FORMING = 2.9, POPPING = 1.2;

const FRAGMENT = `#version 300 es
precision highp float;
uniform sampler2D letters; uniform vec2 size; uniform float ratio, time, at, unit; uniform int phase;
uniform vec4 seeds[${SEEDS}]; uniform vec4 flight[${SEEDS}]; uniform vec3 holes[${HOLES}]; uniform vec3 loose[${LOOSE}]; uniform vec4 block;
out vec4 color;
float melt(float a, float b, float k){ float h = max(k - abs(a - b), 0.) / k; return min(a, b) - h * h * k * .25; }
void main(){
  vec2 p = vec2(gl_FragCoord.x, size.y * ratio - gl_FragCoord.y) / ratio;
  // The drink's surface, above and below.
  float wave = sin(p.x * .011 + time * .9) * 9. + sin(p.x * .027 - time * 1.4) * 5., shore = min(p.y - 34. - wave, size.y - 34. + wave - p.y);
  vec2 q = p + vec2(sin(p.y * .013 + time * 1.7), cos(p.x * .011 + time * 1.3)) * 2.2 * unit;
  float d = texture(letters, q / size).r, far = 1e4;
  bool main_ = p.y > block.y && p.y < block.w;
  if (phase == 0) {
    float grown = far, free = far;
    if (main_) for (int i = 0; i < ${SEEDS}; i++) { float r = seeds[i].w; if (r > 0.) grown = melt(grown, length(p - seeds[i].xy) - r, 26. * unit); }
    else grown = abs(p.x - size.x * .5) - max(0., at - 1.9) * size.x * .75;
    for (int i = 0; i < ${SEEDS}; i++) if (flight[i].z > 0.) free = melt(free, length(p - flight[i].xy) - flight[i].z, 10. * unit);
    d = melt(max(d, grown), free, 20. * unit);
  } else if (phase == 2) {
    for (int i = 0; i < ${SEEDS}; i++) { d = max(d, seeds[i].w - length(p - seeds[i].xy)); }
    if (!main_) d = max(d, size.x * .5 * at * 1.6 - abs(p.x - size.x * .5));
    for (int i = 0; i < ${SEEDS}; i++) if (flight[i].z > 0.) d = min(d, length(p - flight[i].xy) - flight[i].z);
  } else {
    if (main_) for (int i = 0; i < ${HOLES}; i++) d = max(d, holes[i].z - length(p - holes[i].xy));
    for (int i = 0; i < ${LOOSE}; i++) if (loose[i].z > 0.) d = melt(d, length(p - loose[i].xy) - loose[i].z, 9. * unit);
  }
  float edge = .75 / ratio, ink = smoothstep(edge, -edge, d), wet = smoothstep(-edge, edge, shore);
  color = vec4(mix(vec3(1., .29, .11), vec3(1., .95, .85), ink) * wet, wet);
}`;

export function wish(section: HTMLElement) {
  const canvas = document.createElement("canvas"), gl = canvas.getContext("webgl2", { antialias: false, premultipliedAlpha: true });
  if (!gl) return;
  const own = "words" in section.dataset ? section.querySelector("h2")!.textContent! : "", letters = LETTERS[section.dataset.lang!] ?? LETTERS.en, small = [...section.querySelectorAll("p")].map((line) => line.textContent ?? "");
  const compile = (type: number, source: string) => { const shader = gl.createShader(type)!; gl.shaderSource(shader, source); gl.compileShader(shader); if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(shader) ?? ""); return shader; };
  const program = gl.createProgram()!;
  gl.attachShader(program, compile(gl.VERTEX_SHADER, "#version 300 es\nvoid main(){ vec2 p = vec2(gl_VertexID == 1 ? 3. : -1., gl_VertexID == 2 ? 3. : -1.); gl_Position = vec4(p, 0., 1.); }"));
  gl.attachShader(program, compile(gl.FRAGMENT_SHADER, FRAGMENT));
  gl.linkProgram(program);
  if (!gl.getProgramParameter(program, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(program) ?? "");
  gl.useProgram(program);
  const place = (name: string) => gl.getUniformLocation(program, name), at = { size: place("size"), ratio: place("ratio"), time: place("time"), at: place("at"), unit: place("unit"), phase: place("phase"), seeds: place("seeds"), flight: place("flight"), holes: place("holes"), loose: place("loose"), block: place("block") };
  gl.bindTexture(gl.TEXTURE_2D, gl.createTexture());
  for (const [name, value] of [[gl.TEXTURE_MIN_FILTER, gl.LINEAR], [gl.TEXTURE_MAG_FILTER, gl.LINEAR], [gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE]]) gl.texParameteri(gl.TEXTURE_2D, name, value);

  const random = seeded(31);
  let width = 0, height = 0, ratio = 1, unit = 1, block = [0, 0, 0, 0], inside: [number, number][] = [], spots: { x: number; y: number; from: number; sway: number; when: number; size: number; way: number }[] = [];

  // The New Year's greeting, from its drawn letters.
  function greeting(c: CanvasRenderingContext2D) {
    const tall = width < height, rows = (tall ? letters.tall : letters.rows).map((row) => {
      const parts = row.map((i) => letters.pieces[i]), top = Math.min(...parts.map((part) => part[1])), bottom = Math.max(...parts.map((part) => part[2]));
      return { parts, top, high: bottom - top, wide: parts.reduce((sum, part) => sum + part[0], 0) + (parts.length - 1) * (letters.fat > 0 ? 40 : 34) + (row.length > 1 && letters.rows.length > 1 ? 180 : 0), gap: row.length > 1 && letters.rows.length > 1 ? 214 : 34 };
    });
    const leading = 90, wide = Math.max(...rows.map((row) => row.wide)), high = rows.reduce((sum, row) => sum + row.high, 0) + leading * (rows.length - 1);
    const k = Math.min((width * (tall ? 0.84 : 0.7)) / wide, (height * (tall ? 0.56 : 0.46)) / high), start = (height - high * k) / 2;
    unit = clamp((k * high) / rows.length / 260, 0.4, 1.4);
    let y = start;
    c.fillStyle = "#fff";
    for (const row of rows) {
      let x = (width - row.wide * k) / 2;
      for (const [across, , , outline] of row.parts) {
        c.save();
        c.translate(x, y - row.top * k);
        c.scale(k, k);
        c.fill(new Path2D(outline));
        c.restore();
        x += (across + row.gap) * k;
      }
      y += (row.high + leading) * k;
    }
    return { start, bottom: start + high * k, fat: letters.fat * k * 1000 };
  }

  // A personal recap's own words, in heavy type, on the lines that let them be largest.
  function ownWords(c: CanvasRenderingContext2D, text: string) {
    const tall = width < height, across = width * (tall ? 0.86 : 0.76), room = height * (tall ? 0.54 : 0.46), han = /[\u2e80-\u9fff\uac00-\ud7af]/.test(text), leading = han ? 1.18 : 1;
    const font = (size: number) => { c.font = `900 ${size}px Inter, "PingFang SC", "Hiragino Sans", "Apple SD Gothic Neo", "Noto Sans CJK SC", sans-serif`; c.letterSpacing = `${han ? 0 : -size * 0.045}px`; };
    font(100);
    const { lines, size } = fit(text, across, room, leading, 6, (part) => c.measureText(part).width / 100), big = Math.min(size, height * 0.3), start = (height - big * leading * lines.length) / 2;
    unit = clamp(big / 210, 0.4, 1.4);
    font(big);
    c.fillStyle = "#fff";
    c.textAlign = "center";
    c.textBaseline = "alphabetic";
    lines.forEach((one, i) => c.fillText(one, width / 2, start + big * leading * (i + 0.5) + big * 0.36));
    c.letterSpacing = "0px";
    return { start, bottom: start + big * leading * lines.length, fat: big * (han ? 0.028 : 0.004) };
  }

  function build() {
    width = section.clientWidth;
    height = section.clientHeight;
    ratio = Math.min(devicePixelRatio || 1, 2);
    canvas.width = Math.round(width * ratio);
    canvas.height = Math.round(height * ratio);
    // Drawn once as a plain picture, then turned into distances.
    const scale = Math.min(2, 1500 / Math.max(width, height)), w = Math.round(width * scale), h = Math.round(height * scale), c = document.createElement("canvas").getContext("2d", { willReadFrequently: true })!;
    c.canvas.width = w;
    c.canvas.height = h;
    c.scale(scale, scale);
    const line = clamp(width * 0.021, 15, 27), { start, bottom, fat } = own ? ownWords(c, own) : greeting(c);
    const pad = line * 1.1;
    block = [0, start - pad, width, bottom + pad];
    c.font = `italic 800 ${line}px Inter, "PingFang SC", "Hiragino Sans", "Apple SD Gothic Neo", sans-serif`;
    c.textAlign = "center";
    c.textBaseline = "middle";
    // A dot trio either side of the name, as if it fizzed too.
    const above = block[1] - line * 0.9, half = Math.min(c.measureText(small[0]).width, width * 0.8) / 2;
    c.fillText(small[0], width / 2, above, width * 0.8);
    [0.2, 0.14, 0.09].forEach((r, i) => { for (const side of [-1, 1]) { c.beginPath(); c.arc(width / 2 + side * (half + line * (0.75 + i * 0.55)), above, line * r, 0, 7); c.fill(); } });
    // The wish itself, on as many lines as it needs.
    const words = /[\u3040-\u9fff]/.test(small[1]) ? [...small[1]] : small[1].split(/(?<= )/), lines = [""];
    for (const word of words) { if (c.measureText(lines[lines.length - 1] + word).width > width * 0.8 && !/^[\uff0c\u3002\u3001]/.test(word)) lines.push(word); else lines[lines.length - 1] += word; }
    lines.forEach((text, i) => c.fillText(text.trim(), width / 2, block[3] + line * (0.95 + i * 1.35)));

    const data = c.getImageData(0, 0, w, h).data, field = distances(data, w, h), heavier = fat * scale;
    // Softer corners for the big letters only.
    const first = Math.max(2, Math.floor(block[1] * scale)), last = Math.min(h - 3, Math.ceil(block[3] * scale));
    for (let pass = 0; pass < (unit * scale > 0.8 ? 3 : 1); pass++) {
      const from = field.slice();
      for (let j = first; j < last; j++) for (let i = 2; i < w - 2; i++) { const n = j * w + i; field[n] = (from[n - 2] + from[n + 2] + from[n - 2 * w] + from[n + 2 * w] + from[n] * 2) / 6; }
    }
    inside = [];
    for (let j = first; j < last; j++) for (let i = 0; i < w; i++) { const n = j * w + i; field[n] -= heavier; if (field[n] < -3 && (i + j * 3) % 5 === 0) inside.push([i / scale, j / scale]); }
    for (let n = 0; n < field.length; n++) field[n] /= scale;
    gl!.texImage2D(gl!.TEXTURE_2D, 0, gl!.R16F, w, h, 0, gl!.RED, gl!.FLOAT, field);

    // Bubbles head for places spread evenly over the letters, left to right.
    spots = [];
    for (let i = 0; i < SEEDS; i++) {
      let best = inside[0], room = -1;
      for (let n = 0; n < 24; n++) {
        const one = inside[Math.floor(random() * inside.length)], near = Math.min(...spots.map((spot) => Math.hypot(spot.x - one[0], spot.y - one[1])), 1e4);
        if (near > room) { room = near; best = one; }
      }
      spots.push({ x: best[0], y: best[1], from: best[0] + (random() - 0.5) * width * 0.3, sway: random() * 6.3, when: 0.75 + (best[0] / width) * 0.55 + random() * 0.35, size: (9 + random() * 17) * unit, way: random() * 6.283 });
    }
    gl!.viewport(0, 0, canvas.width, canvas.height);
    gl!.uniform2f(at.size, width, height);
    gl!.uniform1f(at.ratio, ratio);
    gl!.uniform1f(at.unit, unit);
    gl!.uniform4fv(at.block, block);
  }

  let phase = 0, since = 0, seen = false, running = false;
  const seeds = new Float32Array(SEEDS * 4), flight = new Float32Array(SEEDS * 4), holes = new Float32Array(HOLES * 3), loose = new Float32Array(LOOSE * 3);
  const born = Array.from({ length: HOLES + LOOSE }, () => ({ x: 0, y: 0, size: 0, start: -1, life: 1 }));
  const draw = (now: number) => {
    if (!seen) { running = false; return; }
    requestAnimationFrame(draw);
    const time = now / 1000;
    if (!since) since = time;
    let t = time - since;
    if (phase === 0 && t > FORMING) phase = 1;
    if (phase === 2 && t > POPPING) { phase = 0; since = time; t = 0; }
    spots.forEach((spot, i) => {
      if (phase === 0) {
        // Up from the bottom with a sway, slowing into place; then it swells until the letter is full.
        const k = clamp((t - spot.when + 0.75) / 0.75, 0, 1), rise = 1 - Math.pow(1 - k, 2.4), after = Math.max(0, t - spot.when);
        const x = spot.from + (spot.x - spot.from) * rise + Math.sin(t * 5 + spot.sway) * 12 * unit * (1 - k), y = height + 60 + (spot.y - height - 60) * rise;
        flight.set([x, y, after > 0 ? Math.max(0, spot.size * (1 - after * 2.4)) : spot.size * (0.7 + 0.3 * Math.sin(t * 9 + spot.sway) * (1 - k) + 0.3 * k), 0], i * 4);
        seeds.set([spot.x, spot.y, 0, after > 0 ? spot.size + Math.pow(after, 1.7) * 210 * Math.max(unit, 0.7) : 0], i * 4);
      } else if (phase === 2) {
        const lag = Math.max(0, t - (i % 6) * 0.05), out = 1 - Math.pow(1 - clamp(lag / 1, 0, 1), 3);
        seeds.set([spot.x, spot.y, 0, Math.pow(lag, 2.1) * 260 * Math.max(unit, 0.7)], i * 4);
        flight.set([spot.x + Math.cos(spot.way) * out * 120 * unit, spot.y + Math.sin(spot.way) * out * 90 * unit - out * 50 * unit, lag > 0 ? spot.size * 0.45 * (1 - clamp(lag / 1, 0, 1)) : 0, 0], i * 4);
      }
    });
    if (phase === 1) born.forEach((one, i) => {
      const hole = i < HOLES, age = one.start < 0 ? 2 : (time - one.start) / one.life;
      if (age >= 1) {
        if (one.start < 0) one.start = time - random() * 2; else one.start = time + random() * (hole ? 0.4 : 1.6);
        const [x, y] = inside[Math.floor(random() * inside.length)];
        Object.assign(one, { x, y: hole ? y + 20 * unit : block[1] + 30 * unit + (y - block[1]) * 0.25, size: (hole ? 3 + random() * 8 : 3 + random() * 6) * unit, life: hole ? 1.8 + random() * 1.8 : 1.6 + random() });
      }
      const k = clamp(age, 0, 1), live = age >= 1 || age < 0 ? 0 : one.size * Math.min(1, k * 6) * (k > 0.93 ? (1 - k) / 0.07 : 1);
      (hole ? holes : loose).set([one.x + Math.sin(time * 3 + i) * 3 * unit, one.y - k * (hole ? 70 : 130) * unit, live], (hole ? i : i - HOLES) * 3);
    });
    gl.uniform1f(at.time, time % 1000);
    gl.uniform1f(at.at, t);
    gl.uniform1i(at.phase, phase);
    gl.uniform4fv(at.seeds, seeds);
    gl.uniform4fv(at.flight, flight);
    gl.uniform3fv(at.holes, holes);
    gl.uniform3fv(at.loose, loose);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
  };

  section.prepend(canvas);
  section.classList.add("on");
  let built = 0;
  new IntersectionObserver((entries) => {
    const { isIntersecting, intersectionRatio } = entries[entries.length - 1];
    if (isIntersecting && built !== section.clientWidth) { build(); built = section.clientWidth; }
    // It starts once it can be seen, and again on every visit.
    if (!isIntersecting) { seen = false; phase = 0; since = 0; return; }
    if (intersectionRatio < 0.4 && phase === 0) since = 0;
    seen = true;
    if (!running) { running = true; requestAnimationFrame(draw); }
  }, { threshold: [0, 0.1, 0.2, 0.3, 0.4, 0.5] }).observe(section);
  addEventListener("resize", () => { if (built && built !== section.clientWidth) { build(); built = section.clientWidth; } });
  section.addEventListener("click", () => { if (phase === 1) { phase = 2; since = performance.now() / 1000; } });
}

// How far each pixel is from the edge of what is drawn, minus inside (Felzenszwalb and Huttenlocher's two passes).
function distances(data: Uint8ClampedArray, w: number, h: number) {
  const pass = (hit: (n: number) => number) => {
    const grid = new Float64Array(w * h), longest = Math.max(w, h), f = new Float64Array(longest), v = new Int32Array(longest), z = new Float64Array(longest + 1);
    for (let n = 0; n < w * h; n++) grid[n] = hit(n);
    const run = (start: number, step: number, count: number) => {
      for (let i = 0; i < count; i++) f[i] = grid[start + i * step];
      let k = 0;
      v[0] = 0; z[0] = -1e20; z[1] = 1e20;
      for (let i = 1; i < count; i++) {
        let s = (f[i] + i * i - f[v[k]] - v[k] * v[k]) / (2 * i - 2 * v[k]);
        while (s <= z[k]) { k--; s = (f[i] + i * i - f[v[k]] - v[k] * v[k]) / (2 * i - 2 * v[k]); }
        k++; v[k] = i; z[k] = s; z[k + 1] = 1e20;
      }
      k = 0;
      for (let i = 0; i < count; i++) { while (z[k + 1] < i) k++; grid[start + i * step] = (i - v[k]) ** 2 + f[v[k]]; }
    };
    for (let x = 0; x < w; x++) run(x, w, h);
    for (let y = 0; y < h; y++) run(y * w, 1, w);
    return grid;
  };
  // Part-covered pixels at an edge say where in the pixel it runs.
  const cover = (n: number) => data[n * 4 + 3] / 255;
  const out = pass((n) => { const a = cover(n); return a === 0 ? 1e10 : a === 1 ? 0 : Math.max(0, 0.5 - a) ** 2; }), into = pass((n) => { const a = cover(n); return a === 1 ? 1e10 : a === 0 ? 0 : Math.max(0, a - 0.5) ** 2; });
  const field = new Float32Array(w * h);
  for (let n = 0; n < field.length; n++) field[n] = Math.min(4000, Math.sqrt(out[n])) - Math.min(4000, Math.sqrt(into[n]));
  return field;
}
