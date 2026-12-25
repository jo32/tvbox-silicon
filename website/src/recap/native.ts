// The film's 3D scenes in the iPhone and iPad app, drawn by ThreeRT (Vendor/ThreeRT) under the page, which goes on doing
// everything else: words, buttons, scrolling, trailers. The page sends where each scene is, every frame; here it is drawn.
// Built into the app by Scripts/build-apple-threert.sh. App/RecapFilm.swift runs it.
import { ACESFilmicToneMapping, DirectionalLight, NoToneMapping, type Camera, type Scene, type WebGLRenderer } from "three";
import { bloom } from "three/addons/tsl/display/BloomNode.js";
import { Fn, dot, float, fract, max, pass, pow, renderOutput, screenCoordinate, screenUV, select, uniform, vec2, vec3, vec4 } from "three/tsl";
import { type Node, RenderPipeline, WebGPURenderer } from "three/webgpu";
import { prepareMaterials } from "threert/materials";
import { Books } from "./books";
import { Discs } from "./discs";
import { Hall } from "./hall";
import { Ring } from "./ring";
import type { Film, Spring, View } from "./util";

// What the page sends for a frame (main.ts, `send`).
export interface Shot { part: string; t: number; clock: number; x: number; y: number; held: boolean; fade: number; at: number; open: number; head: [number, number] }
type Event = { type: "film"; open?: Film; draw?: Shot };
interface Part { update: (shot: Shot) => void; resize: (view: View) => void; pipeline: RenderPipeline; warm: () => Promise<unknown> }

const host = globalThis as unknown as { __shellEvent: (event: Event) => void; __androidPost: (message: string) => void };
const say = (message: object) => host.__androidPost(JSON.stringify(message));
const fade = uniform(0), grainTime = uniform(0);
let renderer: WebGPURenderer, shadows = 0, shot: Shot | null = null, asked = false;
const parts: Record<string, Part> = {};

// The ring's glass (ring.ts, GLASS).
const glass = (map: ReturnType<typeof pass>["getTextureNode"] extends (...a: never[]) => infer T ? T : never, width: { value: number }, rim: { value: number }) => Fn(() => {
  const w = uniform(0).onRenderUpdate(() => width.value), r = uniform(0).onRenderUpdate(() => rim.value), across = screenUV.x.sub(0.5).mul(w), d = w.mul(0.5).sub(across.abs());
  const k = select(d.lessThan(r), pow(max(float(1).sub(d.div(r)), 0), 2.4), 0), eye = across.negate().div(max(across.abs(), 1));
  let sum: Node<"vec3"> = vec3(0), all = [0, 0, 0];
  for (let i = 0; i < 7; i++) {
    const t = i / 6, weight = [1.5 - 3 * t, 1 - 1.5 * Math.abs(2 * t - 1), 3 * t - 1.5].map((value) => Math.min(1, Math.max(0, value)));
    const far = r.mul(0.3).mul(k).mul(k.mul(0.02 * (1 - 2 * t)).add(1));
    sum = sum.add(map.sample(vec2(screenUV.x.add(eye.mul(far).div(w)), screenUV.y)).rgb.mul(vec3(weight[0], weight[1], weight[2])));
    all = all.map((value, n) => value + weight[n]);
  }
  return sum.div(vec3(all[0], all[1], all[2]));
})();

function look(scene: Scene, camera: Camera, make: (picture: ReturnType<typeof pass>) => unknown) {
  const pipeline = new RenderPipeline(renderer), picture = pass(scene, camera, { samples: 4 });
  pipeline.outputColorTransform = false;
  pipeline.outputNode = vec4((make(picture) as ReturnType<typeof vec3>).mul(fade), 1);
  return { pipeline, warm: () => picture.compileAsync(renderer) };
}

