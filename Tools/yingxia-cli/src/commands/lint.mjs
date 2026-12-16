import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { parse } from '../args.mjs';
import { openSubscription } from '../local.mjs';
import { runtimeOf, kindOf, scriptURL, sniffSites } from '../subscription.mjs';
import { download } from '../download.mjs';
import { bold, dim, green, red, yellow, out } from '../log.mjs';

export const help = `yingxia lint [subscription] [--json]

Checks the subscription's structure, and each JavaScript, Python or Venera comic source for things that work on the
Mac but not on iPhone, iPad or Apple TV (QuickJS has no Node APIs; a comic source cannot use ESM export).`;

// Things a QuickJS spider cannot use. The prelude provides a small Buffer, timers, URL, TextEncoder/Decoder.
const JS_RULES = [
    [/\brequire\s*\(/, 'require() does not exist on iPhone (QuickJS runs ES modules): use import'],
    [/\bmodule\.exports\b|\bexports\.\w+\s*=/, 'CommonJS exports do not exist on iPhone: use export default', { comic: false }],
    [/\bprocess\.(env|argv|platform|nextTick|exit)\b/, 'process is Node only; iPhone has no process object'],
    [/from\s+['"]node:|import\(\s*['"]node:/, 'node: modules are Mac only'],
    [/\bcrypto\.(subtle|webcrypto|createHash|createCipheriv|randomBytes)\b/, 'the crypto global is Node only: use md5X(), nativeCrypto or CryptoJS (lib/crypto-js.js)'],
    [/\bBuffer\.(alloc(Unsafe)?Slow|poolSize|compare)\b|\.(readUInt|readInt|writeUInt|writeInt)\w*\(/, 'this Buffer method is not in the iPhone prelude (from, of, alloc, isBuffer, byteLength, concat, toString only)'],
    [/\bIntl\.|toLocale(Date|Time)?String\(\s*['"]/, 'Intl and locale formatting are missing on QuickJS-ng'],
    [/\bsetImmediate\s*\(/, 'setImmediate is Node only: use setTimeout'],
];
// Venera sources are eval'd as a script, so ESM syntax fails on the app even though Node accepts it (#4703).
const COMIC_RULES = [
    [/\bexport\s+(default|const|let|var|class|function|\{)/, 'export is not allowed in a Venera comic source: the app evals the class declaration'],
    [/\bimport\s+[^;]*\bfrom\s*['"]/, 'import is not allowed in a Venera comic source: the app evals the class declaration'],
];
const PY_RULES = [
    [/^\s*(from|import)\s+(cryptography|cffi)\b/m, 'cryptography and cffi are not in the iOS Python: use pycryptodome (Crypto.*)'],
    [/\bsubprocess\.|os\.(system|popen|fork|exec\w*|spawn\w*)\s*\(|^\s*from\s+subprocess\s+import\b|^\s*from\s+os\s+import\s+.*\b(system|popen|fork|exec\w*|spawn\w*)\b/m, 'iOS apps cannot start processes'],
    [/\bmultiprocessing\b/, 'multiprocessing cannot start processes on iOS'],
    [/^\s*(from|import)\s+(execjs|js2py|quickjs|playwright|selenium)\b/m, 'this module is not in Yingxia\'s Python (Mac or iOS)'],
];

export function lintScript(kind, text) {
    // A comic source is eval'd as a script and exports its class with CommonJS (`module.exports`),
    // so the "use export default" advice does not apply -- export is exactly what COMIC_RULES forbids.
    // Rules tagged `comic: false` are skipped for comics. Match an explicit tag instead of the
    // regex source: the source is escaped (\bmodule\.exports\b), so a literal-dot pattern never matched.
    const rules = kind === 'python' ? PY_RULES : kind === 'comic' ? [...JS_RULES.filter(([, , opts]) => opts?.comic !== false), ...COMIC_RULES] : kind === 'javascript' ? JS_RULES : [];
    const findings = [];
    const lines = text.split(/\r?\n/);
    for (const [pattern, message] of rules) {
        const flags = pattern.flags.includes('m') ? pattern.flags : pattern.flags + 'm';
        const regex = new RegExp(pattern.source, flags.includes('g') ? flags : flags + 'g');
        let match;
        while ((match = regex.exec(text))) {
            const line = text.slice(0, match.index).split('\n').length;
            if (/^\s*(\/\/|#)/.test(lines[line - 1] ?? '')) continue;
            findings.push({ line, message, code: (lines[line - 1] ?? '').trim().slice(0, 100) });
        }
    }
    return findings;
}

export default async function lint(argv) {
    const { options, positional } = parse(argv, { boolean: ['json'], maxPositional: 1 });
    const sub = await openSubscription(positional[0]);
    const problems = [];
    const add = (level, where, message, extra = {}) => problems.push({ level, where, message, ...extra });
    const keys = new Map();
    sub.config.sites.forEach((site, index) => {
        const where = site.key ?? `sites[${index}]`;
        if (!site.key) add('error', where, 'missing "key"');
        else if (keys.has(site.key)) add('error', where, `"key" repeats sites[${keys.get(site.key)}]; the app keeps only one`);
        else keys.set(site.key, index);
        if (!site.name) add('warning', where, 'missing "name": the app shows the key');
        if (![0, 1, 3, 4].includes(site.type)) add('error', where, `type ${site.type} is not a TVBox source type (0, 1, 3 or 4)`);
        if (!String(site.api ?? '').trim()) add('error', where, 'missing "api"');
        if (site.type === 0) add('warning', where, 'type 0 (XML API) is not supported by Yingxia');
        if (runtimeOf(site) === 'jar' && !site.jar && !sub.config.spider) add('error', where, 'a JAR source needs "spider" in the subscription or "jar" in the site');
    });
    await sniffSites(sub.config.sites, sub.origin);
    for (const site of sub.config.sites) {
        const kind = kindOf(site);
        if (kind !== 'javascript' && kind !== 'python' && kind !== 'comic') continue;
        let text;
        try { text = (await download(scriptURL(site, sub.origin))).toString('utf8'); }
        catch (error) { add('error', site.key, `cannot download the spider: ${error.message}`); continue; }
        if (kind === 'python' && /^\s*<(!doctype|html)/i.test(text)) { add('error', site.key, 'the Python api serves a web page; the app refuses it'); continue; }
        for (const finding of lintScript(kind, text)) add('iphone', site.key, finding.message, { line: finding.line, code: finding.code });
    }
    if (options.json) { out(JSON.stringify(problems, null, 2)); return problems.some(p => p.level === 'error') ? 1 : 0; }
    if (!problems.length) { out(green(`✓ ${sub.config.sites.length} sources, no problems`)); return 0; }
    for (const p of problems) {
        const label = p.level === 'error' ? red('error  ') : p.level === 'iphone' ? yellow('iphone ') : yellow('warning');
        out(`${label} ${bold(p.where)}${p.line ? dim(`:${p.line}`) : ''} ${p.message}${p.code ? dim(`\n          ${p.code}`) : ''}`);
    }
    const errors = problems.filter(p => p.level === 'error').length;
    out(dim(`\n${errors} errors, ${problems.length - errors} warnings`));
    return errors ? 1 : 0;
}
