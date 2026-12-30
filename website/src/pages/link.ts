// Joins the files of a layout project (ScriptAssets/layouts/guide.md) for ThreeRT, which runs classic scripts only: every module
// becomes a function, run once, after the ones it imports. On the way each loop gets a count, so that a page that never
// ends is stopped instead of hanging the app, and the names a page has no business with are hidden from it.
import { parse } from "acorn";

type Node = { type: string; start: number; end: number; [key: string]: any };
type Exports = Record<string, unknown>;

/** Loop steps a page may take in one frame, and while it starts. */
const FRAME = 3_000_000, START = 40_000_000;
export const budget = { n: 0, most: FRAME };
export function allow(starting = false) { budget.n = 0; budget.most = starting ? START : FRAME; }
function overrun(): never {
  const steps = budget.most.toLocaleString("en-US"), when = budget.most === START ? "while starting" : "in one frame";
  allow();
  throw new Error(`Too many loop steps ${when} (more than ${steps}): a loop never ends, or it is too much work for a phone`);
}

const LOOPS = new Set(["ForStatement", "WhileStatement", "DoWhileStatement", "ForInStatement", "ForOfStatement"]);
// `eval` and `arguments` can't be parameters of strict code; `eval` is taken away by native.ts.
const HIDDEN = ["globalThis", "window", "self", "document", "fetch", "XMLHttpRequest", "WebSocket", "Worker", "importScripts", "localStorage", "Function",
  "__native", "__androidPost", "__androidEvent", "__shellEvent"];
const Make = Function; // native.ts takes it away from everyone else

