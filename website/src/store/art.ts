import { type Texture, TextureLoader } from "three/webgpu";
import back from "./shirt-back.webp";
import front from "./shirt-front.webp";
import { type Art, crisp } from "./shirt";

// What is printed on the shirt: made smaller from the designs, without their empty edges, and built into the script.
// Places are the pattern's (shirt.ts), as seen from that side: a small mark on the chest, the panels across the back.
const load = (url: string) => new Promise<Texture>((done, failed) => new TextureLoader().load(url, (t) => done(crisp(t)), undefined, failed));
export async function art(): Promise<Art> {
  const [f, b] = await Promise.all([load(front), load(back)]);
  return {
    colour: "#1a191c",
    front: { print: f, x: 0.225, y: 0.33, width: 0.29, height: 0.1115 },
    back: { print: b, x: 0, y: 0.27, width: 0.82, height: 0.4715 },
  };
}
