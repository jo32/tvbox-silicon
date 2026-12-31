import { Mesh, MeshBasicMaterial, PlaneGeometry } from "three";

// Signs drawn by hand on a sheet of 24 by 24.
const line = (c, ...points) => { c.beginPath(); points.forEach(([x, y], i) => (i ? c.lineTo(x, y) : c.moveTo(x, y))); c.stroke(); };
const round = (c, x, y, r, full) => { c.beginPath(); c.arc(x, y, r, 0, Math.PI * 2); if (full) c.fill(); else c.stroke(); };
const heart = (c) => { c.beginPath(); c.moveTo(12, 20.2); c.bezierCurveTo(4, 14.6, 2.6, 11.2, 2.6, 8.6); c.bezierCurveTo(2.6, 5.6, 4.8, 3.8, 7.2, 3.8); c.bezierCurveTo(9.4, 3.8, 11, 5, 12, 6.8); c.bezierCurveTo(13, 5, 14.6, 3.8, 16.8, 3.8); c.bezierCurveTo(19.2, 3.8, 21.4, 5.6, 21.4, 8.6); c.bezierCurveTo(21.4, 11.2, 20, 14.6, 12, 20.2); c.closePath(); };
const signs = {
  heart: (c) => { heart(c); c.stroke(); },
  liked: (c) => { heart(c); c.fill(); },
  play: (c) => { c.beginPath(); c.moveTo(7, 4.2); c.lineTo(20, 12); c.lineTo(7, 19.8); c.closePath(); c.fill(); c.stroke(); },
  pause: (c) => { c.fillRect(6, 4.5, 4.2, 15); c.fillRect(13.8, 4.5, 4.2, 15); },
  book: (c) => { c.beginPath(); c.moveTo(12, 6); c.bezierCurveTo(9, 4, 5.5, 4, 2.8, 4.8); c.lineTo(2.8, 18.6); c.bezierCurveTo(5.5, 17.8, 9, 17.8, 12, 19.8); c.bezierCurveTo(15, 17.8, 18.5, 17.8, 21.2, 18.6); c.lineTo(21.2, 4.8); c.bezierCurveTo(18.5, 4, 15, 4, 12, 6); c.stroke(); line(c, [12, 6], [12, 19.4]); },
  list: (c) => { for (const y of [6, 12, 18]) { round(c, 4, y, 0.9, true); line(c, [8.5, y], [21, y]); } },
  save: (c) => { line(c, [12, 3.5], [12, 15]); line(c, [7, 10.4], [12, 15.4], [17, 10.4]); line(c, [4, 16.5], [4, 20.4], [20, 20.4], [20, 16.5]); },
  swap: (c) => { line(c, [3.5, 8], [20, 8]); line(c, [16, 4], [20, 8], [16, 12]); line(c, [20.5, 16], [4, 16]); line(c, [8, 12.4], [4, 16], [8, 20]); },
  add: (c) => { line(c, [12, 4], [12, 20]); line(c, [4, 12], [20, 12]); },
  added: (c) => line(c, [4, 12.6], [9.6, 18], [20.4, 6.4]),
  order: (c) => { line(c, [7, 4], [7, 20]); line(c, [3.4, 7.6], [7, 4], [10.6, 7.6]); line(c, [17, 20], [17, 4]); line(c, [13.4, 16.4], [17, 20], [20.6, 16.4]); },
  target: (c) => { round(c, 12, 12, 7.4); round(c, 12, 12, 2.4, true); for (const [x, y] of [[0, -1], [0, 1], [-1, 0], [1, 0]]) line(c, [12 + x * 7.4, 12 + y * 7.4], [12 + x * 10.4, 12 + y * 10.4]); },
  covers: (c) => { for (const [x, y] of [[4, 4], [13.4, 4], [4, 13.4], [13.4, 13.4]]) c.strokeRect(x, y, 6.6, 6.6); },
  spines: (c) => { for (const [x, y] of [[3.6, 4], [9, 6.4], [14.4, 4]]) c.strokeRect(x, y, 4.2, 20 - y); line(c, [21, 6], [21, 20]); },
  more: (c) => line(c, [9, 5], [16, 12], [9, 19]),
  refresh: (c) => { c.beginPath(); c.arc(12, 12, 8, -0.4, Math.PI * 1.55); c.stroke(); line(c, [20.6, 3.8], [19.6, 9], [14.4, 8.2]); },
  // The places of the music library.
  recentlyPlayed: (c) => { round(c, 12, 12, 8.6); line(c, [12, 7], [12, 12.4], [15.8, 14.4]); },
  likedCollections: (c) => { c.strokeRect(4, 8.6, 16, 11.8); line(c, [6, 5.6], [18, 5.6]); line(c, [8, 2.8], [16, 2.8]); },
  likedArtists: (c) => { round(c, 12, 8, 4.4); c.beginPath(); c.arc(12, 22, 8.4, Math.PI * 1.12, Math.PI * 1.88); c.stroke(); },
  playlists: (c) => { for (const y of [5, 10.4]) line(c, [3.4, y], [20.6, y]); line(c, [3.4, 15.8], [10, 15.8]); round(c, 14.6, 18.6, 2.4, true); line(c, [17, 18.6], [17, 12.4], [21, 13.6]); },
  podcasts: (c) => { round(c, 12, 11, 2.2, true); line(c, [12, 14], [12, 21]); for (const r of [5.4, 9]) { c.beginPath(); c.arc(12, 11, r, Math.PI * 0.8, Math.PI * 2.2); c.stroke(); } },
  radio: (c) => { c.strokeRect(3.4, 8.6, 17.2, 11.6); line(c, [6, 8.6], [17, 3.4]); round(c, 8.4, 14.4, 2.6); line(c, [14, 12.4], [17.8, 12.4]); line(c, [14, 16.4], [17.8, 16.4]); },
  audiobooks: (c) => { c.beginPath(); c.arc(12, 13, 8.2, Math.PI, 0); c.stroke(); c.fillRect(2.8, 13, 4.4, 7); c.fillRect(16.8, 13, 4.4, 7); },
  videos: (c) => { c.strokeRect(3, 5, 18, 14); c.beginPath(); c.moveTo(10, 8.8); c.lineTo(15.4, 12); c.lineTo(10, 15.2); c.closePath(); c.fill(); },
  cached: (c) => signs.save(c),
  local: (c) => { c.beginPath(); c.moveTo(3, 19.4); c.lineTo(3, 5); c.lineTo(9.4, 5); c.lineTo(11.6, 7.8); c.lineTo(21, 7.8); c.lineTo(21, 19.4); c.closePath(); c.stroke(); },
  server: (c) => { for (const y of [4, 13.4]) { c.strokeRect(3.4, y, 17.2, 6.6); round(c, 7, y + 3.3, 1, true); } },
  note: (c) => { round(c, 7, 18, 2.8, true); round(c, 17.6, 16, 2.8, true); line(c, [9.6, 18], [9.6, 5.6], [20.2, 3.6], [20.2, 16]); },
};
export function icon(page, name, size = 22, color = "#ffffff") {
  const canvas = page.canvas(size * 3, size * 3), c = canvas.getContext("2d");
  c.scale(size / 8, size / 8);
  c.strokeStyle = c.fillStyle = color; c.lineWidth = 1.9; c.lineCap = c.lineJoin = "round";
  (signs[name] ?? signs.note)(c);
  const shape = new Mesh(new PlaneGeometry(size, size), new MeshBasicMaterial({ map: page.texture(canvas), transparent: true, depthTest: false, depthWrite: false }));
  shape.userData.width = shape.userData.height = size;
  return shape;
}
