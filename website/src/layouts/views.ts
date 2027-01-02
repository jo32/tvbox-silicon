// The views of a layout's page (ScriptAssets/player/prelude.js makes the tree) as HTML, for the preview in a browser. The app draws them
// with SwiftUI (App/LayoutPages.swift, LayoutNodeView), so this follows its rules: a view is as large as what is in it, unless something
// in it takes all the room there is, across or down.
import { icon } from "./icons";

type Fields = Record<string, any>;
export type Node = { k: string; o: Fields; m: [string, any][]; c: Node[] };
/** `w`, `h`: it takes all the room it gets that way. `fit`: but no more down than it is wide. */
export type Made = { el: HTMLElement; w: boolean; h: boolean; solid?: boolean; fit?: boolean };
export type Draw = { part: (name: string, options: Fields) => Made | null; call: (handler: number, value?: unknown) => void; picture: (address: string) => string };

export function make(tag = "div", css = "", text?: string): HTMLElement {
  const el = document.createElement(tag);
  el.style.cssText = css;
  if (text !== undefined) el.textContent = text;
  return el;
}
const clamp = (value: number, low: number, high: number) => Math.min(high, Math.max(low, value));
const size = (value: unknown, least = 0): number | null => typeof value === "number" ? clamp(value, least, 5000) : null;
const color = (name: unknown, other = ""): string => {
  if (typeof name !== "string") return other;
  if (name === "primary" || name === "accent") return "#fff";
  if (name === "secondary") return "#ffffff99";
  return /^#[\da-f]{3,8}$/i.test(name) ? name : other;
};
const across = (align: unknown) => { const name = String(align ?? "").toLowerCase(); return name.endsWith("leading") ? "start" : name.endsWith("trailing") ? "end" : "center"; };
const down = (align: unknown) => { const name = String(align ?? "").toLowerCase(); return name.startsWith("top") ? "start" : name.startsWith("bottom") ? "end" : "center"; };
const SIDES: Record<string, string> = { top: "to top", leading: "to left", trailing: "to right", topleading: "to top left", toptrailing: "to top right", bottomleading: "to bottom left", bottomtrailing: "to bottom right" };
export function paint(fill: any, other = "#fff"): string {
  const colors = fill?.gradient?.map((one: unknown) => color(one)).filter(Boolean) as string[] | undefined;
  if (!colors?.length) return color(fill, other);
  const list = colors.length > 1 ? colors.join(",") : `${colors[0]},${colors[0]}`;
  return fill.radial ? `radial-gradient(closest-side,${list})` : `linear-gradient(${SIDES[String(fill.to ?? "").toLowerCase()] ?? "to bottom"},${list})`;
}
const WEIGHTS: Record<string, number> = { ultralight: 200, thin: 200, light: 300, regular: 400, medium: 500, semibold: 600, bold: 700, heavy: 800, black: 900 };
const FACES: Record<string, string> = { serif: "ui-serif,Georgia,serif", rounded: "ui-rounded,system-ui,sans-serif", monospaced: "ui-monospace,Menlo,monospace" };

/** A box with one thing in it, at `align`. */
function box(inner: Made, css = "", align?: unknown): HTMLElement {
  const el = make("div", `display:grid;grid-template:minmax(0,1fr)/minmax(0,1fr);min-width:0;min-height:0;${css}`);
  seat(inner, align);
  el.append(inner.el);
  return el;
}
function seat(inner: Made, align?: unknown) {
  inner.el.style.gridArea = "1/1";
  inner.el.style.justifySelf = inner.w ? "stretch" : across(align);
  inner.el.style.alignSelf = inner.h ? "stretch" : down(align);
  if (!inner.solid) inner.el.style.maxWidth ||= "100%";
}
/** Under or over another view, as large as that one is, and without a say in its size. */
function layer(el: HTMLElement, one: Made, under: boolean) {
  const cover = box(one, "position:absolute;inset:0;pointer-events:none");
  if (under) { el.style.isolation = "isolate"; cover.style.zIndex = "-1"; } else cover.style.pointerEvents = "";
  el.style.position = "relative";
  el.append(cover);
}

/** `root`: its backgrounds are the page's, drawn by the page itself. */
export function view(node: Node, draw: Draw, root = false): Made | null {
  let made = bare(node, draw);
  if (!made) return null;
  for (const [name, value] of node.m) made = changed(made, name, value, draw, root);
  return made;
}

