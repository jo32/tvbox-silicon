import type { Material } from "three";
import { mix, output, reference, uniform, vec4 } from "three/tsl";
import { Color } from "three/webgpu";

const dark = uniform(new Color(0x0b0b0d));

// veil.ts for ThreeRT: the same mix, as a node.
export function veiled<T extends Material>(material: T, veil: { value: number }) {
  Object.assign(material, { fog: false, outputNode: vec4(mix(output.rgb, dark, reference("value", "float", veil)), output.a) });
  return material;
}
