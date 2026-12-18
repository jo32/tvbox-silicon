import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { parse } from '../args.mjs';
import { openSubscription } from '../local.mjs';
import { runtimeOf, kindOf, scriptURL, sniffSites } from '../subscription.mjs';
import { download } from '../download.mjs';
import { bold, dim, green, red, yellow, out } from '../log.mjs';

export const help = `yingxia lint [subscription] [--json | --sarif]

Checks the subscription's structure, and each JavaScript, Python or Venera comic source for things that work on the
Mac but not on iPhone, iPad or Apple TV (QuickJS has no Node APIs; a comic source cannot use ESM export).

Options:
  --json    the problems as JSON
  --sarif   the problems as SARIF 2.1.0, for code scanning (GitHub shows each at its file and line in a pull request).
            Run it from the repository's root so local files are named relative to it. The exit code is the same:
            1 when there is an error`;

// Things a QuickJS spider cannot use. The prelude provides a small Buffer, timers, URL, TextEncoder/Decoder.
const JS_RULES = [
    [/\brequire\s*\(/, 'require() does not exist on iPhone (QuickJS runs ES modules): use import'],
    [/\bmodule\.exports\b|\bexports\.\w+\s*=/, 'CommonJS exports do not exist on iPhone: use export default'],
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
// `import a, b as c, <module>` or `from <module> …`, on its own line: `[ \t]*`, so a match starts on the line it reports.
const imports = modules => new RegExp(String.raw`^[ \t]*(?:from[ \t]+|import[ \t]+(?:[\w.]+(?:[ \t]+as[ \t]+\w+)?[ \t]*,[ \t]*)*)(?:${modules})\b`, 'm');
// A module's own name and the names `import <module> as x` gives it.
const namesOf = (module, code) => [module, ...[...code.matchAll(new RegExp(String.raw`^[ \t]*import[ \t][^\n]*\b${module}[ \t]+as[ \t]+(\w+)`, 'gm'))].map(match => match[1])].join('|');
const SPAWN = String.raw`system|popen|fork|exec\w*|spawn\w*`;
const PY_RULES = [
    [imports('cryptography|cffi'), 'cryptography and cffi are not in the iOS Python: use pycryptodome (Crypto.*)'],
    [code => new RegExp(String.raw`\b(?:${namesOf('subprocess', code)})\.|\b(?:${namesOf('os', code)})\.(?:${SPAWN})\s*\(`
        + String.raw`|^[ \t]*from[ \t]+subprocess[ \t]+import\b|^[ \t]*from[ \t]+os[ \t]+import\b(?:[ \t]*\([^)]*?|[^\n(]*?)\b(?:${SPAWN})\b`, 'm'), 'iOS apps cannot start processes'],
    [/\bmultiprocessing\b/, 'multiprocessing cannot start processes on iOS'],
    [imports('execjs|js2py|quickjs|playwright|selenium'), 'this module is not in Yingxia\'s Python (Mac or iOS)'],
];

// The script with what never runs blanked out, everything else in place so that lines still count. JavaScript: comments
// (strings, templates and regular expressions are read so that a `//` in them isn't one). Python: comments and strings,
// docstrings included; an f-string stays, its braces hold code.
const JS_TEXT = /\/\/[^\r\n]*|\/\*[^]*?(?:\*\/|$)|"(?:\\[^]|[^"\\\r\n])*"?|'(?:\\[^]|[^'\\\r\n])*'?|`(?:\\[^]|[^`\\])*`?|(?<=(?:^|[=(,:;!&|?{}[\r\n]|\breturn)\s*)\/(?:\\.|\[(?:\\.|[^\]\\\r\n])*\]|[^/\\[\r\n])+\//g;
const PY_TEXT = /#[^\r\n]*|([A-Za-z]{0,2})(?:("""|''')(?:\\[^]|(?!\2)[^])*(?:\2|$)|(["'])(?:\\[^]|(?!\3)[^\\\r\n])*\3?)/g;
export function codeOnly(kind, text) {
    const blank = part => part.replace(/[^\r\n]/g, ' ');
    return kind === 'python' ? text.replace(PY_TEXT, (part, prefix) => /f/i.test(prefix ?? '') ? part : blank(part))
        : text.replace(JS_TEXT, part => /^\/[/*]/.test(part) ? blank(part) : part);
}

export function lintScript(kind, text) {
    const rules = kind === 'python' ? PY_RULES : kind === 'comic' ? [...JS_RULES.filter(([pattern]) => !/module\.exports|\bexports\./.test(pattern.source)), ...COMIC_RULES] : kind === 'javascript' ? JS_RULES : [];
    const findings = [];
    const lines = text.split(/\r?\n/), code = codeOnly(kind, text);
    for (const [rule, message] of rules) {
        const pattern = typeof rule === 'function' ? rule(code) : rule;
        const flags = pattern.flags.includes('m') ? pattern.flags : pattern.flags + 'm';
        const regex = new RegExp(pattern.source, flags.includes('g') ? flags : flags + 'g');
        let match;
        while ((match = regex.exec(code))) {
            const line = code.slice(0, match.index).split('\n').length;
            findings.push({ line, message, code: (lines[line - 1] ?? '').trim().slice(0, 100) });
        }
    }
    return findings;
}

export default async function lint(argv) {
    const { options, positional } = parse(argv, { boolean: ['json', 'sarif'], maxPositional: 1 });
    if (options.json && options.sarif) throw new Error('--json and --sarif are two outputs; choose one');
    const sub = await openSubscription(positional[0]);
    const problems = [];
    const add = (level, where, message, extra = {}) => problems.push({ level, where, message, ...extra });
    // Which "key" of the subscription a source's problem is at, for --sarif: the second "one" when the key repeats.
    const seen = new Map();
    const keys = new Map();
    sub.config.sites.forEach((site, index) => {
        const where = site.key ?? `sites[${index}]`;
        const occurrence = seen.get(site.key) ?? 0;
        if (site.key) seen.set(site.key, occurrence + 1);
        const add = (level, at, message) => problems.push({ level, where: at, message, keyAt: site.key ? { key: site.key, occurrence } : undefined });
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
        catch (error) { add('error', site.key, `cannot download the spider: ${error.message}`, { rule: 'spider' }); continue; }
        if (kind === 'python' && /^\s*<(!doctype|html)/i.test(text)) { add('error', site.key, 'the Python api serves a web page; the app refuses it', { rule: 'spider' }); continue; }
        for (const finding of lintScript(kind, text)) add('iphone', site.key, finding.message, { line: finding.line, code: finding.code, script: scriptURL(site, sub.origin).href });
    }
    if (options.sarif) {
        out(JSON.stringify(sarif(problems, sub), null, 2));
        return problems.some(p => p.level === 'error') ? 1 : 0;
    }
    if (options.json) { out(JSON.stringify(problems.map(({ script, rule, keyAt, ...p }) => p), null, 2)); return problems.some(p => p.level === 'error') ? 1 : 0; }
    if (!problems.length) { out(green(`✓ ${sub.config.sites.length} sources, no problems`)); return 0; }
    for (const p of problems) {
        const label = p.level === 'error' ? red('error  ') : p.level === 'iphone' ? yellow('iphone ') : yellow('warning');
        out(`${label} ${bold(p.where)}${p.line ? dim(`:${p.line}`) : ''} ${p.message}${p.code ? dim(`\n          ${p.code}`) : ''}`);
    }
    const errors = problems.filter(p => p.level === 'error').length;
    out(dim(`\n${errors} errors, ${problems.length - errors} warnings`));
    return errors ? 1 : 0;
}

// SARIF 2.1.0 (#7736): one result per problem, at its spider's file and line, or at the subscription (on the line of
// the source's "key" when it is found there). A local file is named relative to the working folder, as code scanning
// wants it relative to the repository; a remote one keeps its address.
const SARIF_RULES = [
    { id: 'subscription', name: 'Subscription structure', text: 'The subscription\'s structure: keys, types, api and spider.' },
    { id: 'spider', name: 'Spider download', text: 'A JavaScript, Python or comic source that cannot be downloaded or isn\'t a script.' },
    { id: 'iphone', name: 'Runs on the Mac only', text: 'Script code that works on the Mac but not on iPhone, iPad or Apple TV.' },
];

export function sarif(problems, sub, cwd = process.cwd()) {
    const where = address => {
        let url;
        try { url = new URL(address); } catch { return address; }
        if (sub.local && url.hostname === '127.0.0.1' && url.port === String(sub.local.port)) {
            const name = decodeURIComponent(url.pathname).replace(/^\/+/, '');
            if (name.startsWith('__single.json')) return null;
            return path.relative(cwd, path.join(sub.local.root, name)).split(path.sep).join('/');
        }
        return url.href;
    };
    const subscription = where(sub.origin instanceof URL ? sub.origin.href : String(sub.origin ?? ''));
    const raw = typeof sub.raw === 'string' ? sub.raw : Buffer.isBuffer(sub.raw) ? sub.raw.toString('utf8') : '';
    const lines = raw.split('\n');
    // The line of the source's own "key": the nth one with that value when the key repeats.
    const keyLine = at => {
        if (!at) return null;
        const quoted = JSON.stringify(String(at.key));
        let seen = -1;
        for (const [index, line] of lines.entries()) {
            const found = line.indexOf(quoted);
            if (found >= 0 && /"key"\s*:\s*$/.test(line.slice(0, found)) && ++seen === at.occurrence) return index + 1;
        }
        return null;
    };
    const results = problems.map(p => {
        const rule = p.rule ?? (p.level === 'iphone' ? 'iphone' : 'subscription');
        const file = p.script ? where(p.script) : subscription;
        const line = p.script ? p.line : keyLine(p.keyAt);
        const location = file ? { physicalLocation: { artifactLocation: { uri: file }, ...(line ? { region: { startLine: line } } : {}) } } : null;
        return {
            ruleId: rule,
            ruleIndex: SARIF_RULES.findIndex(r => r.id === rule),
            level: p.level === 'error' ? 'error' : 'warning',
            message: { text: `${p.where}: ${p.message}` },
            ...(location ? { locations: [location] } : {}),
        };
    });
    return {
        $schema: 'https://json.schemastore.org/sarif-2.1.0.json',
        version: '2.1.0',
        runs: [{
            tool: { driver: {
                name: 'yingxia lint',
                informationUri: 'https://github.com/jo32/tvbox-silicon/tree/main/Tools/yingxia-cli',
                version: cliVersion(),
                rules: SARIF_RULES.map(r => ({ id: r.id, name: r.name, shortDescription: { text: r.text } })),
            } },
            results,
        }],
    };
}

function cliVersion() {
    try { return JSON.parse(fs.readFileSync(fileURLToPath(new URL('../../package.json', import.meta.url)), 'utf8')).version; } catch { return undefined; }
}
