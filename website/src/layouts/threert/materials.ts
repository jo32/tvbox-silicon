// @ts-nocheck
// ThreeRT 61c9f4232a, android/runtime/materials.ts, as it is there (MIT, see LICENSE). Scripts/build-apple-threert.sh has the same version.
import { lightingSource, installLightingPatch } from './lighting-glsl.ts';
import {sessionBoot} from './launch.ts';
// Translate a useful subset of Three r187 ShaderMaterial at program construction.
// No per-frame scene walk, second renderer, source evaluation, or game-specific shaders.
import GLSLDecoder from "three/addons/transpiler/GLSLDecoder.js";

type Env = Map<string, any>;
type Stats = {
  shaders: number;
  patches: number;
  sprites: number;
  fallbacks: number;
  reasons: string[];
};
type Program = { vertexShader: string; fragmentShader: string; uniforms: Record<string, any> };
type State = {
  renderer: any;
  T: any;
  THREE: any;
  catalog: boolean;
  stats: Stats;
  variants: WeakMap<object, string>;
  patches: WeakMap<object, { version: number; shader: Program }>;
};
const installed = new WeakMap<object, State>();

export function materialStats(renderer: any): Stats | undefined {
  const stats = installed.get(renderer)?.stats;
  if (stats) return { ...stats, reasons: stats.reasons.slice() };
}

const operators = new Map(Object.entries({
  "+": "add", "-": "sub", "*": "mul", "/": "div", "%": "mod",
  ">": "greaterThan", "<": "lessThan", "==": "equal", "!=": "notEqual",
  ">=": "greaterThanEqual", "<=": "lessThanEqual", "&&": "and", "||": "or",
  "&": "bitAnd", "|": "bitOr", "^": "bitXor", "<<": "shiftLeft", ">>": "shiftRight",
}));
const functions = new Set((
  "float int uint bool bvec2 bvec3 bvec4 vec2 vec3 vec4 ivec2 ivec3 ivec4 uvec2 uvec3 uvec4 mat2 mat3 mat4 " +
  "abs acos all any asin atan ceil clamp cos cross degrees distance dot exp exp2 floor fract fwidth " +
  "greaterThan greaterThanEqual inverse inverseSqrt length lessThan lessThanEqual log log2 max min mix mod " +
  "normalize notEqual equal pow radians reflect refract round saturate sign sin smoothstep sqrt step tan transpose dFdx dFdy"
).split(" "));
const swizzle = /^(?:[xyzw]{1,4}|[rgba]{1,4}|[stpq]{1,4})$/;
const toneFunctions = new Map(Object.entries({
  ACESFilmicToneMapping:'acesFilmicToneMapping', LinearToneMapping:'linearToneMapping',
  ReinhardToneMapping:'reinhardToneMapping', CineonToneMapping:'cineonToneMapping',
  AgXToneMapping:'agxToneMapping', NeutralToneMapping:'neutralToneMapping',
}));
const assignment = /^(?:=|[+\-*/%&|^]=|<<=|>>=)$/;
const uniforms = /\b(?:(?:flat|smooth|noperspective)\s+)?(uniform|varying|attribute|in|out)\s+(?:(?:lowp|mediump|highp)\s+)?(\w+)\s+([^;{}]+);/g;
class Unsupported extends Error {}

function field(node: any, key: string) {
  if (node && !node.isNode && typeof node === "object" && node[key]?.isNode) return node[key];
  if (!swizzle.test(key) || !node?.[key]?.isNode) throw new Unsupported("unsupported swizzle");
  return node[key];
}

function staticInt(n: any, consts?: Map<string, number>): number | null {
  if (!n) return null;
  if (n.isNumber) {
    const v = Number(n.value.replace(/[fu]$/i, ""));
    return Number.isInteger(v) ? v : null;
  }
  if (n.isUnary && (n.type === "-" || n.type === "+")) {
    const v = staticInt(n.expression, consts);
    return v === null ? null : n.type === "-" ? -v : v;
  }
  if (n.isAccessor && consts?.has(n.property)) return consts.get(n.property)!;
  if (n.isTernary) {
    const l = staticInt(n.left, consts), r = staticInt(n.right, consts);
    if (n.cond?.isOperator && l !== null && r !== null) {
      const a = staticInt(n.cond.left, consts), b = staticInt(n.cond.right, consts);
      if (a !== null && b !== null) {
        const ok = n.cond.type === "<" ? a < b : n.cond.type === "<=" ? a <= b :
          n.cond.type === ">" ? a > b : n.cond.type === ">=" ? a >= b : n.cond.type === "==" ? a === b :
          n.cond.type === "!=" ? a !== b : null;
        if (ok !== null) return ok ? l : r;
      }
    }
  }
  if (n.isOperator) {
    const a = staticInt(n.left, consts), b = staticInt(n.right, consts);
    if (a !== null && b !== null) {
      if (n.type === "+") return a + b;
      if (n.type === "-") return a - b;
      if (n.type === "*") return a * b;
      if (n.type === "/" && b !== 0) return Math.trunc(a / b);
    }
  }
  return null;
}

// Conservative dataflow interpreter. Build nodes immediately so an unsupported operation
// can fall back before NodeBuilder compiles the material. The AST never executes as JS.
class Graph {
  // GLSL helpers have lexical scope. A caller may declare a local with
  // the same name as a global sampler used by a different helper.
  private globals?: Env;
  T: any;
  scope: Env;
  consts: Map<string, number>;
  funcs: Map<string, any>;
  budget: { steps: number; choices: number };
  discarded: any;
  continued: any;
  broken: any;
  returned = false;
  compactChoices: boolean;
  outputs: ReadonlySet<string> = new Set();
  activeFunctions = new Set<any>();
  types = new Map<string, string>();
  constructor(T: any, env: Env, compactChoices = false, funcs = new Map<string, any>(), budget = { steps: 0, choices: 0 }, consts = new Map<string, number>()) {
    this.T = T;
    this.scope = env;
    this.compactChoices = compactChoices;
    this.funcs = funcs;
    this.budget = budget;
    this.consts = consts;
  }

  select(condition: any, yes: any, no: any): any {
    ++this.budget.choices;
    // Struct fields are independent expression nodes. A branch can update
    // one field without converting the entire GLSL record to a scalar.
    if (yes && no && !yes.isNode && !no.isNode && typeof yes === "object" && typeof no === "object" &&
        !Array.isArray(yes) && Object.values(yes).every((v: any) => v?.isNode)) {
      return Object.fromEntries(Object.keys(yes).map(k =>
        [k, yes[k] === no[k] ? yes[k] : this.select(condition, yes[k], no[k])]));
    }
    const choice = this.T.select(condition, yes, no);
    // Each iteration of a translated loop can read a value from the previous
    // branch. Building that value again inside both arms duplicates sampling
    // and arithmetic exponentially. Materialize each pure choice once via
    // uniformFlow().toConst() uniformly across the whole stage; mixing non-uniform
    // SelectNodes inside a uniformFlow SelectNode leaves their private vars unassigned.
    return this.compactChoices ? choice.uniformFlow().toConst() : choice;
  }

  lookup(path: string) {
    const [name, ...fields] = path.split(".");
    if (!this.scope.has(name)) throw new Unsupported("unbound " + name);
    return fields.reduce(field, this.scope.get(name));
  }

