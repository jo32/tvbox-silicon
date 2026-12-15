// An in-memory cookie store with the rules URLSession applies: domain and path matching, Secure, expiry.
export class CookieJar {
    constructor() { this.cookies = new Map(); }
    store(url, setCookies) {
        for (const header of setCookies) {
            const [pair, ...attributes] = header.split(';');
            const equals = pair.indexOf('=');
            if (equals <= 0) continue;
            const name = pair.slice(0, equals).trim(), value = pair.slice(equals + 1).trim();
            let domain = url.hostname, hostOnly = true, path = defaultPath(url), expires = null, secure = false;
            for (const attribute of attributes) {
                const [k, ...v] = attribute.split('='); const key = k.trim().toLowerCase(), val = v.join('=').trim();
                if (key === 'domain' && val) {
                    const d = val.replace(/^\./, '').toLowerCase();
                    // A Domain that is a public suffix (`com`) or a piece of an IP address (`1.10`)
                    // would send the cookie to unrelated sites; browsers reject both. An IP host
                    // may only set a cookie for itself exactly.
                    const labels = d.split('.');
                    const ipHost = /^[0-9.]+$/.test(url.hostname) || url.hostname.includes(':');
                    if (labels.length < 2 || (labels.every(label => /^[0-9]+$/.test(label)) && url.hostname !== d) || (ipHost && url.hostname !== d)) { domain = null; break; }
                    if (url.hostname !== d && !url.hostname.endsWith('.' + d)) { domain = null; break; }
                    domain = d; hostOnly = false;
                } else if (key === 'path' && val.startsWith('/')) path = val;
                else if (key === 'max-age') { const s = Number(val); if (!Number.isNaN(s)) expires = Date.now() + s * 1000; }
                else if (key === 'expires' && expires === null) { const t = Date.parse(val); if (!Number.isNaN(t)) expires = t; }
                else if (key === 'secure') secure = true;
            }
            if (!domain) continue;
            const id = `${domain};${path};${name}`;
            if (expires !== null && expires <= Date.now()) this.cookies.delete(id);
            else this.cookies.set(id, { name, value, domain, hostOnly, path, expires, secure });
        }
    }
    matching(url) {
        const now = Date.now(), found = [];
        for (const [id, c] of this.cookies) {
            if (c.expires !== null && c.expires <= now) { this.cookies.delete(id); continue; }
            const domainOK = c.hostOnly ? url.hostname === c.domain : url.hostname === c.domain || url.hostname.endsWith('.' + c.domain);
            const pathOK = url.pathname === c.path || url.pathname.startsWith(c.path.endsWith('/') ? c.path : c.path + '/');
            if (domainOK && pathOK && (!c.secure || url.protocol === 'https:')) found.push(c);
        }
        return found.sort((a, b) => b.path.length - a.path.length);
    }
    header(url) { return this.matching(url).map(c => `${c.name}=${c.value}`).join('; '); }
}
function defaultPath(url) { const p = url.pathname; const i = p.lastIndexOf('/'); return i <= 0 ? '/' : p.slice(0, i); }
