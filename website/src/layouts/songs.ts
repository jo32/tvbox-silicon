// What plays in a layout's preview: made-up songs without sound, with covers drawn here.
export type Song = { name: string; artist: string; album: string; duration: number; lines: string[] };

export const SONGS: Song[] = [
  { name: "Paper Moon", artist: "Silent Hours", album: "Night Window", duration: 214, lines: ["The street goes quiet, one light stays", "I fold the evening into shapes", "A paper moon above the stair", "It turns a little in the air", "Stay a while, the kettle sings", "We have time for smaller things"] },
  { name: "Low Sun", artist: "Coastline", album: "Long Summer", duration: 187, lines: ["Low sun on the water line", "Your hand keeps the beat with mine", "Salt on the windows, sand on the floor", "One more song, then one more", "Nobody here is in a hurry now", "We will find the way somehow"] },
  { name: "Glass Tide", artist: "Mira Vale", album: "Glass Tide", duration: 241, lines: ["Slow green light beneath the pier", "All the far-off things come near", "Glass tide, carry me along", "Round and round, the same old song", "Every wave forgets its name", "Every shore is not the same"] },
  { name: "Red Drift", artist: "The Night Line", album: "Signals", duration: 203, lines: ["Tail lights draw a thin red thread", "Over everything we said", "Drive until the map is done", "Drift into another one", "Radio between the towns", "Turn it up, the sky comes down"] },
  { name: "Slow Bloom", artist: "Hana & the Field", album: "Garden Tapes", duration: 226, lines: ["Nothing opens all at once", "Seeds were sleeping here for months", "Slow bloom, lean into the day", "Colour finds its own way", "Rain can take the time it needs", "Nobody can rush the leaves"] },
  { name: "Blue Hour", artist: "Quiet Engine", album: "After Work", duration: 198, lines: ["Blue hour over every roof", "All the windows tell the truth", "Somebody is cooking rice", "Somebody is rolling dice", "Hold the door, the lift is slow", "Home is only one more floor"] },
];

const LOOKS: ((c: CanvasRenderingContext2D) => void)[] = [
  (c) => { ground(c, "#16204a", "#3b3a78"); disc(c, 390, 250, 128, "#f6e7c4"); disc(c, 340, 226, 112, "#222a5c"); stars(c); hill(c, "#0d1433", 470, 40); },
  (c) => { ground(c, "#f6b26b", "#d9543a"); disc(c, 300, 300, 150, "#fff0cf"); c.fillStyle = "#a8322e"; for (let i = 0; i < 9; i++) c.fillRect(0, 330 + i * 32, 600, 6 + i * 2.600); },
  (c) => { ground(c, "#0c3b3a", "#7fd1b9"); c.lineWidth = 16; for (let i = 0; i < 11; i++) { c.strokeStyle = `rgba(233,255,247,${0.12 + i * 0.05})`; c.beginPath(); for (let x = -20; x <= 620; x += 10) c.lineTo(x, 90 + i * 46 + Math.sin(x / 70 + i * 0.7) * 24); c.stroke(); } },
  (c) => { ground(c, "#14060d", "#4a0f24"); c.lineCap = "round"; for (let i = 0; i < 26; i++) { c.strokeStyle = i % 4 ? `rgba(255,70,60,${0.25 + (i % 5) * 0.14})` : "#ffd9a0"; c.lineWidth = 3 + (i % 4) * 2; c.beginPath(); c.moveTo(-20, 560 - i * 9); c.bezierCurveTo(220, 470 - i * 15, 320, 330 - i * 4, 640, 60 + i * 15); c.stroke(); } },
  (c) => { ground(c, "#f3e9dc", "#e6c9c4"); for (const [x, y, size, ink] of [[300, 290, 1.500, "#d8577a"], [130, 450, 0.8, "#eb9c5c"], [475, 455, 0.9, "#7a63b8"], [470, 130, 0.6, "#5b9c7a"]] as const) for (let i = 0; i < 8; i++) { c.save(); c.translate(x, y); c.rotate((i * Math.PI) / 4); c.scale(size, size); c.globalAlpha = 0.72; c.fillStyle = ink; c.beginPath(); c.ellipse(0, -62, 30, 62, 0, 0, 7); c.fill(); c.restore(); } },
  (c) => { ground(c, "#243b6b", "#8fb4e8"); c.fillStyle = "#101c3a"; for (const [x, y, w] of [[30, 290, 120], [165, 210, 105], [285, 330, 130], [430, 180, 135]]) { c.fillRect(x, y, w, 600); } c.fillStyle = "#ffd98a"; for (let i = 0; i < 46; i++) { const x = 48 + (i * 67) % 500, y = 330 + (i * 97) % 240; c.fillRect(x, y, 13, 18); } },
];
function ground(c: CanvasRenderingContext2D, top: string, foot: string) { const made = c.createLinearGradient(0, 0, 120, 600); made.addColorStop(0, top); made.addColorStop(1, foot); c.fillStyle = made; c.fillRect(0, 0, 600, 600); }
function disc(c: CanvasRenderingContext2D, x: number, y: number, r: number, ink: string) { c.fillStyle = ink; c.beginPath(); c.arc(x, y, r, 0, 7); c.fill(); }
function stars(c: CanvasRenderingContext2D) { for (let i = 0; i < 46; i++) disc(c, (i * 137) % 600, (i * 89) % 400, 1 + (i % 3), "rgba(255,255,255,.75)"); }
function hill(c: CanvasRenderingContext2D, ink: string, y: number, high: number) { c.fillStyle = ink; c.beginPath(); c.moveTo(0, 600); for (let x = 0; x <= 600; x += 10) c.lineTo(x, y + Math.sin(x / 90) * high); c.lineTo(600, 600); c.fill(); }

const made = new Map<number, string>();
/** A song's cover as a data: address; the frame has no other way to make one. */
export function cover(index: number): string {
  let url = made.get(index);
  if (!url) {
    const canvas = document.createElement("canvas"), c = canvas.getContext("2d")!;
    canvas.width = canvas.height = 600;
    LOOKS[index % LOOKS.length](c);
    made.set(index, url = canvas.toDataURL("image/jpeg", 0.9));
  }
  return url;
}