function changed(one: Made, name: string, value: any, draw: Draw, root: boolean): Made {
  const wrap = (css = "", w = one.w, h = one.h): Made => ({ el: box(one, css), w, h, solid: one.solid, fit: one.fit });
  switch (name) {
    case "padding": return wrap(`padding:${[value.top, value.right, value.bottom, value.left].map((side) => `${size(side) ?? 0}px`).join(" ")};box-sizing:border-box`);
    case "frame": {
      const fill = (side: any) => !!side?.fill, width = value.width?.percent !== undefined ? innerWidth * clamp(value.width.percent, 0, 1) : size(value.width), height = size(value.height);
      const el = box(one, "box-sizing:border-box", value.align), w = width === null && (fill(value.width) || fill(value.maxWidth) || one.w), h = height === null && (fill(value.height) || fill(value.maxHeight) || one.h);
      if (width !== null) { el.style.width = `${width}px`; one.el.style.maxWidth = "none"; }
      if (height !== null) el.style.height = `${height}px`;
      for (const [side, css] of [["minWidth", "min-width"], ["maxWidth", "max-width"], ["minHeight", "min-height"], ["maxHeight", "max-height"]] as const) { const at = size(value[side]); if (at !== null) el.style.setProperty(css, `${at}px`); }
      return { el, w, h, solid: width !== null };
    }
    case "scale": return wrap(`transform:scale(${clamp(Number(value) || 1, 0.1, 10)})`);
    case "offset": return wrap(`transform:translate(${size(value.x, -5000) ?? 0}px,${size(value.y, -5000) ?? 0}px)`);
    case "opacity": return wrap(`opacity:${clamp(Number(value), 0, 1)}`);
    case "rotation": return wrap(`transform:rotate(${Number(value) || 0}deg)`);
    case "blur": return wrap(`filter:blur(${Math.min(80, size(value) ?? 0)}px)`);
    case "clip": return wrap(`overflow:hidden;border-radius:${size(value) ?? 0}px`);
    case "ratio": return wrap(`aspect-ratio:${clamp(Number(value) || 1, 0.05, 20)}`, true, false);
    case "shadow": { const radius = Math.min(80, size(value.radius) ?? 0); return wrap(`filter:drop-shadow(0 ${Math.min(40, radius / 2)}px ${radius}px ${color(value.color, "#0000004d")})`); }
    case "glass": {
      const tint = color(value?.tint), made = wrap(`border-radius:${size(value?.radius) ?? 1000}px;background:${tint || (value?.style === "clear" ? "#ffffff0f" : "#ffffff1f")}`);
      made.el.className = "glass";
      return made;
    }
    case "background": case "overlay": {
      if (root && name === "background") return one;
      const other = value?.view && view(value.view, draw);
      if (!other) return one;
      const made = wrap();
      layer(made.el, other, name === "background");
      return made;
    }
    case "tap": { const made = wrap("cursor:pointer"); made.el.setAttribute("role", "button"); made.el.tabIndex = 0; press(made.el, () => draw.call(value)); return made; }
    default: return one;
  }
}
/** A tap by hand or by key; the innermost thing takes it. */
export function press(el: HTMLElement, action: () => void) {
  el.addEventListener("click", (event) => { event.stopPropagation(); action(); });
  el.addEventListener("keydown", (event) => { if (event.target === el && el.tagName !== "BUTTON" && (event.key === "Enter" || event.key === " ")) { event.preventDefault(); action(); } });
}

function stack(list: Made[], row: boolean, gap: number, align: unknown): Made {
  const el = make("div", `display:flex;justify-content:center;flex-direction:${row ? "row" : "column"};gap:${gap}px;min-width:0;min-height:0`), at = row ? down(align) : across(align);
  for (const one of list) {
    const long = row ? one.w : one.h, wide = row ? one.h : one.w, { style } = one.el;
    style.flex = one.fit && !row ? "0 1 auto" : long ? "1 1 0" : one.solid || !row ? "0 0 auto" : "0 1 auto";
    style.alignSelf = wide ? "stretch" : at;
    // With a greatest width it stands at its side of the room, not across all of it.
    if (wide && !row && style.maxWidth) { style.alignSelf = at; style.width = "100%"; }
    if (!row && !one.solid) style.maxWidth ||= "100%";
    el.append(one.el);
  }
  return { el, w: list.some((one) => one.w), h: list.some((one) => one.h) };
}

