import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { parse } from '../args.mjs';
import { startStatic } from '../static.mjs';
import { parseConfig } from '../subscription.mjs';
import { singleSiteConfig } from '../local.mjs';
import { decodeDocument } from '../document.mjs';
import { version } from '../cli.mjs';
import { servePort } from './common.mjs';
import { bold, dim, green, cyan, red, yellow, out, err } from '../log.mjs';

export const help = `yingxia serve [folder|tvbox.json|spider file] [options]

Serves your sources on the local network so Yingxia on your iPhone, iPad, Apple TV or Mac can use them while you
edit. Add the printed address as a subscription in Yingxia. The app sees it is a development server and then
  - reloads the subscription a moment after you save a file, and
  - sends its spider logs and errors here, so you can read what happened on the device.

Options:
  --port <n>        default 8686
  --host <address>  default 0.0.0.0 (every network); 127.0.0.1 keeps it on this computer
  --quiet           don't print each file the app downloads`;

export function lanAddresses() {
    return Object.values(os.networkInterfaces()).flat().filter(a => a && a.family === 'IPv4' && !a.internal).map(a => a.address);
}

export default async function serve(argv) {
    const { options, positional } = parse(argv, { boolean: ['quiet'], value: ['port', 'host', 'api', 'key', 'name', 'ext'], maxPositional: 1 });
    const port = servePort(options);
    const input = path.resolve(positional[0] ?? '.');
    if (!fs.existsSync(input)) throw new Error(`no such file or folder: ${positional[0]}`);
    const folder = fs.statSync(input).isDirectory() ? input : path.dirname(input);
    let entry = fs.statSync(input).isDirectory() ? 'tvbox.json' : path.basename(input);
    const virtual = {}, single = /\.(m?js|py|yxjs|yxpy|jar)$/i.test(entry);
    if (single) { const file = input; virtual['/tvbox.json'] = () => JSON.stringify(singleSiteConfig(file, options), null, 1); entry = 'tvbox.json'; }
    else if (!fs.existsSync(path.join(folder, entry))) throw new Error(`${path.join(folder, entry)} does not exist (yingxia init makes one)`);
    const token = crypto.randomBytes(8).toString('hex');
    let revision = 1, changed = Date.now();
    // The subscription carries "yingxiaDev", so the app knows it came from here (DeveloperServer.swift): it then reloads
    // when a file changes and sends its calls and spider logs back. A file that doesn't decode is served as it is, so
    // the app shows the same error it would show anywhere.
    const plain = virtual['/' + entry] ?? (() => fs.readFileSync(path.join(folder, entry)));
    virtual['/' + entry] = () => {
        const body = plain();
        try {
            const config = decodeDocument(Buffer.from(body));
            if (Array.isArray(config.sites)) return JSON.stringify({ yingxiaDev: { token, revision }, ...config }, null, 1);
        } catch { }
        return body;
    };
    const waiting = new Set();
    const hooks = {
        '/__yingxia/hello': (request, response) => json(response, { cli: version, revision, token, entry }),
        // Long poll: answers when a file changes (or after 25 s), so the app reloads without polling hard.
        '/__yingxia/changes': (request, response, url) => {
            const since = Number(url.searchParams.get('since') ?? 0);
            if (since < revision) return json(response, { revision });
            const waiter = { response, timer: setTimeout(() => { waiting.delete(waiter); json(response, { revision }); }, 25000) };
            waiting.add(waiter);
            request.on('close', () => { clearTimeout(waiter.timer); waiting.delete(waiter); });
        },
        // The app posts its spider logs and call results: one JSON object per line.
        '/__yingxia/log': async (request, response) => {
            if (request.method !== 'POST') { response.writeHead(405).end(); return; }
            if (request.headers['x-yingxia-token'] !== token) { response.writeHead(403).end(); return; }
            let body = '';
            for await (const chunk of request) body += chunk;
            for (const line of body.split('\n')) { if (line.trim()) printDeviceLine(line); }
            response.writeHead(204).end();
        },
    };
    const host = options.host ?? '0.0.0.0';
    const { server } = await startStatic(folder, { host, port, virtual, hooks, onRequest: (request, status, name) => {
        if (options.quiet || name.startsWith('/__yingxia')) return;
        const who = request.socket.remoteAddress?.replace(/^::ffff:/, '');
        const agent = /Yingxia|CFNetwork|Darwin/i.test(request.headers['user-agent'] ?? '') ? 'Yingxia' : (request.headers['user-agent'] ?? '').split(/[ /]/)[0];
        out(dim(`${time()} ${who} ${agent} GET ${name} → ${status}`));
    } });
    server.ref();
    const addresses = host === '0.0.0.0' ? lanAddresses() : [host];
    out(bold('Yingxia development server') + dim(` · cli ${version}`));
    out(`Serving ${cyan(folder)}`);
    for (const address of addresses) out(`  ${green('→')} http://${address}:${port}/${entry}`);
    if (!addresses.length) out(yellow('  no network address found: is this computer on Wi-Fi or Ethernet?'));
    out(dim('Add that address in Yingxia › Settings › Subscriptions. Phone and computer must be on the same network.'));
    // `plain`, not the file on disk: a single spider's subscription exists only here, whatever tvbox.json sits beside it.
    const sources = () => {
        try { return parseConfig(plain().toString()).sites?.length ?? 0; }
        catch (error) { out(yellow(`warning: ${entry}: ${error.message}`)); return null; }
    };
    const count = sources();
    if (count !== null) out(dim(`${count} source${count === 1 ? '' : 's'} in ${single ? path.basename(input) : entry}`));
    let pending;
    fs.watch(folder, { recursive: true }, (event, name) => {
        if (!name || /(^|[\\/])(\.|node_modules)/.test(name)) return;
        clearTimeout(pending);
        pending = setTimeout(() => {
            revision++; changed = Date.now();
            out(cyan(`${time()} changed: ${name} → revision ${revision}`));
            sources(); // says so when the save left a subscription the app can't read
            for (const waiter of waiting) { clearTimeout(waiter.timer); json(waiter.response, { revision }); }
            waiting.clear();
        }, 300);
    });
    await new Promise(() => { });
}

