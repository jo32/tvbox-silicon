// A small static server for a developer's folder. Sources on disk are served over HTTP so that spiders,
// their `ext` rule files and JARs resolve exactly as they do when the app downloads a subscription.
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';

const TYPES = { '.json': 'application/json; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.mjs': 'text/javascript; charset=utf-8',
    '.py': 'text/x-python; charset=utf-8', '.txt': 'text/plain; charset=utf-8', '.jar': 'application/java-archive', '.html': 'text/html; charset=utf-8',
    '.m3u8': 'application/vnd.apple.mpegurl', '.m3u': 'audio/x-mpegurl', '.png': 'image/png', '.jpg': 'image/jpeg' };

export function startStatic(root, { host = '127.0.0.1', port = 0, virtual = {}, hooks = {}, onRequest } = {}) {
    root = path.resolve(root);
    const server = http.createServer(async (request, response) => {
        let url, name;
        try {
            url = new URL(request.url, 'http://x');
            name = decodeURIComponent(url.pathname);
        } catch {
            response.writeHead(400, { 'Content-Type': 'text/plain' }).end('bad request');
            return;
        }
        response.setHeader('Access-Control-Allow-Origin', '*');
        response.setHeader('Cache-Control', 'no-store');
        try {
            for (const [prefix, handler] of Object.entries(hooks)) {
                if (name === prefix || name.startsWith(prefix + '/')) return await handler(request, response, url);
            }
            if (request.method !== 'GET' && request.method !== 'HEAD') { response.writeHead(405).end(); return; }
            if (virtual[name] !== undefined) {
                const body = typeof virtual[name] === 'function' ? virtual[name]() : virtual[name];
                response.writeHead(200, { 'Content-Type': TYPES[path.extname(name).toLowerCase()] ?? 'application/octet-stream' }).end(body);
                onRequest?.(request, 200, name);
                return;
            }
            const file = path.join(root, name);
            const relative = path.relative(root, file);
            // Resolve symlinks too: a link inside the root pointing outside it must not be served.
            let real = null;
            try { real = fs.realpathSync(file); } catch { }
            const realRelative = real === null ? '..' : path.relative(fs.realpathSync(root), real);
            if (relative === '..' || relative.startsWith('..' + path.sep) || path.isAbsolute(relative)
                || realRelative === '..' || realRelative.startsWith('..' + path.sep) || path.isAbsolute(realRelative)
                || !fs.existsSync(file) || !fs.statSync(file).isFile()) {
                response.writeHead(404, { 'Content-Type': 'text/plain' }).end('not found');
                onRequest?.(request, 404, name);
                return;
            }
            response.writeHead(200, { 'Content-Type': TYPES[path.extname(file).toLowerCase()] ?? 'application/octet-stream', 'Content-Length': fs.statSync(file).size });
            if (request.method === 'HEAD') response.end(); else fs.createReadStream(file).pipe(response);
            onRequest?.(request, 200, name);
        } catch (error) {
            if (!response.headersSent) response.writeHead(500, { 'Content-Type': 'text/plain' });
            response.end(String(error?.message ?? error));
        }
    });
    return new Promise((resolve, reject) => {
        server.once('error', reject);
        server.listen(port, host, () => { server.unref(); resolve({ server, port: server.address().port, host, root }); });
    });
}