function bare(node: Node, draw: Draw): Made | null {
  const o = node.o, gap = size(o.spacing) ?? 8;
  const inside = () => node.c.flatMap((one) => view(one, draw) ?? []);
  switch (node.k) {
    case "v": case "h": {
      const row = node.k === "h";
      return stack(node.c.flatMap((one): Made[] => {
        // A spacer only takes room along its stack.
        if (one.k === "spacer" && !one.m.length) return [{ el: make(), w: row, h: !row }];
        const made = view(one, draw);
        return made ? [made] : [];
      }), row, gap, o.align);
    }
    case "z": {
      const el = make("div", "display:grid;grid-template:minmax(0,1fr)/minmax(0,1fr);min-width:0;min-height:0"), list = inside();
      for (const one of list) { seat(one, o.align); el.append(one.el); }
      return { el, w: list.some((one) => one.w), h: list.some((one) => one.h) };
    }
    case "fits": {
      const list = inside(), el = make("div", "display:grid;min-width:0");
      list.forEach((one, i) => { seat(one, "leading"); one.el.hidden = i > 0; el.append(one.el); });
      requestAnimationFrame(() => { for (let i = 0; i < list.length - 1 && list[i].el.scrollWidth > el.clientWidth + 1; i++) { list[i].el.hidden = true; list[i + 1].el.hidden = false; } });
      return list.length ? { el, w: true, h: list.some((one) => one.h) } : null;
    }
    case "rail": case "pages": {
      const inset = size(o.inset) ?? 20, el = make("div", `display:flex;gap:${gap}px;align-items:${down(o.align)};overflow-x:auto;padding:0 ${inset}px;scroll-padding:0 ${inset}px;box-sizing:border-box;${node.k === "pages" ? "scroll-snap-type:x mandatory" : ""}`);
      for (const one of inside()) { one.el.style.flex = node.k === "pages" ? "0 0 100%" : "0 0 auto"; one.el.style.scrollSnapAlign = "start"; el.append(one.el); }
      return { el, w: true, h: false };
    }
    case "grid": {
      const el = make("div", `display:grid;gap:${size(o.rows) ?? gap}px ${gap}px;grid-template-columns:${o.min !== undefined ? `repeat(auto-fill,minmax(${Math.max(40, size(o.min) ?? 110)}px,1fr))` : `repeat(${clamp(Math.round(o.columns ?? 3), 1, 12)},minmax(0,1fr))`}`);
      for (const one of inside()) { one.el.style.justifySelf = one.w ? "stretch" : across(o.align); one.el.style.alignSelf = down(o.align); el.append(one.el); }
      return { el, w: true, h: false };
    }
    case "spacer": return { el: make(), w: true, h: true };
    case "text": {
      const { font = {} } = o, lines = Number(o.lines) || 0;
      const el = make("div", `font-size:${clamp(size(font.size) ?? 15, 6, 200)}px;font-weight:${WEIGHTS[String(font.weight).toLowerCase()] ?? 400};line-height:1.2;color:${color(o.color, "#fff")};text-align:${o.align === "center" ? "center" : "start"};white-space:pre-line;overflow-wrap:anywhere`, String(o.text ?? ""));
      if (FACES[font.design]) el.style.fontFamily = FACES[font.design];
      if (lines === 1) el.style.cssText += ";white-space:nowrap;overflow:hidden;text-overflow:ellipsis";
      else if (lines) el.style.cssText += `;display:-webkit-box;-webkit-box-orient:vertical;-webkit-line-clamp:${lines};overflow:hidden`;
      return { el, w: false, h: false };
    }
    case "icon": { const el = icon(String(o.name), clamp(size(o.size) ?? 17, 6, 200)); el.style.color = color(o.color, "#fff"); return { el, w: false, h: false, solid: true }; }
    case "shape": {
      const round = o.circle || o.capsule ? 5000 : size(o.radius) ?? 0;
      const el = make("div", `box-sizing:border-box;border-radius:${round}px;background:${paint(o.fill, o.stroke ? "transparent" : "#fff")};${o.stroke ? `border:${size(o.stroke.width) ?? 1}px solid ${color(o.stroke.color, "#fff")};` : ""}`);
      if (!o.circle) return { el, w: true, h: true };
      return square(el, null);
    }
    case "cover": {
      const url = draw.picture(String(o.address ?? "")), el = make("div", `width:100%;aspect-ratio:${clamp(size(o.ratio) ?? 1, 0.1, 10)};border-radius:${size(o.radius) ?? 0}px;overflow:hidden;background:#ffffff1a`);
      if (url) { const art = make("img", `width:100%;height:100%;object-fit:cover;display:block;${o.blur ? `filter:blur(${Math.min(80, size(o.blur) ?? 0)}px);transform:scale(1.15)` : ""}`) as HTMLImageElement; art.src = url; art.alt = ""; art.draggable = false; el.append(art); }
      return { el, w: true, h: false };
    }
    case "progress": {
      const part = clamp(Number(o.value) || 0, 0, 1), width = clamp(size(o.width) ?? 4, 1, 60), ink = color(o.color, "#fff"), track = color(o.track, "#ffffff26");
      if (o.ring) return square(make("div", `border-radius:50%;background:conic-gradient(${ink} ${part}turn,${track} 0);mask:radial-gradient(farthest-side,#0000 calc(100% - ${width}px),#000 calc(100% - ${width - 0.5}px))`), null);
      const el = make("div", `height:${width}px;border-radius:${width}px;background:${track};overflow:hidden`);
      el.append(make("div", `height:100%;width:${part * 100}%;border-radius:inherit;background:${ink}`));
      return { el, w: true, h: false };
    }
    case "button": {
      const [face] = inside();
      if (!face) return null;
      const el = make("button", "display:grid;min-width:0");
      if (o.label) el.setAttribute("aria-label", o.label);
      seat(face); el.append(face.el); press(el, () => draw.call(o.action));
      return { el, w: face.w, h: face.h, solid: face.solid };
    }
    case "toggle": {
      const el = make("label", "display:flex;align-items:center;gap:12px;cursor:pointer"), input = make("input") as HTMLInputElement;
      input.type = "checkbox"; input.checked = !!o.on; input.onchange = () => draw.call(o.action, input.checked);
      el.append(make("span", "flex:1;font-size:17px", String(o.label)), input);
      return { el, w: true, h: false };
    }
    case "slider": {
      const el = make("input", "width:100%;accent-color:#fff") as HTMLInputElement;
      el.type = "range"; el.min = String(o.from); el.max = String(o.to); el.step = "any"; el.value = String(o.value); el.setAttribute("aria-label", String(o.label)); el.onchange = () => draw.call(o.action, Number(el.value));
      return { el, w: true, h: false };
    }
    case "field": {
      const el = make("input", "width:100%;box-sizing:border-box;padding:10px 12px;border:0;border-radius:12px;background:#ffffff1f;color:#fff;font:inherit;font-size:16px") as HTMLInputElement;
      el.value = String(o.text); el.placeholder = String(o.prompt); el.onchange = () => draw.call(o.action, el.value);
      return { el, w: true, h: false };
    }
    case "choices": {
      const [face] = inside();
      if (!face) return null;
      const el = make("div", "position:relative;display:grid;cursor:pointer"), list = make("select", "position:absolute;inset:0;opacity:0;width:100%;cursor:pointer;font-size:16px") as HTMLSelectElement;
      list.setAttribute("aria-label", String(o.label || "Menu"));
      for (const one of o.items ?? []) { const option = make("option", "", one.name) as HTMLOptionElement; option.selected = !!one.on; list.append(option); }
      if (!(o.items ?? []).some((one: Fields) => one.on)) list.selectedIndex = -1;
      list.onchange = () => { const one = o.items[list.selectedIndex]; if (one) draw.call(one.action); };
      seat(face); el.append(face.el, list);
      return { el, w: face.w, h: face.h, solid: face.solid };
    }
    case "part": return draw.part(String(o.name), o);
    default: return null;
  }
}

/** As large a square as the room holds, or `side` points. */
export function square(el: HTMLElement, side: number | null): Made {
  if (side !== null) { el.style.width = el.style.height = `${side}px`; return { el, w: false, h: false, solid: true }; }
  const room = make("div", "container-type:size;width:100%;aspect-ratio:1;display:grid;place-items:center;min-width:0;min-height:0");
  el.style.width = el.style.height = "min(100cqw,100cqh)";
  room.append(el);
  return { el: room, w: true, h: true, fit: true };
}
