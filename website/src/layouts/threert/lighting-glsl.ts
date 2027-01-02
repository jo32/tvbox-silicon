// @ts-nocheck
// ThreeRT 61c9f4232a, android/runtime/lighting-glsl.ts, as it is there (MIT, see LICENSE). Scripts/build-apple-threert.sh has the same version.
// Keep a material's edits around Three's expanded lighting chunk. The native
// lighting model owns the actual lights, shadows and BRDF. A two-cascade patch
// consumes the two existing directional shadow samples rather than building
// another pair of shadow maps or copying the full GL lighting implementation.
type Env = Map<string, any>;

export function lightingSource(fragment: string, symbols: Env, T: any): string {
  return fragment.replace(/\/\*trtLights\*\/([\s\S]*?)\/\*trtEndLights\*\//,
    (_, chunk: string) => {
      const at = chunk.search(/\bvec3\s+geometryPosition\s*=\s*-\s*vViewPosition\s*;/);
      if (at < 0) return chunk;
      const patch = chunk.match(/#if\s+NUM_DIR_LIGHT_SHADOWS\s*==\s*2\s*#if\s+UNROLLED_LOOP_INDEX\s*==\s*0\s*if\s*\(\s*receiveShadow\s*&&\s*directLight\.visible\s*\)\s*\{([\s\S]*?)\}\s*#endif\s*#else/);
      if (!patch) throw Error("Unknown expanded lighting chunk");
      symbols.set("vDirectionalShadowCoord", [T.property("vec4"), T.property("vec4")]);
      symbols.set("trtShadowSample", [T.property("float"), T.property("float")]);
      symbols.set("trtVisibility", T.float(1));
      const body = patch[1]
        .replace(/DirectionalLightShadow\s+\w+\s*=\s*directionalLightShadows\s*\[\s*1\s*\]\s*;/g, "")
        .replace(/getShadow\(\s*directionalShadowMap\[(0|1)\]\s*,[^;()]*,\s*vDirectionalShadowCoord\[\1\]\s*\)/g, "trtShadowSample[$1]")
        .replace(/directLight\.color\s*\*=/g, "trtVisibility=");
      return chunk.slice(0, at) + "\n" + body + "\n";
    });
}

export function installLightingPatch(node: any, symbols: Env, result: Env, T: any, source: string) {
  const changed = (key: string) => result.get(key) !== symbols.get(key);
  const outgoing = symbols.get("outgoingLight");
  if (changed("outgoingLight")) {
    const original = node.setupLighting;
    node.setupLighting = function (builder: any) {
      outgoing.assign(original.call(this, builder));
      return result.get("outgoingLight");
    };
  }

  const coords = symbols.get("vDirectionalShadowCoord");
  const visibility = symbols.get("trtShadowSample");
  const before = symbols.get("reflectedLight"), after = result.get("reflectedLight");
  const fields = Object.keys(before).filter(k => before[k] !== after[k] || source.includes("reflectedLight." + k));
  if (!coords && !fields.length && !changed("clearcoatSpecularIndirect")) return;
  const originalModel = node.setupLightingModel;
  node.setupLightingModel = function (builder: any) {
    const model = originalModel.call(this, builder);
    if (!model) return model;
    const direct = model.direct, indirect = model.indirect;
    // Light data and TSL property writes belong to this one node build.
    const cascades: any[] = [];
    if (coords) model.direct = function (data: any, b: any) {
      if (data.lightNode?.light?.isDirectionalLight && data.lightNode.light.castShadow && cascades.length < 2) {
        cascades.push(data);
      } else direct.call(this, data, b);
    };
    model.indirect = function (b: any) {
      if (coords) {
        const enabled = b.object.receiveShadow && cascades.length === 2;
        for (let i = 0; i < 2; i++) {
          const lightNode = cascades[i]?.lightNode;
          if (enabled && lightNode?.shadowNode) {
            const light = lightNode.light;
            const bias = T.uniform(0).onRenderUpdate(() => light.shadow.normalBias);
            const position = T.positionWorld.add(T.normalWorldGeometry.mul(bias));
            coords[i].assign(T.lightShadowMatrix(light).mul(T.vec4(position, 1)));
            visibility[i].assign(lightNode.shadowNode.r);
          } else {
            coords[i].assign(T.vec4(.5, .5, 0, 1));
            visibility[i].assign(1);
          }
        }
        for (const [i, data] of cascades.entries()) {
          if (enabled && !i && data.lightNode.baseColorNode) {
            direct.call(this, { ...data, lightColor: data.lightNode.baseColorNode.mul(result.get("trtVisibility")) }, b);
          } else direct.call(this, data, b);
        }
      }
      indirect.call(this, b);
      const reflected = b.context.reflectedLight;
      for (const k of fields) before[k].assign(reflected[k]);
      for (const k of fields) if (before[k] !== after[k]) reflected[k].assign(after[k]);
      if (this.clearcoatSpecularIndirect && changed("clearcoatSpecularIndirect")) {
        symbols.get("clearcoatSpecularIndirect").assign(this.clearcoatSpecularIndirect);
        this.clearcoatSpecularIndirect.assign(result.get("clearcoatSpecularIndirect"));
      }
    };
    return model;
  };
}