  private width(n: any): number | undefined {
    if (n?.isAccessor) {
      const [name, key] = n.property.split(".");
      if (key && swizzle.test(key)) return key.length;
      return this.width(this.types.get(name));
    }
    const type = n?.isFunctionCall ? n.name : typeof n === 'string' ? n : undefined;
    if (typeof type !== 'string') return;
    const v = /^[iub]?vec([234])$/.exec(type);
    if (v) return +v[1];
    if (/^(float|int|uint|bool)$/.test(type)) return 1;
  }

  private write(path: string, value: any) {
    const [name, key, extra] = path.split(".");
    if (key) {
      if (extra || !swizzle.test(key)) throw new Unsupported("nested assignment");
      // Three r187 sorts SetNode components alphabetically (zw becomes wz),
      // then replaces a contiguous span. For disjoint, reordered or trailing
      // w writes, take every lane from the same original RHS.
      const lanes = "xyzw";
      const indices = [...key].map(c => lanes["xyzwrgbastpq".indexOf(c) % 4]);
      if (new Set(indices).size !== indices.length) throw new Unsupported("repeated swizzle destination");
      const src = this.lookup(name);
      const fields = indices.join("");
      value = indices.length === 1 || "xyz".includes(fields)
        ? src["set" + fields.toUpperCase()](value)
        : indices.reduce((prior, lane, i) => prior["set" + lane.toUpperCase()](value[lanes[i]]), src);
    }
    this.scope.set(name, value);
  }

  call(name: string, args: any[], rawParams?: any[]) {
    const T = this.T;
    if (this.funcs.has(name)) {
      const matches = this.funcs.get(name).filter((fn: any) => fn.params.length === args.length);
      const candidates = matches.length > 1 ? matches.filter((fn: any) =>
        fn.params.every((p: any,i: number) => {
          const width = this.width(rawParams?.[i]);
          return width === undefined || this.width(p.type) === width;
        })) : matches;
      if (candidates.length !== 1) throw new Unsupported("overload " + name);
      const fn = candidates[0];
      if (this.activeFunctions.has(fn)) throw new Unsupported("recursion " + name);
      const local: Env = new Map(this.scope);
      local.delete("__return");
      if (this.globals) for (const [key, value] of this.globals) {
        if (value?.isUniformNode || value?.isTextureNode) local.set(key, value);
      }
      for (let i = 0; i < fn.params.length; i++) local.set(fn.params[i].name, args[i]);
      const sub = new Graph(T, local, this.compactChoices, this.funcs, this.budget, new Map(this.consts));
      sub.globals = this.globals;
      sub.activeFunctions = new Set(this.activeFunctions).add(fn);
      sub.types = new Map(this.types);
      for (const param of fn.params) sub.types.set(param.name, param.type);
      // A vertex helper can initialize a global varying. Only carry
      // declared outputs across the call, never its locals or parameters.
      sub.outputs = new Set([...this.outputs].filter(name =>
        !fn.params.some((p: any) => p.name === name) && !fn.body.some((s: any) => s.isVariableDeclaration && s.name === name)));
      sub.discarded = this.discarded;
      sub.run(fn.body);
      for (const name of sub.outputs) if (sub.scope.has(name)) this.scope.set(name, sub.scope.get(name));
      this.discarded = sub.discarded;
      if (rawParams) {
        for (let i = 0; i < fn.params.length; i++) {
          const q = fn.params[i].qualifier;
          if ((q === "inout" || q === "out") && rawParams[i]?.isAccessor && sub.scope.has(fn.params[i].name)) {
            this.write(rawParams[i].property, sub.scope.get(fn.params[i].name));
          }
        }
      }
      return sub.scope.get("__return") ?? T.float(0);
    }
    const tone = toneFunctions.get(name);
    if (tone) return T[tone](args[0], T.toneMappingExposure);
    if (name === "sRGBTransferOETF" || name === "sRGBTransferEOTF")
      return T.vec4(T[name](args[0].rgb),args[0].a);
    if (name === "normalize") {
      const v = args[0], len2 = T.dot(v, v);
      return this.select(T.greaterThan(len2, 1e-20), T.mul(v, T.inverseSqrt(T.max(len2, 1e-20))), T.mul(v, 0.0));
    }
    if (name === "acos" || name === "asin") return T[name](T.clamp(args[0], -1.0, 1.0));
    if (name === "sqrt") return T.sqrt(T.max(args[0], 0.0));
    if (name === "inversesqrt" || name === "inverseSqrt") return T.inverseSqrt(T.max(args[0], 1e-20));
    if (name === "pow") return T.pow(T.max(args[0], 1e-12), args[1]);
    if (functions.has(name) && typeof T[name] === "function") return T[name](...args);
    if (name === "array") return args;
    if (name === "perspectiveDepthToViewZ") {
      const [d, near, far] = args;
      return near.mul(far).div(far.sub(near).mul(d).sub(far));
    }
    if (name === "viewZToPerspectiveDepth") {
      const [vz, near, far] = args;
      return near.add(vz).mul(far).div(far.sub(near).mul(vz));
    }
    if (name === "orthographicDepthToViewZ") {
      const [d, near, far] = args;
      return d.mul(near.sub(far)).sub(near);
    }
    if (name === "viewZToOrthographicDepth") {
      const [vz, near, far] = args;
      return vz.add(near).div(near.sub(far));
    }
    if (name === "packNormalToRGB") return T.normalize(args[0]).mul(0.5).add(0.5);
    if (name === "unpackRGBToNormal") return T.normalize(args[0].xyz.mul(2.0).sub(1.0));
    if (name === "luminance") return T.dot(args[0], T.vec3(0.2126729, 0.7151522, 0.072175));
    if (name === "unpackRGBAToDepth") {
      return T.dot(args[0], T.vec4(255 / 256, 255 / 65536, 255 / 16777216, 1 / 16777216));
    }
    if (name === "inverseTransformDirection" || name === "transformNormalByInverseViewMatrix") return T.normalize(T.vec4(args[0], 0.0).mul(args[1]).xyz);
    const [tex, uv, lod] = args;
    if (name === "textureSize") return T.ivec2(T.textureSize(tex, uv));
    if (name === "textureCube" || name === "textureCubeLod") {
      const res = tex.sample(uv);
      return name === "textureCubeLod" ? res.level(lod) : lod ? res.bias(lod) : res;
    }
    if (name === "texture2D" || name === "texture" || name === "textureLod" || name === "texelFetch") {
      // Framebuffer textures have opposite Y origins in GL and WebGPU. Uploaded
      // textures (including 3D and cube textures) need no Y inversion.
      const dynFlip = tex?._trtFlipY;
      const is2D = !tex.isCubeTextureNode && !tex.value?.isData3DTexture;
      const staticFlip = is2D && isRt2D(tex.value);
      if (name === "texelFetch") {
        const flippedY = T.int(T.textureSize(tex, lod).y).sub(1).sub(uv.y);
        const pixel = dynFlip
          ? uv.setY(uv.y.add(flippedY.sub(uv.y).mul(T.int(dynFlip))))
          : (staticFlip ? uv.setY(flippedY) : uv);
        return tex.load(pixel).level(lod);
      }
      const sampleUv = dynFlip
        ? T.vec2(uv.x, T.mix(uv.y, T.sub(1.0, uv.y), dynFlip))
        : (staticFlip ? uv.flipY() : uv);
      const result = tex.sample(sampleUv);
      if (name === "textureLod") return result.level(lod);
      return lod ? result.bias(lod) : result;
    }
    throw new Unsupported("call " + name);
  }

