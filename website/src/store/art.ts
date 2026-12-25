// A stand-in for the shirt's art until the real one is here: front and back, 3 wide by 4 tall, clear where the shirt shows.
export function standIn(back: boolean) {
  const canvas = document.createElement("canvas"), c = canvas.getContext("2d")!, w = (canvas.width = 900), h = (canvas.height = 1200);
  const ink = "#17130f", red = "#ff4a1c";
  c.textAlign = "center"; c.textBaseline = "middle";
  if (!back) {
    c.fillStyle = red; c.beginPath(); c.arc(w / 2, 400, 190, 0, 7); c.fill();
    c.fillStyle = "#fff"; c.beginPath(); c.moveTo(w / 2 - 58, 292); c.lineTo(w / 2 + 122, 400); c.lineTo(w / 2 - 58, 508); c.closePath(); c.fill();
    c.fillStyle = ink; c.font = '800 96px "SF Pro Display", "Helvetica Neue", Helvetica, Arial, sans-serif'; c.fillText("YINGXIA", w / 2, 690);
    return canvas;
  }
  c.fillStyle = ink; c.font = '900 430px "PingFang SC", "Hiragino Sans GB", "Heiti SC", sans-serif'; c.fillText("\u6620\u5323", w / 2, 300, w);
  c.strokeStyle = red; c.lineWidth = 9;
  for (let i = 0; i < 19; i++) { c.beginPath(); c.moveTo(w / 2, 560); c.lineTo(20 + (i / 18) * (w - 40), 1010); c.stroke(); }
  c.fillStyle = red; c.beginPath(); c.arc(w / 2, 560, 30, 0, 7); c.fill();
  c.fillStyle = ink; c.font = '800 82px "SF Pro Display", "Helvetica Neue", Helvetica, Arial, sans-serif'; c.fillText("PRESS PLAY", w / 2, 1110, w);
  return canvas;
}
