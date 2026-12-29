// A phone can visit one worker's /website while its Apple TV sheet is open. The worker itself stays on loopback.
import http from 'node:http';
import { networkInterfaces } from 'node:os';
import { isIPv4 } from 'node:net';
import { randomBytes } from 'node:crypto';

export function privateAddress(ip) {
    return isIPv4(ip) && /^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)/.test(ip);
}

const lifetimeSeconds = 10 * 60;
const secret = () => randomBytes(24).toString('hex');
let active;

export function closePanel(id) {
    if (active?.id === id) active?.stop();
}

export async function openPanel({ openPanel: id, page, host, profile }, running) {
    const target = new URL(page);
    const local = Object.values(networkInterfaces()).flat().find(i => i.address === host);
    const instance = [...running].find(w => w.profile === profile && w.port === Number(target.port));
    if (!instance || !local || !privateAddress(host) || !/^http:\/\/(127\.0\.0\.1|localhost):\d+\/website\/?$/.test(page))
        throw new Error('Invalid config center');
    const mask = local.netmask.split('.');
    const network = ip => ip.split('.').map((octet, i) => octet & mask[i]).join('.');
    const subnet = network(host);
    active?.stop();
    const port = instance.port;
    const ticket = secret(), cookie = 'yx_' + secret() + '=' + secret();
    let peer, authority, stopped = false;
    const cookies = new Map();
    const server = http.createServer((req, res) => {
        const finish = status => { res.writeHead(status); res.end(); };
        res.setHeader('Cache-Control', 'no-store');
        res.setHeader('Referrer-Policy', 'no-referrer');
        res.setHeader('X-Frame-Options', 'DENY');
        const ip = req.socket.remoteAddress;
        const origin = 'http://' + authority;
        if (stopped || !running.has(instance) || instance.port !== port || !privateAddress(ip) || network(ip) !== subnet ||
            req.headers.host !== authority || (req.headers.origin && req.headers.origin !== origin) ||
            ['cross-site', 'same-site'].includes(req.headers['sec-fetch-site'])) return finish(403);

        // A scanner preview never consumes the ticket. Its fragment stays out of HTTP paths and referrers.
        if (req.url === '/' && req.method === 'GET') {
            res.setHeader('Content-Type', 'text/html; charset=utf-8');
            return res.end(`<!doctype html><meta name="viewport" content="width=device-width"><body><script>
                const key = location.hash.slice(1);
                history.replaceState(null, '', '/');
                fetch('/pair', {method:'POST', headers:{'X-Pair':key}}).then(r => {
                    if (r.ok) location.replace('/website'); else document.body.textContent = '403';
                });
            </script></body>`);
        }
        if (!peer && req.url === '/pair' && req.method === 'POST' && req.headers['x-pair'] === ticket) {
            peer = ip;
            // The site picker reads the complete list (including disabled sites) outside /website.
            res.setHeader('Set-Cookie', ['/website', '/full-config'].map(path =>
                cookie + '; HttpOnly; SameSite=Strict; Path=' + path + '; Max-Age=' + lifetimeSeconds));
            return finish(204);
        }
        if (ip !== peer || !req.headers.cookie?.split(/;\s*/).includes(cookie)) return finish(403);
        const path = req.url.split('?')[0];
        const siteList = req.method === 'GET' && path === '/full-config';
        const panelPath = /^\/website(?:\/[\w.-]*)*$/.test(path) && !/\/\.{1,2}(\/|$)/.test(path);
        if (!siteList && !panelPath) return finish(404);
        if (!['GET', 'POST', 'PUT', 'DELETE', 'PATCH'].includes(req.method)) return finish(405);
        if (req.method !== 'GET' && req.headers.origin !== origin) return finish(403);
        if (req.headers['transfer-encoding'] || Number(req.headers['content-length']) > 5 * 1024 * 1024) return finish(413);

        // Never pass the browser's cookies, drive credentials, forwarding headers or control token to Node.
        // Keep the panel's own login cookies here for this paired browser only.
        const headers = {};
        for (const name of ['content-type', 'content-length', 'accept', 'x-catpaw-panel'])
            if (req.headers[name]) headers[name] = req.headers[name];
        if (cookies.size) headers.cookie = [...cookies.values()].join('; ');
        const upstream = http.request({ host: '127.0.0.1', port, method: req.method, path: req.url, headers, agent: false }, answer => {
            for (const value of answer.headers['set-cookie'] || []) {
                const pair = value.split(';')[0];
                cookies.set(pair.split('=')[0], pair);
            }
            for (const name of ['content-type', 'content-encoding', 'content-disposition', 'x-session-key'])
                if (answer.headers[name]) res.setHeader(name, answer.headers[name]);
            res.writeHead(answer.statusCode);
            answer.on('error', () => res.destroy());
            answer.pipe(res);
        });
        upstream.on('error', () => res.headersSent ? res.destroy() : finish(502));
        res.on('close', () => upstream.destroy());
        req.pipe(upstream);
    });
    server.maxConnections = 16;
    server.setTimeout(30000, socket => socket.destroy());
    instance.calls++;
    const timer = setTimeout(stop, lifetimeSeconds * 1000);
    function stop() {
        if (stopped) return;
        stopped = true;
        instance.worker.off('exit', stop);
        instance.calls--;
        clearTimeout(timer);
        server.close();
        server.closeAllConnections();
        active = undefined;
    }
    active = { id, stop };
    instance.worker.once('exit', stop);
    server.on('error', stop);
    await new Promise((resolve, reject) => {
        server.once('error', reject);
        server.once('close', () => reject(new Error('Panel closed')));
        server.listen(0, host, resolve);
    });
    authority = host + ':' + server.address().port;
    return 'http://' + authority + '/#' + ticket;
}
