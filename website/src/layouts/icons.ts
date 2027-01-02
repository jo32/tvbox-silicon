// Symbols for the layout preview: the site's traced ones (sf-icons.ts), and the music player's drawn here on a 24 by 24 grid.
import { SF } from "../sf-icons";

const FILLED: Record<string, string> = {
  "play.fill": "M6 4.2c0-1 1.1-1.7 2-1.2l13 7.7c.9.5.9 1.9 0 2.4L8 20.8c-.9.5-2-.1-2-1.2z",
  "pause.fill": "M6.6 3h2.6c.9 0 1.5.6 1.5 1.5v15c0 .9-.6 1.5-1.5 1.5H6.6c-.9 0-1.5-.6-1.5-1.5v-15C5.1 3.6 5.700 3 6.600 3zM14.800 3h2.600c.9 0 1.500.6 1.500 1.500v15c0 .9-.6 1.500-1.500 1.500h-2.600c-.9 0-1.500-.6-1.500-1.500v-15c0-.9.6-1.500 1.500-1.500z",
  "backward.fill": "M11.500 6.400v11.200c0 .9-1 1.400-1.700.9L1.400 12.900c-.7-.4-.7-1.400 0-1.800l8.400-5.600c.7-.5 1.700 0 1.700.9zM22.800 6.400v11.200c0 .9-1 1.400-1.700.9l-8.400-5.600c-.7-.4-.7-1.400 0-1.800l8.400-5.600c.7-.5 1.700 0 1.700.9z",
  "forward.fill": "M12.500 6.400v11.200c0 .9 1 1.400 1.700.9l8.400-5.600c.7-.4.7-1.400 0-1.800l-8.400-5.600c-.7-.5-1.700 0-1.700.9zM1.200 6.400v11.200c0 .9 1 1.400 1.700.9l8.400-5.600c.7-.4.7-1.400 0-1.800L2.900 5.500c-.7-.5-1.700 0-1.700.9z",
};
const LINED: Record<string, string> = {
  shuffle: "M2 7h3.500c2 0 3.300 1 4.300 2.600l3.400 4.800c1 1.600 2.300 2.600 4.300 2.600H21M2 17h3.500c2 0 3.300-1 4.300-2.600M13.200 9.600C14.200 8 15.500 7 17.500 7H21M18.500 4.300 21.300 7l-2.800 2.700M18.500 14.300l2.800 2.700-2.800 2.700",
  repeat: "M3.500 11.500V10c0-2.200 1.500-3.500 3.500-3.500h13M17.300 3.700 20.200 6.500l-2.900 2.800M20.500 12.500V14c0 2.200-1.500 3.500-3.500 3.500H4M6.700 20.300 3.800 17.500l2.900-2.800",
  "quote.bubble": "M5 3.800h14c1.700 0 2.800 1.100 2.800 2.800v8c0 1.700-1.100 2.800-2.800 2.800h-7l-4 3.500v-3.500H5c-1.700 0-2.800-1.100-2.800-2.800v-8c0-1.700 1.100-2.800 2.800-2.800zM8 11.800V10c0-1 .6-1.700 1.700-1.900M8 10.800h1.800v1.800H8zM13.700 11.800V10c0-1 .6-1.700 1.700-1.900M13.700 10.800h1.800v1.800h-1.800z",
  airplayaudio: "M5.600 18.600a9.300 9.300 0 1 1 12.800 0M8 15.700a5.600 5.600 0 1 1 8 0M12 15.300l4.300 5.200H7.700z",
};

export function icon(name: string, size: number): HTMLElement {
  const el = document.createElement("span"), known = SF[name];
  el.style.cssText = "display:inline-flex;align-items:center;justify-content:center;flex:none;line-height:0";
  const svg = (w: number, h: number, wide: number, inner: string) => `<svg viewBox="0 0 ${w} ${h}" width="${wide}" height="${(wide * h) / w}" aria-hidden="true">${inner}</svg>`;
  // All of it is this file's own text; a name that isn't known gives an empty circle.
  if (FILLED[name]) el.innerHTML = svg(24, 24, size * 1.15, `<path fill="currentColor" d="${FILLED[name]}"/>`);
  else if (LINED[name]) el.innerHTML = svg(24, 24, size * 1.25, `<path fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round" d="${LINED[name]}"/>`);
  else if (known) el.innerHTML = svg(known[0], known[1], (size * known[0]) / 800, `<path fill="currentColor" transform="${known[2]}" d="${known[3]}"/>`);
  else el.innerHTML = svg(24, 24, size, `<circle cx="12" cy="12" r="9" fill="none" stroke="currentColor" stroke-width="2"/>`);
  return el;
}
