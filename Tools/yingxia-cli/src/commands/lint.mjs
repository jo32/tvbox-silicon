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

// The script with what never runs blanked out, everything else in place so that lines still count. JavaScript: comments,
// string and regular-expression literals, and the text of a template (its `${…}` holds code, so that stays; a string
// keeps its quotes, and a leading `node:` so the import rule still sees it). Python: comments and strings, docstrings
// included; an f-string stays, its braces hold code.
const JS_TEXT = /\/\/[^\r\n]*|\/\*[^]*?(?:\*\/|$)|"(?:\\[^]|[^"\\\r\n])*"?|'(?:\\[^]|[^'\\\r\n])*'?|`(?:\\[^]|[^`\\])*`?|(?<=(?:^|[=(,:;!&|?{}[\r\n]|\breturn)\s*)\/(?:\\.|\[(?:\\.|[^\]\\\r\n])*\]|[^/\\[\r\n])+\//g;
const PY_TEXT = /#[^\r\n]*|([A-Za-z]{0,2})(?:("""|''')(?:\\[^]|(?!\2)[^])*(?:\2|$)|(["'])(?:\\[^]|(?!\3)[^\\\r\n])*\3?)/g;
const blank = part => part.replace(/[^\r\n]/g, ' ');
// One quoted string: the quotes stay (rules look for `from '…'`), the words go, except a `node:` import specifier.
function blankString(part) {
    const quote = part[0], closed = part.length > 1 && part.endsWith(quote);
    const inner = closed ? part.slice(1, -1) : part.slice(1);
    const kept = inner.startsWith('node:') ? 'node:' + blank(inner.slice(5)) : blank(inner);
    return quote + kept + (closed ? quote : '');
}
// The end of the `${…}` starting at `at` (the index just after `${`): strings, comments and regular expressions
// inside it may hold a `}` that does not close it. Returns the index of the closing `}`, or the part's length.
function expressionEnd(part, at) {
    let depth = 1;
    for (let i = at; i < part.length; i++) {
        const char = part[i], next = part[i + 1];
        if (char === '"' || char === "'") {
            for (i++; i < part.length && part[i] !== char; i++) if (part[i] === '\\') i++;
        } else if (char === '/' && next === '/') {
            while (i < part.length && part[i] !== '\n') i++;
        } else if (char === '/' && next === '*') {
            i = part.indexOf('*/', i + 2);
            if (i < 0) return part.length;
            i++;
        } else if (char === '/' && /(^|[(,=:;!&|?{}[])$/.test(part.slice(at, i).trimEnd())) {
            let inClass = false;
            for (i++; i < part.length; i++) {
                if (part[i] === '\\') i++;
                else if (part[i] === '[') inClass = true;
                else if (part[i] === ']') inClass = false;
                else if (part[i] === '/' && !inClass) break;
                else if (part[i] === '\n') break;
            }
        } else if (char === '{') depth++;
        else if (char === '}' && --depth === 0) return i;
    }
    return part.length;
}
// One template literal: its text goes, each `${…}` stays as code (blanked the same way, recursively).
function blankTemplate(part) {
    let out = '';
    for (let i = 0; i < part.length; i++) {
        if (part[i] === '\\') { out += blank(part.slice(i, i + 2)); i++; }
        else if (part.startsWith('${', i)) {
            const end = expressionEnd(part, i + 2), closed = end < part.length;
            out += '${' + codeOnly('javascript', part.slice(i + 2, end)) + (closed ? '}' : '');
            i = end;
        } else out += part[i] === '`' || part[i] === '\n' || part[i] === '\r' ? part[i] : ' ';
    }
    return out;
}
export function codeOnly(kind, text) {
    if (kind === 'python') return text.replace(PY_TEXT, (part, prefix) => /f/i.test(prefix ?? '') ? part : blank(part));
    return text.replace(JS_TEXT, part => part[0] === '"' || part[0] === "'" ? blankString(part)
        : part[0] === '`' ? blankTemplate(part) : blank(part));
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
