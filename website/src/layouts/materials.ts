// Shaders written for WebGLRenderer, put in the terms WebGPURenderer knows, by the same translator as in the app.
import * as THREE from "three/webgpu";
import * as TSL from "three/tsl";
import { prepareMaterials as prepare } from "./threert/materials";

export function prepareMaterials(renderer: THREE.WebGPURenderer, scene: null) {
  Object.assign(globalThis, { THREE, TSL });
  prepare(renderer, scene);
}