  expr(n: any): any {
    if (++this.budget.steps > 24576) throw new Unsupported("expression limit");
    const T = this.T;
    if (n.isNumber) {
      const value = Number(n.value.replace(/[fu]$/i, ""));
      if (!Number.isFinite(value)) throw new Unsupported("invalid numeric literal");
      return n.type === "int" ? T.int(value) : n.type === "uint" ? T.uint(value) : T.float(value);
    }
    if (n.isAccessor) return this.lookup(n.property);
    if (n.isAccessorElements) {
      let value = this.expr(n.object);
      for (const elem of n.elements) {
        if (elem.isStaticElement) value = field(value, elem.value.property);
        else {
          const index = this.expr(elem.value);
          if (Array.isArray(value)) {
            if (index?.isConstNode) {
              if (!value[index.value]) throw new Unsupported("dynamic array index");
              value = value[index.value];
            } else if (value.length > 0 && value.length <= 32) {
              let acc = value[0];
              for (let k = 1; k < value.length; k++) acc = this.select(T.equal(T.int(index), T.int(k)), value[k], acc);
              value = acc;
            } else throw new Unsupported("dynamic array index");
          } else value = value.element(index);
        }
      }
      return value;
    }
    if (n.isFunctionCall) return this.call(n.name, n.params.map((v: any) => this.expr(v)), n.params);
    if (n.isTernary) return this.select(this.expr(n.cond), this.expr(n.left), this.expr(n.right));
    if (n.isUnary) {
      const v = this.expr(n.expression);
      if (n.type === "-") return T.negate(v);
      if (n.type === "!") return T.not(v);
      if (n.type === "~") return T.bitNot(v);
      if (n.type === "+") return v;
    }
    if (n.isOperator) {
      if (n.type === "." && n.right?.isAccessor) return n.right.property.split(".").reduce(field, this.expr(n.left));
      const op = operators.get(n.type);
      if (op) return T[op](this.expr(n.left), this.expr(n.right));
    }
    throw new Unsupported("unsupported expression");
  }

  assign(stmt: any) {
    if (stmt.left.isAccessorElements && stmt.left.object?.isAccessor && stmt.left.elements.length === 1) {
      const name = stmt.left.object.property, index = staticInt(stmt.left.elements[0].value, this.consts);
      const values = this.scope.get(name);
      if (Array.isArray(values) && index !== null && index >= 0 && index < values.length && stmt.type === "=") {
        const next = values.slice();
        next[index] = this.expr(stmt.right);
        this.scope.set(name, next);
        return;
      }
    }
    if (!stmt.left.isAccessor) throw new Unsupported("indexed assignment");
    const [name, key, extra] = stmt.left.property.split(".");
    let rhs = this.expr(stmt.right);
    if (stmt.type !== "=") {
      const opKey = stmt.type.slice(0, -1);
      const op = operators.get(opKey)!;
      rhs = this.T[op](this.expr(stmt.left), rhs);
    }
    if (key) {
      const cur = this.scope.get(name);
      if (cur && !cur.isNode && typeof cur === "object" && !extra && cur[key]?.isNode) {
        this.scope.set(name, { ...cur, [key]: rhs });
        return;
      }
    }
    this.write(stmt.left.property,rhs);
  }

  // A static loop can expand into hundreds of per-vertex operations. Follow
  // the false arms of all its live-out values. When every one returns to
  // its initial value through comparisons of the form x * uniform > 0,
  // zero weights make the entire loop an identity. Test the actual uniforms
  // in the shader so edits between draws need no invalidation or recompilation.
  guardReductions = false;
  private guardLoop(before: Env) {
    const T = this.T;
    const weights = new Set<any>();
    const changes = new Map<string, any>();
    for (const [name, original] of before) {
      let v = this.scope.get(name);
      if (v === original) continue;
      changes.set(name, v);
      for (let i = 0; v !== original; ++i) {
        if (i >= 32 || !v?.isVarNode || !v.node?.isContextNode || !v.node.value?.uniformFlow) return;
        const branch = v.node.node, test = branch?.condNode;
        if (branch?.type !== "ConditionalNode" || !test?.isOperatorNode ||
            !["<", ">"].includes(test.op) || !test.bNode.isConstNode || test.bNode.value !== 0) return;
        const product = test.aNode;
        if (!product.isOperatorNode || product.op !== "*") return;
        const weight = [product.aNode, product.bNode].find(n =>
          n.isUniformNode && n.nodeType === "float" || n.isSplitNode && n.components.length === 1 &&
          n.node.isUniformNode && /^vec[234]$/.test(n.node.nodeType));
        if (!weight) return;
        weights.add(weight);
        v = branch.elseNode;
      }
    }
    if (weights.size < 8 || weights.size > 32) return;
    const active = [...weights].map(w => T.notEqual(w, T.float(0))).reduce((a, b) => T.or(a, b));
    for (const [name, value] of changes) this.scope.set(name, T.select(active, value, before.get(name)).toConst());
  }

  loop(stmt: any, top: boolean) {
    const { initialization: start, condition: cond, afterthought: after } = stmt;
    const first = start?.isVariableDeclaration ? staticInt(start.value, this.consts) : null;
    const right = cond ? staticInt(cond.right, this.consts) : null;
    if (first === null || right === null || cond?.left?.property !== start.name ||
        !["<", "<="].includes(cond.type) ||
        after?.type !== "++" || after.expression?.property !== start.name)
      throw new Unsupported("dynamic loop");
    const stop = right + (cond.type === "<=" ? 1 : 0);
    if (!Number.isInteger(first) || !Number.isInteger(stop) || stop - first > 32) throw new Unsupported("loop limit");
    const beforeLoop = this.guardReductions && top && stop - first >= 8 && !this.scope.has(start.name)
      ? new Map(this.scope) : undefined;
    const isUint = start.type === "uint";
    const prevBreak = this.broken;
    this.broken = undefined;
    for (let i = first; i < stop; i++) {
      this.scope.set(start.name, isUint ? this.T.uint(i) : this.T.int(i));
      this.consts.set(start.name, i);
      const prevCont = this.continued;
      this.continued = undefined;
      if (this.broken) {
        const before = new Map(this.scope);
        const discBefore = this.discarded;
        this.run(stmt.body);
        if (discBefore !== this.discarded) this.discarded = this.select(this.broken, discBefore ?? this.T.bool(false), this.discarded ?? this.T.bool(false));
        for (const [k, v] of this.scope) {
          if (before.has(k) && before.get(k) !== v) this.scope.set(k, this.select(this.broken, before.get(k), v));
        }
      } else {
        this.run(stmt.body);
      }
      this.continued = prevCont;
    }
    this.broken = prevBreak;
    this.scope.delete(start.name);
    this.consts.delete(start.name);
    if (beforeLoop && !this.discarded && !this.returned) this.guardLoop(beforeLoop);
  }

  // Only standalone fragment graphs have an owning Fn. Keep the interior of
  // loops and nested branches in SSA form, but let a large top-level branch
  // avoid executing every texture read on both sides of the condition.
  statements?: Array<() => void>;

  private conditional(test: any, yes: Env, no: Env) {
    const T = this.T;
    const writes: {name: string; out: any; a: any; b: any}[] = [];
    for (const [name, a] of yes) {
      const b = no.get(name);
      if (!no.has(name) || a === b) continue;
      const type = this.types.get(name);
      if (!this.scope.has(name) || !a?.isNode || !b?.isNode || !type ||
          !/^(float|int|uint|bool|[iub]?vec[234])$/.test(type)) return false;
      writes.push({name, out: T.property(type), a, b});
    }
    if (!writes.length) return false;
    for (const {name, out} of writes) this.scope.set(name, out);
    this.statements!.push(() => {
      T.If(test, () => { for (const {out, a} of writes) out.assign(a); })
        .Else(() => { for (const {out, b} of writes) out.assign(b); });
    });
    return true;
  }