function json(response, value) {
    if (response.writableEnded) return;
    response.writeHead(200, { 'Content-Type': 'application/json' }).end(JSON.stringify(value));
}
const time = () => new Date().toTimeString().slice(0, 8);

// A device can log a line that is valid JSON but not an object (a bare `null`, a string, a number). Reading
// `entry.source` off such a value throws and aborts the whole log batch, losing the real lines after it. Treat
// anything but a plain object like unparseable text: print it as-is and keep going.
export function printDeviceLine(line) {
    let entry;
    try { entry = JSON.parse(line); } catch { out(dim(line)); return; }
    if (!entry || typeof entry !== 'object' || Array.isArray(entry)) { out(dim(line)); return; }
    const where = dim(`${time()} ${entry.device ?? 'device'}`);
    const source = entry.source ? cyan(entry.source) + ' ' : '';
    if (entry.kind === 'call') {
        const status = entry.ok ? green(`✓ ${entry.method}`) : red(`✗ ${entry.method}`);
        out(`${where} ${source}${status} ${dim(`${entry.ms ?? '?'} ms`)} ${entry.ok ? dim(entry.summary ?? '') : red(entry.error ?? '')}`);
    } else if (entry.kind === 'log') {
        for (const text of String(entry.text ?? '').split('\n')) if (text.trim()) out(`${where} ${source}${dim(text)}`);
    } else if (entry.kind === 'hello') out(`${where} ${green('connected')} ${dim(`${entry.app ?? ''} ${entry.os ?? ''}`)}`);
    else out(`${where} ${source}${line}`);
}