async function open(film: Film) {
  renderer = new WebGPURenderer({ antialias: false });
  // The scenes' own shaders are written for browsers; ThreeRT puts them in its terms.
  prepareMaterials(renderer, null);
  await renderer.init();
  renderer.setPixelRatio(devicePixelRatio);
  renderer.setSize(innerWidth, innerHeight);
  renderer.shadowMap.enabled = true;
  // A picture put on a scene later waits for its own upload; nothing else here changes a shader.
  const lead = (row: object) => { const spring = ((row as { slide?: Spring; spin?: Spring }).slide ?? (row as { spin?: Spring }).spin)!; spring.led = true; return spring; };
  if (film.top.length) {
    const made = new Hall({ ...film, top: film.top.map((title) => ({ ...title, trailer: "" })) }, null as unknown as HTMLElement);
    parts.hall = {
      ...look(made.scene, made.camera, (picture) => {
        const seen = picture.getTextureNode(), lit = renderOutput(vec4(seen.rgb.add(bloom(seen, 0.16, 0.45, 0.86).rgb), 1), ACESFilmicToneMapping).rgb;
        // Its corners fall away, and a little grain keeps its shadows from banding.
        const d = screenUV.sub(0.5), p = screenCoordinate.xy.add(fract(grainTime).mul(517)), q = fract(vec3(p.x, p.y, p.x).mul(0.1031)), n = q.add(dot(q, q.yzx.add(33.33)));
        return lit.mul(dot(d, d).mul(-0.7).add(1)).add(fract(n.x.add(n.y).mul(n.z)).sub(0.5).mul(0.032));
      }),
      resize: (view) => made.resize(view),
      update: ({ t, clock, x, y, head: [sx, sy] }) => {
        // Nothing in the hall moves, so its shadows are drawn once; but not while its shaders were being made.
        if (shadows > 0) { shadows--; made.scene.traverse((light) => { if (light instanceof DirectionalLight) light.shadow.needsUpdate = true; }); }
        Object.assign(made.turn, { x: sx, y: sy, sx, sy }); made.update(t, clock, x, y, true);
      },
    };
  }
  if (film.wall.length >= 6) {
    const made = new Ring(film), spin = lead(made), { scene, camera, view, glass: material } = made as unknown as { scene: Scene; camera: Camera; view: { x: number }; glass: { uniforms: { rim: { value: number } } } };
    // The cards place themselves; three.js's WebGPU side asks this of every camera all the same.
    Object.assign(camera, { updateProjectionMatrix: () => {} });
    parts.ring = {
      ...look(scene, camera, (picture) => glass(picture.getTextureNode(), { get value() { return view.x; } } as { value: number }, material.uniforms.rim)),
      resize: (size) => made.resize(size),
      update: ({ t, clock, at }) => { spin.at = at; made.update(t, clock, false); },
    };
  }
  if (film.songs.length >= 3) {
    const made = new Discs(film, renderer as unknown as WebGLRenderer), slide = lead(made);
    parts.discs = {
      ...look(made.scene, made.camera, (picture) => { const seen = picture.getTextureNode(); return renderOutput(vec4(seen.rgb.add(bloom(seen, 0.14, 0.5, 0.95).rgb), 1), ACESFilmicToneMapping).rgb; }),
      resize: (view) => made.resize(view),
      update: ({ t, clock, x, y, at, held }) => { slide.at = at; made.update(t, clock, x, y, held); },
    };
  }
  if (film.books.length >= 3) {
    const made = new Books(film), slide = lead(made);
    made.scene.fog = null; // veil.native.ts
    parts.books = {
      ...look(made.scene, made.camera, (picture) => renderOutput(picture.getTextureNode(), NoToneMapping).rgb),
      resize: (view) => made.resize(view),
      update: ({ t, clock, x, y, at, held, open }) => { slide.at = at; made.opened = open; made.update(t, clock, x, y, held); },
    };
  }
  resize();
  addEventListener("resize", () => { renderer.setPixelRatio(devicePixelRatio); renderer.setSize(innerWidth, innerHeight); resize(); if (shot) asked = true; });
  requestAnimationFrame(tick);
  // Every shader is made before its scene is up, one scene at a time.
  for (const part of Object.values(parts)) await part.warm();
  shadows = 3;
  asked = !!shot;
  say({ type: "film", ready: true });
}

function resize() {
  const view: View = { width: innerWidth, height: innerHeight, ratio: devicePixelRatio, phone: Math.min(innerWidth, innerHeight) < 600 };
  for (const part of Object.values(parts)) part.resize(view);
}

function tick() {
  requestAnimationFrame(tick);
  const part = shot && parts[shot.part];
  if (!asked || !part) return;
  asked = false;
  part.update(shot!);
  fade.value = shot!.fade;
  grainTime.value = shot!.clock;
  part.pipeline.render();
}

host.__shellEvent = (event) => {
  if (event.open) open(event.open).catch((problem: Error) => say({ type: "error", message: `${problem} ${problem.stack}` }));
  if (event.draw) { shot = event.draw; asked = true; }
};