  branch(stmt: any, rest: any[], top: boolean) {
    const T = this.T;
    const test = this.expr(stmt.cond);
    const before = this.scope;
    const prevDisc = this.discarded, prevCont = this.continued, prevBreak = this.broken, prevRet = this.returned;
    const yes = this.scope = new Map(before);
    this.returned = false;
    const start = this.budget.choices;
    this.run(stmt.body.concat(rest));
    const yesDisc = this.discarded, yesCont = this.continued, yesBreak = this.broken, yesRet = this.returned;
    this.discarded = prevDisc; this.continued = prevCont; this.broken = prevBreak; this.returned = false;
    const no = this.scope = new Map(before);
    const alt = stmt.elseConditional;
    this.run((alt ? alt.cond ? [alt] : alt.body : []).concat(rest));
    const noRet = this.returned;
    this.returned = prevRet || (yesRet && noRet);
    if (yesDisc !== this.discarded) this.discarded = this.select(test, yesDisc ?? T.bool(false), this.discarded ?? T.bool(false));
    if (yesCont !== this.continued) this.continued = this.select(test, yesCont ?? T.bool(false), this.continued ?? T.bool(false));
    if (yesBreak !== this.broken) this.broken = this.select(test, yesBreak ?? T.bool(false), this.broken ?? T.bool(false));
    this.scope = before;
    if (top && this.statements && !yesRet && !noRet && !yesDisc && !this.discarded &&
        this.budget.choices - start > 8 && this.conditional(test, yes, no)) return;
    for (const [k, v] of yes) {
      if (no.has(k)) before.set(k, v === no.get(k) ? v : this.select(test, v, no.get(k)));
      else if (k === "__return" || noRet) before.set(k, v);
    }
    for (const [k, v] of no) {
      if (!yes.has(k) && (k === "__return" || yesRet)) before.set(k, v);
    }
  }

  run(body: any[], top = false) {
    for (let i = 0; i < body.length; i++) {
      const stmt = body[i];
      if (stmt.isComment || stmt.isUniform || stmt.isVarying) continue;
      if (stmt.isFunctionCall) { this.expr(stmt); continue; }
      if (stmt.isVariableDeclaration) {
        for (let d = stmt; d; d = d.next) {
          this.types.set(d.name, d.type);
          this.scope.set(d.name, d.value ? this.expr(d.value) : this.call(d.type, []));
          if ((d.type === "int" || d.type === "uint") && d.value) {
            const c = staticInt(d.value, this.consts);
            if (c !== null) this.consts.set(d.name, c);
          }
        }
      } else if (stmt.isOperator && assignment.test(stmt.type)) {
        this.assign(stmt);
        if (stmt.left.isAccessor) this.consts.delete(stmt.left.property);
      }
      else if (stmt.isFor) this.loop(stmt, top);
      else if (stmt.isDiscard) this.discarded = this.T.bool(true);
      else if (stmt.isContinue) { this.continued = this.T.bool(true); this.returned = true; return; }
      else if (stmt.isBreak) { this.broken = this.T.bool(true); this.returned = true; return; }
      else if (stmt.isReturn) {
        if (stmt.value) this.scope.set("__return", this.expr(stmt.value));
        this.returned = true;
        return;
      }
      else if (stmt.isConditional && stmt.cond?.property === "true") this.run(stmt.body, top);
      else if (stmt.isConditional) {
        const jumps = (list: any[]): boolean => list.some((s: any) => s.isReturn || s.isContinue || s.isBreak ||
          (s.isConditional && (jumps(s.body) || (s.elseConditional && jumps(s.elseConditional.cond ? [s.elseConditional] : s.elseConditional.body)))));
        const early = jumps(stmt.body) || (stmt.elseConditional ? jumps(stmt.elseConditional.cond ? [stmt.elseConditional] : stmt.elseConditional.body) : false);
        this.branch(stmt, early ? body.slice(i + 1) : [], top && !early);
        if (early) return;
      } else throw new Unsupported("unsupported statement");
    }
  }

