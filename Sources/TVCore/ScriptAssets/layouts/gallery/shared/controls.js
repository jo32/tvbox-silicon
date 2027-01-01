import { Color, Group } from "three";
import { box, put } from "./draw.js";
import { icon } from "./icons.js";

// Buttons: their middle at 0, so that they press in around it.
export const readable = (color) => { const c = new Color(color); return 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b > 0.36 ? "#15161a" : "#ffffff"; };
// A long one: a sign, a word and, under it, a second line.
export function pill(page, words, action, { sign, sub = "", width = 0, height = 50, color = "#ffffff", ink = readable(color), size = 16 } = {}) {
  const whole = new Group(), inner = new Group(), room = width ? width - (sign ? 74 : 36) : 0, face = page.text(words, { size, weight: 700, color: ink, width: room && page.text(words, { size, weight: 700 }).userData.width > room ? room : 0 }), under = sub ? page.text(sub, { size: 12, weight: 500, color: ink, width: Math.min(room || 220, page.text(sub, { size: 12, weight: 500 }).userData.width + 1) }) : null;
  const words_ = Math.max(face.userData.width, under?.userData.width ?? 0), wide = width || words_ + (sign ? 62 : 36), lead = (wide - words_ - (sign ? 30 : 0)) / 2;
  inner.position.set(-wide / 2, height / 2, 0);
  put(inner, box(page, wide, height, { radius: height / 2, color, gloss: 0.9 }), 0, 0, 1).material.uniforms.sheen.value = 0.5;
  if (sign) put(inner, icon(page, sign, 20, ink), lead, height / 2 - 10, 2);
  const left = lead + (sign ? 30 : 0), block = face.userData.height + (under ? under.userData.height - 1 : 0);
  put(inner, face, left, (height - block) / 2, 2);
  if (under) { under.material.opacity = 0.75; put(inner, under, left, (height - block) / 2 + face.userData.height - 1, 2); }
  whole.add(inner);
  whole.userData.width = wide; whole.userData.height = height;
  page.onTap(whole, () => { page.haptic(); action(); }, { label: [words, sub].filter(Boolean).join(", ") });
  return whole;
}
// A round one with a sign.
export function disc(page, sign, label, action, { size = 50, color = "#ffffff22", ink = "#ffffff", scale = 0.44 } = {}) {
  const whole = new Group(), clear = color.length === 9 ? parseInt(color.slice(7), 16) / 255 : 1;
  whole.userData.plate = put(whole, box(page, size, size, { radius: size / 2, color: color.slice(0, 7), clear, gloss: 0.9 }), -size / 2, -size / 2, 1);
  put(whole, icon(page, sign, size * scale, ink), -size * scale / 2, -size * scale / 2, 2);
  whole.userData.width = whole.userData.height = size;
  page.onTap(whole, () => { page.haptic(); action(); }, { label });
  return whole;
}
// Puts one with its top left corner there.
export const place = (parent, button, left, top, z = 1) => { button.position.set(left + button.userData.width / 2, -top - button.userData.height / 2, z); parent.add(button); return button; };
