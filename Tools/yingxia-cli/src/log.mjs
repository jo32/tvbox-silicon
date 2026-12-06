const color = process.stdout.isTTY && !process.env.NO_COLOR;
const paint = code => text => color ? `\x1b[${code}m${text}\x1b[0m` : String(text);
export const bold = paint(1), dim = paint(2), red = paint(31), green = paint(32), yellow = paint(33), cyan = paint(36);
export const out = (...parts) => process.stdout.write(parts.join(' ') + '\n');
export const err = (...parts) => process.stderr.write(parts.join(' ') + '\n');
export function json(value) { out(JSON.stringify(value, null, 2)); }