  compile(source: string) {
    const decoder = new GLSLDecoder();
    // The decoder's default gl_FragCoord polyfill assumes normalized coordinates.
    (decoder as any).keywords = [];
    // A braceless loop can have another for as its entire body. The r187
    // decoder otherwise reads that inner loop as an expression.
    const parser = decoder as any;
    const expression = parser.parseExpression;
    parser.parseExpression = function (...args: unknown[]) {
      return this.getToken()?.str === "for" ? this.parseFor() : expression.apply(this, args);
    };
    // Standalone scopes from chunk injections are otherwise parsed as array
    // literals by r187. A constant condition keeps the block's statements intact.
    // A leading unary minus after "return" is otherwise parsed as
    // subtraction with an empty Return on the left by the r187 decoder.
    const program: any = decoder.parse(source.replace(/([;{}])\s*\{/g, "$1 if(true){")
      .replace(/\breturn\s*(-[^;{}]+);/g, "return ($1);"));
    for (const stmt of program.body) {
      if (stmt.isFunctionDeclaration) {
        if (stmt.name === "main") {
          this.globals = new Map(this.scope);
          return this.run(stmt.body, true);
        }
        const overloads = this.funcs.get(stmt.name) ?? [];
        overloads.push(stmt);
        this.funcs.set(stmt.name, overloads);
      } else this.run([stmt]);
    }
    throw new Unsupported("missing main");
  }
}

// Only request injection sites the native node materials can represent. Keep Three's
// lighting, alpha test, fog and tone mapping in its normal material implementation.
const vertexTemplate = "#include <common>\nvoid main() {\n#include <beginnormal_vertex>\n#include <begin_vertex>\n#include <project_vertex>\n#include <worldpos_vertex>\n}";
const fragmentTemplate = [
  "#include <common>",
  "#include <envmap_physical_pars_fragment>",
  "void main() {",
  "#include <clipping_planes_fragment>",
  "#include <color_fragment>",
  "#include <map_fragment>",
  "#include <alphamap_fragment>",
  "#include <alphatest_fragment>",
  "#include <roughnessmap_fragment>",
  "#include <metalnessmap_fragment>",
  "#include <normal_fragment_maps>",
  "#include <emissivemap_fragment>",
  "/*trtLights*/#include <lights_fragment_begin>/*trtEndLights*/",
  "#include <lights_fragment_maps>",
  "#include <lights_fragment_end>",
  "#include <aomap_fragment>",
  "#include <opaque_fragment>",
  "}",
].join("\n");

function program(state: State, material: any): Program {
  if (material.isShaderMaterial) return material;
  const cached = state.patches.get(material);
  if (cached && cached.version === material.version) return cached.shader;
  const shader = { vertexShader: vertexTemplate, fragmentShader: fragmentTemplate, uniforms: Object.create(null) };
  material.onBeforeCompile(shader, state.renderer);
  state.patches.set(material, { version: material.version, shader });
  return shader;
}

const ALLOWED_CHUNKS = new Set([
  "common", "packing", "beginnormal_vertex", "begin_vertex", "project_vertex", "worldpos_vertex",
  "skinning_pars_vertex", "skinbase_vertex", "skinnormal_vertex", "skinning_vertex",
  "fog_pars_vertex", "fog_vertex", "fog_pars_fragment", "fog_fragment",
  "clipping_planes_fragment", "color_fragment", "map_fragment", "alphamap_fragment", "alphatest_fragment",
  "roughnessmap_fragment", "metalnessmap_fragment", "normal_fragment_maps", "emissivemap_fragment",
  "envmap_physical_pars_fragment", "lights_fragment_begin", "lights_fragment_maps", "lights_fragment_end",
  "aomap_fragment", "opaque_fragment", "tonemapping_fragment", "colorspace_fragment",
  "tonemapping_pars_fragment", "colorspace_pars_fragment",
]);

function defaultUniformValue(THREE: any, type: string) {
  switch (type) {
    case "float": case "int": case "uint": return 0;
    case "bool": return false;
    case "vec2": case "ivec2": case "uvec2": return new THREE.Vector2();
    case "vec3": case "ivec3": case "uvec3": return new THREE.Vector3();
    case "vec4": case "ivec4": case "uvec4": return new THREE.Vector4();
    case "mat2": return [1, 0, 0, 1];
    case "mat3": return new THREE.Matrix3();
    case "mat4": return new THREE.Matrix4();
    default: return null;
  }
}

function adaptGlInverseProj(src: any, scratch: any) {
  const e = src?.elements;
  if (!e || e.length !== 16) return src;
  // In WebGPURenderer, camera.projectionMatrixInverse (and W * camera.projectionMatrixInverse)
  // expects [0,1] clip depth (e[3]=0, e[7]=0, e[11]<0, e[15]>0), whereas migrated WebGL
  // ShaderMaterials pass (depth * 2 - 1) in [-1,1]. Remap column 2 & 3 on a scratch Matrix4.
  if (e[3] === 0 && e[7] === 0 && e[11] < -1e-7 && e[15] > 1e-7) {
    const out = scratch.elements;
    out[0] = e[0]; out[1] = e[1]; out[2] = e[2]; out[3] = 0;
    out[4] = e[4]; out[5] = e[5]; out[6] = e[6]; out[7] = 0;
    out[8] = e[8] * 0.5; out[9] = e[9] * 0.5; out[10] = e[10] * 0.5; out[11] = e[11] * 0.5;
    out[12] = e[12] + out[8]; out[13] = e[13] + out[9]; out[14] = e[14] + out[10]; out[15] = e[15] + out[11];
    return scratch;
  }
  return src;
}

function isRt2D(t: any): boolean {
  return !!(t && !t.isCubeTexture && !t.isData3DTexture && !t.isDataArrayTexture &&
    (t.isRenderTargetTexture || t.isFramebufferTexture || t.isDepthTexture));
}

function uniform(state: State, material: any, name: string, type: string, index?: number) {
  const { T, THREE } = state;
  const stride = /^(?:[iu]?vec2)$/.test(type) ? 2 : /^(?:[iu]?vec3)$/.test(type) ? 3 : /^(?:[iu]?vec4)$/.test(type) ? 4 : 1;
  const tupleScratch = index !== undefined && stride > 1 ? defaultUniformValue(THREE, type) : null;
  const matScratch = type === "mat4" && material.isShaderMaterial ? new THREE.Matrix4() : null;
  // Three shares programs across materials. Always use the *current* draw's
  // uniforms, including changes made between two renders of a ping-pong pass.
  function value(current: any) {
    const data = program(state, current).uniforms[name]?.value;
    if (index === undefined) return matScratch && data ? adaptGlInverseProj(data, matScratch) : data;
    if (ArrayBuffer.isView(data) && tupleScratch && typeof (data as any).length === "number") {
      const arr = data as unknown as ArrayLike<number>;
      const base = index * stride;
      if (stride === 2) tupleScratch.set(arr[base] ?? 0, arr[base + 1] ?? 0);
      else if (stride === 3) tupleScratch.set(arr[base] ?? 0, arr[base + 1] ?? 0, arr[base + 2] ?? 0);
      else tupleScratch.set(arr[base] ?? 0, arr[base + 1] ?? 0, arr[base + 2] ?? 0, arr[base + 3] ?? 0);
      return tupleScratch;
    }
    return data?.[index];
  }
  const first = value(material);
  if (type === "sampler2D") {
    const node = T.uniformTexture(first ?? undefined).setUpdateMatrix(false);
    const empty = first ? undefined : node.value;
    node._trtFlipY = T.uniform(isRt2D(first) ? 1 : 0, "float")
      .onObjectUpdate((frame: any) => isRt2D(value(frame.material)) ? 1 : 0);
    return node.onObjectUpdate((frame: any) => value(frame.material) ?? empty);
  }
  if (type === "sampler3D") {
    const empty = new THREE.Data3DTexture(new Uint8Array(4), 1, 1, 1);
    empty.needsUpdate = true;
    const node = T.texture3D(first ?? empty);
    return node.onObjectUpdate((frame: any) => value(frame.material) ?? empty);
  }
  if (type === "samplerCube") {
    const side = new THREE.DataTexture(new Uint8Array(4), 1, 1);
    side.needsUpdate = true;
    const empty = new THREE.CubeTexture([side, side, side, side, side, side]);
    empty.needsUpdate = true;
    const node = T.cubeTexture(first ?? empty);
    return node.onObjectUpdate((frame: any) => value(frame.material) ?? empty);
  }
  const fallbackVal = first ?? defaultUniformValue(THREE, type);
  if (!functions.has(type) || fallbackVal == null) throw new Unsupported("uniform " + type);
  const uniformType = fallbackVal?.isColor && type === "vec3" ? "color" : type;
  const vec3Scratch = uniformType === "vec3" ? new THREE.Vector3() : null;
  return T.uniform(fallbackVal, uniformType).onObjectUpdate((frame: any) => {
    const v = value(frame.material) ?? fallbackVal;
    if (vec3Scratch && v?.isColor) return vec3Scratch.set(v.r, v.g, v.b);
    return v;
  });
}

function compile(state: State, material: any, node: any, shader: Program, sprites: boolean) {
  const { T, THREE } = state;
  const symbols: Env = new Map(Object.entries({
    true: T.bool(true), false: T.bool(false), PI: T.float(Math.PI),
    gl_InstanceID: T.instanceIndex, gl_VertexID: T.vertexIndex, gl_FrontFacing: T.frontFacing,
    gl_FragCoord: T.vec4(T.screenCoordinate.x, T.screenSize.y.sub(T.screenCoordinate.y), T.depth, 1),
    position: sprites ? T.attribute("trtPosition", "vec3") : T.positionLocal,
    gl_PointCoord: sprites ? T.uv().flipY() : T.vec2(0.5),
    transformed: T.positionLocal, normal: T.normalLocal, objectNormal: T.normalLocal, uv: T.uv(), color: material.defines?.USE_COLOR_ALPHA ? T.vertexColor() : T.vertexColor().rgb,
    modelViewMatrix: T.modelViewMatrix, projectionMatrix: T.cameraProjectionMatrix,
    modelMatrix: T.modelWorldMatrix, viewMatrix: T.cameraViewMatrix,
    normalMatrix: T.modelNormalMatrix, cameraPosition: T.cameraPosition,
    // setupPosition has already transformed positionLocal and normalLocal.
    instanceMatrix: T.mat4(), instanceColor: T.instanceColor,
  }));
  const declared = new Set<string>();
  const stage = (source: string, vertex: boolean): [string, string[]] => {
    if (source.length > 65536) throw new Unsupported("source limit");
    let src = source.replace(/\/\*[\s\S]*?\*\/|\/\/[^\n]*/g, "")
      .replace(/\bprecision\s+\w+\s+\w+;/g, "");
    const reflFn = !material.isShaderMaterial && !vertex
      ? src.match(/\breflectVec\s*=\s*(\w+)\s*\(\s*reflectVec\s*\)\s*;/)?.[1]
      : undefined;
    src = src.replace(/#include\s*<(\w+)>/g, (_, chunk: string) => {
      if ((chunk === 'dithering_pars_fragment' || chunk === 'dithering_fragment') &&
          !material.dithering && !material.defines?.DITHERING) return "";
      if (!ALLOWED_CHUNKS.has(chunk)) throw new Unsupported("chunk " + chunk);
      return "";
    });
    if (/#\s*(?:if|ifdef|ifndef|elif|define|undef)\b/.test(src) || Object.keys(material.defines ?? {}).length > 0 || state.variants.has(material)) {
      let defines = state.variants.get(material) ?? "";
      for (const [key, value] of Object.entries(material.defines ?? {})) {
        if (/^\w+(?:\(\s*\w+(?:\s*,\s*\w+)*\s*\))?$/.test(key) && value !== false && value !== undefined && value !== null) {
          const body = typeof value === "boolean" || value === "" ? "1" : String(value);
          defines += "#define " + key + " " + body + "\n";
        }
      }
      src = (new GLSLDecoder() as any).preprocess(defines + src);
    }
    if (reflFn) src = src.replace(/\}\s*$/, `reflectVec = ${reflFn}(reflectVec);\n}`);
    // A GL output pass can explicitly request the same display transform
    // that WebGPU already applies to the screen. Fold only the matching
    // terminal operations. A different or intermediate transform must
    // still be translated (or rejected), never silently discarded.
    if (!vertex && material.isRawShaderMaterial &&
        (state.renderer.isOutputTarget || state.renderer.getRenderTarget?.()?.isPostProcessingRenderTarget)) {
      if (state.renderer.outputColorSpace === THREE.SRGBColorSpace)
        src = src.replace(/\bgl_FragColor\s*=\s*sRGBTransferOETF\s*\(\s*gl_FragColor\s*\)\s*;(?=\s*\}\s*$)/, "");
      src = src.replace(/\bgl_FragColor\.rgb\s*=\s*((?:ACESFilmic|Linear|Reinhard|Cineon|AgX|Neutral)ToneMapping)\s*\(\s*gl_FragColor\.rgb\s*\)\s*;(?=\s*\}\s*$)/,
        (stmt: string, name: string) => THREE[name] === state.renderer.toneMapping ? "" : stmt);
    }
    if (/#\s*(?:if|elif|ifdef|ifndef|include|pragma)\b/.test(src)) throw new Unsupported("preprocessor directive");
    // GLSLDecoder's literalRegExp requires an ASCII letter first; remap leading-underscore identifiers.
    src = src.replace(/(?<![\w.])_([A-Za-z0-9_]+)/g, "trtU_$1");
    const rawName = (id: string) => id.startsWith("trtU_") ? "_" + id.slice(5) : id;
    const outputs: string[] = [];
    src = src.replace(uniforms, (_, d: string, type: string, names: string) => {
      for (const field of names.split(",")) {
        const key = field.trim().match(/^(\w+)(?:\s*\[\s*(\d+)\s*\])?$/);
        if (!key) throw new Unsupported("declaration");
        const [, name, size] = key;
        const orig = rawName(name);
        if (d === "uniform") {
          if (size && +size > 64) throw new Unsupported("uniform array limit");
          // A declared uniform (notably vec3 color) has priority over
          // implicit renderer attributes. Bind it only once across stages.
          if (declared.has(name)) continue;
          declared.add(name);
          symbols.set(name, size
            ? Array.from({ length: +size }, (_, i) => uniform(state, material, orig, type, i))
            : uniform(state, material, orig, type));
        } else if (d === "attribute" || (vertex && d === "in")) {
          if (!symbols.has(name)) symbols.set(name, T.attribute(orig, type));
        } else if (d === "out" || (vertex && d === "varying")) {
          if (size) {
            if (+size < 1 || +size > 32) throw new Unsupported("varying array limit");
            symbols.set(name, new Array(+size));
          }
          outputs.push(name);
        }
      }
      return "";
    });
    return [src, outputs];
  };
  const [vertex, varyings] = stage(shader.vertexShader, true);
  const [fragment, outputs] = stage(material.isShaderMaterial ? shader.fragmentShader : lightingSource(shader.fragmentShader, symbols, T), false);
  let vert = new Graph(T, new Map(symbols));
  vert.outputs = new Set(varyings);
  vert.compile(vertex);
  if (vert.budget.choices > 8) {
    vert = new Graph(T, new Map(symbols), true);
    vert.outputs = new Set(varyings);
    vert.guardReductions = true;
    vert.compile(vertex);
  }
  for (const name of varyings) {
    if (vert.scope.has(name)) {
      const value=vert.lookup(name);
      symbols.set(name, Array.isArray(value) ? value.map(v=>T.varying(v)) : T.varying(value));
    }
  }

  symbols.set("vUv", symbols.get("vUv") ?? T.uv());
  symbols.set("vMapUv", symbols.get("vMapUv") ?? T.uv());
  symbols.set("vNormalMapUv", symbols.get("vNormalMapUv") ?? T.uv());
  symbols.set("vRoughnessMapUv", symbols.get("vRoughnessMapUv") ?? T.uv());
  symbols.set("vMetalnessMapUv", symbols.get("vMetalnessMapUv") ?? T.uv());
  symbols.set("vEmissiveMapUv", symbols.get("vEmissiveMapUv") ?? T.uv());
  symbols.set("vAoMapUv", symbols.get("vAoMapUv") ?? T.uv());
  symbols.set("normal", T.normalViewGeometry);
  symbols.set("geometryNormal", T.normalView);
  symbols.set("geometryViewDir", T.positionViewDirection);
  symbols.set("vNormal", T.normalViewGeometry);
  symbols.set("fogDensity", T.uniform(0, "float").onRenderUpdate((f: any) => f.scene?.fog?.density ?? 0));
  symbols.set("tbn", T.TBNViewMatrix);
  symbols.set("vViewPosition", T.positionView.negate());
  symbols.set("diffuseColor", T.vec4(T.materialColor));
  symbols.set("totalEmissiveRadiance", T.materialEmissive);
  if (!material.isShaderMaterial) {
    const emptyWhite = new THREE.DataTexture(new Uint8Array([255, 255, 255, 255]), 1, 1);
    emptyWhite.needsUpdate = true;
    const emptyNormal = new THREE.DataTexture(new Uint8Array([128, 128, 255, 255]), 1, 1);
    emptyNormal.needsUpdate = true;
    const mapTex = T.uniformTexture(material.map ?? emptyWhite).setUpdateMatrix(false)
      .onObjectUpdate((frame: any) => frame.material?.map ?? emptyWhite);
    const flipMap = T.uniform(isRt2D(material.map) && !(material.map?.repeat?.y < 0) ? 1 : 0, "float")
      .onObjectUpdate((frame: any) => isRt2D(frame.material?.map) && !(frame.material?.map?.repeat?.y < 0) ? 1 : 0);
    const normTex = T.uniformTexture(material.normalMap ?? emptyNormal).setUpdateMatrix(false)
      .onObjectUpdate((frame: any) => frame.material?.normalMap ?? emptyNormal);
    symbols.set("map", mapTex);
    let vMapUv = symbols.get("vMapUv");
    if (material.map && !varyings.includes("vMapUv") && /\b(?:map|sampledDiffuseColor|vMapUv)\b/.test(fragment)) {
      // Use the same sampler for Three's base color and explicit GLSL map
      // reads. Otherwise a detail layer costs two fragment bindings.
      const transform = T.uniform(material.map.matrix, "mat3").onObjectUpdate((frame: any) => {
        const map = frame.material?.map ?? emptyWhite;
        if (map.matrixAutoUpdate) map.updateMatrix();
        return map.matrix;
      });
      vMapUv = transform.mul(T.vec3(T.uv(material.map.channel ?? 0), 1)).xy;
      symbols.set("vMapUv", vMapUv);
    }
    const sample = material.map
      ? mapTex.sample(T.vec2(vMapUv.x, T.mix(vMapUv.y, T.sub(1.0, vMapUv.y), flipMap)))
      : T.vec4(1);
    symbols.set("sampledDiffuseColor", sample);
    // onBeforeCompile may replace map_fragment entirely. Such a shader
    // starts with the tint, then supplies its own (often blended) texels.
    // Applying Three's default materialColor here would multiply them twice.
    if (material.map && material.color) {
      const tint = T.vec4(T.materialReference("color", "color"), 1);
      if (!/#include\s*<map_fragment>/.test(shader.fragmentShader)) symbols.set("diffuseColor", tint);
      else if (/\b(?:map|sampledDiffuseColor)\b/.test(fragment)) symbols.set("diffuseColor", tint.mul(sample));
    }
    // A custom coverage test replaces the fixed cutoff, including in
    // distant mip levels where coverage can be below the fixed threshold.
    if (!/#include\s*<alphatest_fragment>/.test(shader.fragmentShader)) node.alphaTest = 0;
    symbols.set("normalMap", normTex);
    const unit = new THREE.Vector2(1, 1);
    symbols.set("normalScale", T.uniform(material.normalScale ?? unit, "vec2")
      .onObjectUpdate((f: any) => f.material?.normalScale ?? unit));
    symbols.set("material", { specularColor: T.specularColor });
    symbols.set("outgoingLight", T.property("vec3"));
    symbols.set("roughnessFactor", T.materialRoughness);
    symbols.set("metalnessFactor", T.materialMetalness);
    symbols.set("ambientOcclusion", T.float(1));
    symbols.set("irradiance", T.irradiance);
    symbols.set("iblIrradiance", T.iblIrradiance);
    symbols.set("radiance", T.radiance);
    const defaultReflect = T.pow4(T.roughness).mix(T.positionViewDirection.negate().reflect(T.normalView), T.normalView)
      .normalize().transformDirection(T.cameraWorldMatrix);
    symbols.set("reflectVec", defaultReflect);
    symbols.set("reflectedLight", {
      indirectDiffuse: T.property("vec3"), indirectSpecular: T.property("vec3"),
      directDiffuse: T.property("vec3"), directSpecular: T.property("vec3"),
    });
    symbols.set("clearcoatSpecularIndirect", T.property("vec3"));
    symbols.set("gl_FragColor", T.output);
  }
  // Keep lazy branches for short shaders. Compact long choice graphs to bound pipeline size.
  let frag = new Graph(T, new Map(symbols));
  frag.compile(fragment);
  if (frag.budget.choices > 8) {
    frag = new Graph(T, new Map(symbols), true);
    if (material.isShaderMaterial) frag.statements = [];
    frag.compile(fragment);
  }
  if (material.isShaderMaterial) {
    let clip = vert.lookup("gl_Position");
    // Cameras use native [0,1] clip depth. Only raw GL clip vertices need remapping.
    if (!/\bprojectionMatrix\b/.test(vertex)) clip = T.vec4(clip.xy, clip.z.add(clip.w).mul(0.5), clip.w);
    if (sprites) {
      const offset = T.uv().mul(2).sub(1).mul(vert.lookup("gl_PointSize")).div(T.screenSize).mul(clip.w);
      clip = T.vec4(clip.xy.add(offset), clip.zw);
    }
    node.vertexNode = clip;
    const color = frag.lookup(outputs[0] ?? "gl_FragColor");
    const {discarded, statements} = frag;
    node.fragmentNode = discarded || statements?.length
      ? T.Fn(() => {
          if (statements) for (const emit of statements) emit();
          if (discarded) T.Discard(discarded);
          return color;
        })()
      : color;
  } else {
    const position = vert.lookup("transformed");
    if (position !== T.positionLocal) node.positionNode = position;
    for (const [symbol, output] of [
      ["diffuseColor", "colorNode"], ["totalEmissiveRadiance", "emissiveNode"], ["normal", "normalNode"],
      ["roughnessFactor", "roughnessNode"], ["metalnessFactor", "metalnessNode"], ["ambientOcclusion", "aoNode"],
      ["gl_FragColor", "outputNode"],
    ]) {
      if (frag.lookup(symbol) !== symbols.get(symbol)) node[output] = frag.lookup(symbol);
    }
    installLightingPatch(node, symbols, frag.scope, T, fragment);
    if (frag.discarded) node.maskNode = T.not(frag.discarded);
    const irr = frag.lookup("irradiance"), ibl = frag.lookup("iblIrradiance"), rad = frag.lookup("radiance");
    const refl = frag.lookup("reflectVec");
    const hasLightPatch = irr !== symbols.get("irradiance") || ibl !== symbols.get("iblIrradiance") || rad !== symbols.get("radiance");
    const hasReflPatch = refl !== symbols.get("reflectVec");
    if (hasLightPatch || hasReflPatch) {
      const origSetup = node.setupMaterialLightings.bind(node);
      node.setupMaterialLightings = function (builder: any) {
        const list = origSetup(builder);
        if (hasReflPatch) {
          for (const item of list) {
            if (item?.type === "EnvironmentNode" && item.envNode) {
              const baseEnv = item.envNode;
              // Override radiance getUV on the PMREM node via a wrapper setup
              const origEnvSetup = item.setup.bind(item);
              item.setup = function (b: any) {
                origEnvSetup(b);
                if (this._pmremNode) {
                  const pmrem = this._pmremNode;
                  b.context.radiance.assign(pmrem.context({ getUV: () => refl, getTextureLevel: () => T.roughness }).mul(T.materialEnvIntensity));
                }
              };
            }
          }
        }
        if (hasLightPatch) {
          class PatchLightingNode extends THREE.LightingNode {
            setup(b: any) {
              if (irr !== symbols.get("irradiance")) b.context.irradiance.assign(irr);
              if (ibl !== symbols.get("iblIrradiance")) b.context.iblIrradiance.assign(ibl);
              if (rad !== symbols.get("radiance")) b.context.radiance.assign(rad);
            }
          }
          list.push(new PatchLightingNode());
        }
        return list;
      };
    }
  }
}

function basicNode(THREE: any, material: any) {
  const node = new THREE.NodeMaterial();
  for (const prop of [
    "transparent", "opacity", "side", "depthWrite", "depthTest", "blending",
    "blendEquation", "blendSrc", "blendDst", "blendEquationAlpha", "blendSrcAlpha", "blendDstAlpha",
    "polygonOffset", "polygonOffsetFactor", "polygonOffsetUnits", "alphaTest", "dithering",
    "toneMapped", "fog", "premultipliedAlpha",
  ]) {
    if (material[prop] !== undefined) node[prop] = material[prop];
  }
  if (material.isShaderMaterial && !/#include\s*<premultiplied_alpha_fragment>/.test(material.fragmentShader ?? "")) {
    node.setupPremultipliedAlpha = (_builder: any, outputNode: any) => outputNode;
  }
  return node;
}

function fallback(state: State, material: any) {
  const node = basicNode(state.THREE, material);
  const T = state.T;
  const entries = Object.entries<any>(material.uniforms ?? {});
  const input = entries.find(([, u]) => u?.value?.isTexture && !u.value.isCubeTexture && !u.value.isData3DTexture && !u.value.isDataArrayTexture);
  if (input) {
    const tex = uniform(state, material, input[0], "sampler2D");
    node.fragmentNode = tex.sample(tex.value.isRenderTargetTexture ? T.uv().flipY() : T.uv());
  } else {
    const tint = entries.find(([, u]) => u?.value?.isColor);
    const rgb = tint ? uniform(state, material, tint[0], "vec3") : T.vec3(1);
    node.fragmentNode = T.vec4(rgb, T.materialOpacity);
  }
  return node;
}

// WebGPU has 1-pixel points. Reuse point buffers as per-instance attributes on a
// quad, leaving the application's scene graph and original draw ranges intact.
function installPointSprites(state: State) {
  const { renderer, THREE, stats } = state;
  const sprites = new WeakSet<object>();
  if (!renderer.renderObject) return sprites;
  // r187 compileAsync bypasses setRenderObjectFunction. Intercept the shared draw
  // method so precompilation sees the same instance layout as render().
  const previous = renderer.renderObject;
  const meshes = new WeakMap<any, any>();
  renderer.renderObject = function (
    object: any, scene: any, camera: any, geometry: any, material: any, group: any, lights: any, clipping: any, pass: any,
  ) {
    if (material.isShaderMaterial && object.isInstancedMesh) {
      state.variants.set(material, object.instanceColor
        ? "#define USE_INSTANCING 1\n#define USE_INSTANCING_COLOR 1\n"
        : "#define USE_INSTANCING 1\n");
    }
    if (object.isPoints && material.isShaderMaterial && /\bgl_PointSize\b/.test(material.vertexShader) && !geometry.index) {
      let cached = meshes.get(geometry);
      const start = geometry.drawRange.start;
      if (!cached || cached.start !== start) {
        if (cached) cached.mesh.geometry.dispose();
        const quad = new THREE.InstancedBufferGeometry().copy(new THREE.PlaneGeometry(1, 1));
        const buffers = [];
        for (const [name, source] of Object.entries<any>(geometry.attributes)) {
          if (!source.isBufferAttribute) continue;
          const data = start ? source.array.subarray(start * source.itemSize) : source.array;
          const instance = new THREE.InstancedBufferAttribute(data, source.itemSize, source.normalized);
          instance.setUsage(source.usage);
          quad.setAttribute(name === "position" ? "trtPosition" : name, instance);
          buffers.push({ source, instance });
        }
        if (!cached) {
          geometry.addEventListener("dispose", () => {
            meshes.get(geometry)?.mesh.geometry.dispose();
            meshes.delete(geometry);
          });
        }
        cached = { start, mesh: new THREE.Mesh(quad, material), buffers };
        meshes.set(geometry, cached);
        stats.sprites++;
      }
      sprites.add(material);
      const { mesh, buffers } = cached;
      mesh.geometry.instanceCount = Math.max(0, Math.min(geometry.drawRange.count, geometry.attributes.position.count - start));
      for (const pair of buffers) pair.instance.version = pair.source.version;
      mesh.matrixWorld.copy(object.matrixWorld);
      mesh.material = material;
      mesh.receiveShadow = object.receiveShadow;
      mesh.layers.mask = object.layers.mask;
      mesh.onBeforeRender = object.onBeforeRender;
      mesh.onAfterRender = object.onAfterRender;
      object = mesh;
      geometry = mesh.geometry;
    }
    previous.call(renderer, object, scene, camera, geometry, material, group, lights, clipping, pass);
  };
  return sprites;
}

/** Safe to call at the start of every render, including nested render-target passes. */
export function prepareMaterials(renderer: any, _scene: any, boot = sessionBoot): void {
  if (!renderer?.library?.fromMaterial || installed.has(renderer)) return;
  const { THREE, TSL: T } = globalThis as any;
  if (!THREE?.NodeMaterial || !T?.Fn) return;
  const stats: Stats = { shaders: 0, patches: 0, sprites: 0, fallbacks: 0, reasons: [] };
  const catalog = !!boot?.game?.revision;
  const state = { renderer, THREE, T, stats, catalog, patches: new WeakMap(), variants: new WeakMap() };
  installed.set(renderer, state);
  const sprites = installPointSprites(state);
  const library = renderer.library;
  const stock = library.fromMaterial;
  library.fromMaterial = function (material: any) {
    if (material.isNodeMaterial) return material;
    const custom = material.isShaderMaterial;
    // A depth-only override (e.g. for a contact shadow target) still
    // needs geometry and depth writes, but no lighting or color attachment.
    const depthOnly = material.isMeshDepthMaterial && material.colorWrite === false;
    const node = custom || depthOnly ? basicNode(THREE, material) : stock.call(this, material);
    if (depthOnly) {
      node.colorWrite = false;
      node.colorNode = T.vec4(0, 0, 0, 1);
    }
    if (!node) return node;
    if (!custom && !Object.hasOwn(material, "onBeforeCompile")) {
      if (!node.colorNode && isRt2D(material.map) && !(material.map?.repeat?.y < 0)) {
        const emptyWhite = new THREE.DataTexture(new Uint8Array([255, 255, 255, 255]), 1, 1);
        emptyWhite.needsUpdate = true;
        const mapTex = T.uniformTexture(material.map ?? emptyWhite).setUpdateMatrix(false)
          .onObjectUpdate((frame: any) => frame.material?.map ?? emptyWhite);
        const flipMap = T.uniform(1, "float")
          .onObjectUpdate((frame: any) => isRt2D(frame.material?.map) && !(frame.material?.map?.repeat?.y < 0) ? 1 : 0);
        const baseUv = T.uv();
        const uv = T.vec2(baseUv.x, T.mix(baseUv.y, T.sub(1.0, baseUv.y), flipMap));
        const tint = material.color !== undefined
          ? T.uniform(material.color, "color").onObjectUpdate((frame: any) => frame.material?.color ?? material.color)
          : T.vec3(1);
        node.colorNode = T.vec4(tint, 1).mul(mapTex.sample(uv));
      }
      return node;
    }
    try {
      compile(state, material, node, program(state, material), sprites.has(material));
      // r187's observer scans builder.material (the original GLSL material).
      // Its translated nodes are on this adapter. Without a full node update,
      // unchanged transforms/targets can freeze live uniforms on later draws.
      const observe = node.setupObserver;
      node.setupObserver = function (builder: any) {
        const observer = observe.call(this, builder);
        observer.hasNode = true;
        return observer;
      };
      if (custom) stats.shaders++;
      else stats.patches++;
      return node;
    } catch (error) {
      const reason = error instanceof Unsupported ? error.message : "invalid shader";
      if (stats.reasons.length < 8 && !stats.reasons.includes(reason)) stats.reasons.push(reason);
      if (state.catalog) {
        // A published scene must never silently substitute a different shader.
        const name = String(material.type || (custom ? "ShaderMaterial" : "material"));
        throw new Error("ThreeRT cannot translate " + name + " in this revision: " + reason);
      }
      stats.fallbacks++;
      return custom ? fallback(state, material) : stock.call(this, material);
    }
  };
}
