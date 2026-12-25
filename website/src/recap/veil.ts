import type { Material } from "three";

// Sinks a whole book into the dark by its `veil` (0-1), in place of fog by depth, which would shade a cover
// unevenly. The iPhone app draws with ThreeRT, whose shaders are written another way: veil.native.ts.
export function veiled<T extends Material>(material: T, veil: { value: number }) {
  material.onBeforeCompile = (shader) => {
    shader.uniforms.veil = veil;
    shader.fragmentShader = shader.fragmentShader.replace("void main", "uniform float veil;\nvoid main").replace("#include <fog_fragment>", "gl_FragColor.rgb = mix(gl_FragColor.rgb, fogColor, veil);");
  };
  return material;
}