/** `./cards.js` as `pages/explore.js` means it: `pages/cards.js`. */
export function resolve(name: string, from: string): string {
  if (!/^\.{1,2}\//.test(name)) throw new Error(`${from}: import "${name}" isn't there. Files of the project start with ./ or ../; besides them there are "three", "three/webgpu", "three/tsl" and the addons of the guide`);
  const parts = from.split("/").slice(0, -1);
  for (const part of name.split("/")) {
    if (part === ".") continue;
    if (part !== "..") parts.push(part);
    else if (parts.pop() === undefined) throw new Error(`${from}: import "${name}" is outside the project`);
  }
  return parts.join("/");
}

function names(pattern: Node | null): string[] {
  switch (pattern?.type) {
    case "Identifier": return [pattern.name];
    case "ObjectPattern": return pattern.properties.flatMap((one: Node) => names(one.type === "RestElement" ? one.argument : one.value));
    case "ArrayPattern": return pattern.elements.flatMap(names);
    case "AssignmentPattern": return names(pattern.left);
    case "RestElement": return names(pattern.argument);
    default: return [];
  }
}
const called = (node: Node): string => node.type === "Literal" ? String(node.value) : node.name;

/** One module as the body of a function, on the lines it was written on. */
export function translate(path: string, code: string): { body: string; imports: string[] } {
  let tree: Node;
  try { tree = parse(code, { ecmaVersion: 2023, sourceType: "module" }) as unknown as Node; }
  catch (problem) { throw new Error(`${path}: ${(problem as Error).message}`); }
  const edits: [number, number, string][] = [], imports: string[] = [], out: string[] = [];
  const give = (name: string, local: string) => out.push(`${JSON.stringify(name)}: () => ${local}`);
  // What a statement leaves behind keeps its line breaks, so that a mistake is reported on the right line.
  const lines = (node: Node) => "\n".repeat(code.slice(node.start, node.end).split("\n").length - 1);
  let head = "", count = 0;
  const bring = (source: string) => { imports.push(source); const name = `__m${count++}`; head += `const ${name} = __import(${JSON.stringify(source)});`; return name; };
  const pick = (from: string, source: string, name: string) => `__pick(${from}, ${JSON.stringify(source)}, ${JSON.stringify(name)})`;

  for (const node of tree.body as Node[]) {
    if (node.type === "ImportDeclaration") {
      const source = node.source.value as string, from = bring(source);
      for (const one of node.specifiers as Node[]) {
        const value = one.type === "ImportNamespaceSpecifier" ? from : pick(from, source, one.type === "ImportDefaultSpecifier" ? "default" : called(one.imported));
        head += `const ${one.local.name} = ${value};`;
      }
      edits.push([node.start, node.end, lines(node)]);
    } else if (node.type === "ExportNamedDeclaration") {
      if (node.declaration) {
        const made = node.declaration as Node;
        for (const name of made.type === "VariableDeclaration" ? made.declarations.flatMap((one: Node) => names(one.id)) : [made.id.name]) give(name, name);
        edits.push([node.start, made.start, ""]);
      } else {
        const source = node.source?.value as string | undefined, from = source === undefined ? "" : bring(source);
        for (const one of node.specifiers as Node[]) give(called(one.exported), source === undefined ? one.local.name : pick(from, source, called(one.local)));
        edits.push([node.start, node.end, lines(node)]);
      }
    } else if (node.type === "ExportAllDeclaration") {
      const from = bring(node.source.value);
      if (node.exported) give(called(node.exported), from); else head += `__all(${from});`;
      edits.push([node.start, node.end, lines(node)]);
    } else if (node.type === "ExportDefaultDeclaration") {
      const made = node.declaration as Node;
      if (/^(Function|Class)Declaration$/.test(made.type) && made.id) { give("default", made.id.name); edits.push([node.start, made.start, ""]); }
      else { give("default", "__default"); edits.push([node.start, made.start, "const __default = "]); if (code[node.end - 1] !== ";") edits.push([node.end, node.end, ";"]); }
    }
  }

  const walk = (node: any) => {
    if (!node || typeof node.type !== "string") return;
    if (node.type === "ImportExpression") throw new Error(`${path}: import() isn't there; use import … from "…" at the top`);
    if (node.type === "MetaProperty" && node.meta.name === "import") throw new Error(`${path}: import.meta isn't there`);
    if (LOOPS.has(node.type)) {
      const body = node.body as Node, tick = "if(++__b.n>__b.most)__o();";
      if (body.type === "BlockStatement") edits.push([body.start + 1, body.start + 1, tick]);
      else { edits.push([body.start, body.start, "{" + tick]); edits.push([body.end, body.end, "}"]); }
    }
    for (const key in node) {
      const value = node[key];
      if (Array.isArray(value)) value.forEach(walk); else if (value && typeof value === "object") walk(value);
    }
  };
  walk(tree);

  // From the end, so the places still to change stay where they are; at one place the later edit goes in first.
  let body = code;
  edits.map((edit, i) => [...edit, i] as const).sort((a, b) => b[0] - a[0] || b[3] - a[3]).forEach(([start, end, text]) => { body = body.slice(0, start) + text + body.slice(end); });
  return { body: `__export({${out.join(", ")}});${head}${body}`, imports };
}

/** Runs `entry` and what it imports, and gives what it exports. `own`: the modules that aren't files, by name. */
export function link(files: Record<string, string>, entry: string, own: Record<string, object>, console: object): Exports {
  const done = new Map<string, Exports>(), open: string[] = [];
  const run = (path: string, by = ""): Exports => {
    const known = done.get(path);
    if (known) return known;
    if (open.includes(path)) throw new Error(`${[...open.slice(open.indexOf(path)), path].join(" → ")}: these files import each other in a circle`);
    const code = Object.hasOwn(files, path) ? files[path] : undefined;
    if (code === undefined) throw new Error(`${by ? `${by}: ` : ""}there is no file ${path}`);
    if (path.endsWith(".json")) { const made = { default: JSON.parse(code) }; done.set(path, made); return made; }
    open.push(path);
    const exports: Exports = Object.create(null);
    const bring = (name: string) => Object.hasOwn(own, name) ? own[name] : run(resolve(name, path), path);
    const pick = (from: Exports, source: string, name: string) => { if (!(name in from)) throw new Error(`${path}: "${source}" has no export ${name}`); return from[name]; };
    const give = (made: Record<string, () => unknown>) => { for (const name in made) Object.defineProperty(exports, name, { get: made[name], enumerable: true }); };
    const all = (from: Exports) => { for (const name of Object.keys(from)) if (name !== "default" && !(name in exports)) Object.defineProperty(exports, name, { get: () => from[name], enumerable: true }); };
    const { body } = translate(path, code);
    new Make("__import", "__export", "__pick", "__all", "__b", "__o", "console", ...HIDDEN, `"use strict";${body}\n//# sourceURL=layout/${path}`)(bring, give, pick, all, budget, overrun, console);
    open.pop();
    done.set(path, exports);
    return exports;
  };
  return run(entry);
}
