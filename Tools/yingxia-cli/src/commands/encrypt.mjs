import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { parse } from '../args.mjs';
import { DEFAULT_KEY, PUBLIC_KEYS, header, languageOf, seal } from '../private-script.mjs';
import { normalizeSites, parseConfig, sniffRuntime } from '../subscription.mjs';
import { download } from '../download.mjs';
import { redact, toURL } from '../fetch.mjs';
import { rebaseSubscription } from '../rebase.mjs';
import { bold, dim, yellow, out, err } from '../log.mjs';

export const help = `yingxia encrypt <file.py|file.js>... [-o <out>] [--key ${DEFAULT_KEY}] [--check]
       yingxia encrypt --subscription <file.json> [-o <out.json>] [--out-dir <dir>] [--key ${DEFAULT_KEY}]

Encrypts Python and JavaScript sources into Yingxia private scripts: name.py becomes name.yxpy and name.js
becomes name.yxjs. Only the Yingxia app opens them, so they can't be read or run in other players.
Point the source's "api" at the new file; nothing else in the subscription changes.

  -o, --output <file>   where to write (one input only; default: next to the input)
  -s, --subscription <file>
                        encrypt every script a subscription refers to, then write a copy of the subscription
                        whose source "api" values point at the private scripts
  --out-dir <dir>       where to put the scripts of --subscription (default: beside the new subscription)
  --key <id>            the key to encrypt for: ${Object.keys(PUBLIC_KEYS).join(', ')} (default ${DEFAULT_KEY}; dev opens
                        only in debug builds of the app)
  --check               show what private scripts hold (language, key) without encrypting

With --subscription, local .py/.js files are sealed beside the output subscription (or in --out-dir), and remote
script addresses are downloaded and sealed there too; native, JAR (including bare csp_ class names), CatPaw, Venera and already-private sources are left out.
Upload the encrypted files with the new subscription; keep the plain sources, since a private script can't be opened
again. Test the plain files first (yingxia run, yingxia check): the CLI can't run private scripts.
The format is in Docs/PRIVATE_SCRIPTS.md.`;

// Re-encrypting over an earlier private script is the normal edit-and-seal-again flow, but sealing over a
// plain file destroys it: `encrypt a.py -o b.py` used to replace b.py's source with the sealed text, exit 0.
function refusePlainOverwrite(target) {
    if (fs.existsSync(target) && !header(fs.readFileSync(target, 'utf8')))
        throw new Error(`${target} already exists and is not a private script; use -o to choose another name`);
}

export default async function encrypt(argv) {
    const { options, positional } = parse(argv, {
        boolean: ['check'], value: ['output', 'key', 'subscription', 'out-dir'],
        alias: { o: 'output', s: 'subscription' },
    });
    const keyId = options.key ?? DEFAULT_KEY;
    if (!PUBLIC_KEYS[keyId]) throw new Error(`unknown key ${keyId}; use one of ${Object.keys(PUBLIC_KEYS).join(', ')}`);
    if (options.subscription) {
        if (positional.length) throw new Error('--subscription takes no file arguments (yingxia encrypt --help)');
        if (options.check) throw new Error('--check inspects private scripts; it does not work with --subscription');
        return encryptSubscription(options, keyId);
    }
    if (!positional.length) throw new Error('name the files to encrypt, or use --subscription (yingxia encrypt --help)');
    if (options.output && positional.length > 1) throw new Error('--output works with one file');
    for (const file of positional) {
        const bytes = fs.readFileSync(file);
        const text = options.check ? bytes.toString('utf8') : decodeSource(bytes, file);
        const sealed = header(text);
        if (options.check) {
            out(sealed ? `${file}: private ${sealed.language === 'py' ? 'Python' : 'JavaScript'} script, key ${sealed.keyId}` : `${file}: not a private script`);
            continue;
        }
        if (sealed) throw new Error(`${file} is already a private script`);
        const language = languageOf(file);
        if (!language) throw new Error(`${file}: name a .py or .js file`);
        if (!text.trim()) throw new Error(`${file} is empty`);
        const target = options.output ?? file.replace(/\.(py|m?js)$/i, '') + (language === 'py' ? '.yxpy' : '.yxjs');
        if (path.resolve(target) === path.resolve(file)) throw new Error('the output would replace the original');
        refusePlainOverwrite(target);
        const result = seal(text, { language, keyId });
        fs.writeFileSync(target, result);
        out(`${bold(target)} ${dim(`${language === 'py' ? 'Python' : 'JavaScript'} · key ${keyId} · ${(result.length / 1024).toFixed(1)} KB`)}`);
    }
    if (!options.check) {
        if (keyId === 'dev') err(yellow('note: dev scripts open only in debug builds of Yingxia; use the default key for your users.'));
        err(dim('Keep the original files: private scripts can\'t be turned back into them.'));
    }
    return 0;
}

// A site's script: a type 3 source with a plain Python or JavaScript address. A `py_` source names its script in
// `ext`, the way Sources/TVCore/Models.swift reads it. Other runtimes are not private scripts and stay as they are.
function sourceOf(site, origin) {
    if (!site || site.type !== 3 || site.catPawOpen != null) return null;
    const api = String(site.api ?? '').trim();
    if (!api || /\.yx(py|js)(\?|$)/i.test(api)) return null;
    let reference = api;
    if (/^py_/i.test(api) && typeof site.ext === 'string' && site.ext.trim()) reference = site.ext.trim();
    // A bare class name (`csp_X`, no path and no suffix) names a class inside a JAR, not a script file:
    // resolving it as a file beside the subscription crashes the whole run with ENOENT. Leave it as it is.
    // (`py_` above is the one bare name that does name a script, through `ext`.)
    else if (/^[A-Za-z_$][\w$]*$/.test(api)) return null;
    let url, name;
    // A malformed percent escape (e.g. `%ZZ`) survives toURL in the pathname but makes
    // decodeURIComponent throw. Treat it like an unresolvable address and skip the source:
    // one bad address must not abort encrypting the rest of the subscription.
    try { url = toURL(reference, origin); name = decodeURIComponent(url.pathname); } catch { return null; }
    if (/\.(jar|yxpy|yxjs)(\?|$)/i.test(name)) return null;
    return { url, language: languageOf(name), legacyPython: /^py_/i.test(api) };
}

// Keep the file name recognisable, and give two sources with the same name different outputs.
function targetName(url, language, used) {
    const base = path.posix.basename(decodeURIComponent(url.pathname)) || 'script';
    const stem = base.replace(/\.(py|m?js)$/i, '').replace(/[<>:"/\\|?*\x00-\x1f]/g, '_') || 'script';
    const extension = language === 'py' ? '.yxpy' : '.yxjs';
    let name = stem + extension, number = 1;
    while (used.has(name.toLowerCase())) name = `${stem}-${++number}${extension}`;
    used.add(name.toLowerCase());
    return name;
}

async function encryptSubscription(options, keyId) {
    const input = path.resolve(options.subscription);
    if (!fs.existsSync(input)) throw new Error(`no such subscription: ${options.subscription}`);
    const config = parseConfig(fs.readFileSync(input, 'utf8'));
    if (!Array.isArray(config.sites)) throw new Error('the subscription has no "sites" list');
    config.sites = normalizeSites(config.sites);
    const output = options.output ? path.resolve(options.output)
        : path.join(path.dirname(input), path.basename(input, path.extname(input)) + '.private.json');
    if (output === input) throw new Error('the output would replace the subscription');
    const directory = options['out-dir'] ? path.resolve(options['out-dir']) : path.dirname(output);
    fs.mkdirSync(directory, { recursive: true });

    const origin = toURL(input), used = new Set(), changed = [], skipped = [], sealed = new Map();
    for (const site of config.sites) {
        const source = sourceOf(site, origin);
        if (!source) continue;
        const data = source.url.protocol === 'file:'
            ? fs.readFileSync(fileURLToPath(source.url))
            : await download(source.url);
        // A Venera comic source and a CatPaw bundle both look like a JavaScript spider by address, but neither
        // is one: the docs promise they are left unchanged, so the text decides before anything is sealed.
        if (sniffRuntime(data) === 'comic' || data.includes('catServerFactory')) {
            skipped.push(String(site.key ?? site.name ?? '?'));
            continue;
        }
        let language = source.language;
        if (!language) {
            // An address with no file suffix can still be a spider; let the source text decide (#4703's sniffing).
            // The app only sniffs Python here; an unknown address is a JAR, not a JavaScript source.
            if (sniffRuntime(data.subarray(0, 256 * 1024)) === 'python') language = 'py';
        }
        if (!language) { skipped.push(String(site.key ?? site.name ?? '?')); continue; }
        const text = decodeSource(data, String(site.key ?? site.name ?? '?'));
        if (!text.trim()) throw new Error(`${site.key ?? site.name}: the script is empty`);
        const target = targetName(source.url, language, used);
        refusePlainOverwrite(path.join(directory, target));
        fs.writeFileSync(path.join(directory, target), seal(text, { language, keyId }));
        const from = source.url.protocol === 'file:' ? fileURLToPath(source.url) : redact(source.url);
        changed.push({ key: site.key ?? site.name ?? '?', from, to: target });
        // Relative to the new subscription, where the app resolves "./" from; --out-dir may be another folder.
        const relative = path.relative(path.dirname(output), path.join(directory, target)).split(path.sep)
            .map(part => part === '..' ? part : encodeURIComponent(part)).join('/');
        sealed.set(site, relative.startsWith('../') ? relative : './' + relative);
        if (source.legacyPython) delete site.ext;
    }
    if (!changed.length) throw new Error('no Python or JavaScript sources found in the subscription');
    // The addresses left as they were (JAR files, rules in `ext`, other sources) must work from the copy's folder too.
    rebaseSubscription(config, origin, path.dirname(output));
    for (const [site, api] of sealed) site.api = api;
    fs.writeFileSync(output, JSON.stringify(config, null, 2) + '\n');
    out(bold(output) + dim(` · ${changed.length} private ${changed.length === 1 ? 'script' : 'scripts'} · key ${keyId}`));
    for (const item of changed) out(`  ${item.key}: ${dim(item.from)} → ${item.to}`);
    if (skipped.length) err(dim(`skipped ${skipped.length} source(s) that are not a spider: ${skipped.join(', ')}`));
    if (keyId === 'dev') err(yellow('note: dev scripts open only in debug builds of Yingxia; use the default key for your users.'));
    err(dim('Keep the plain sources and upload the private scripts with the new subscription.'));
    return 0;
}

// Private scripts hold UTF-8 source (Docs/PRIVATE_SCRIPTS.md). Decoding lossily would seal a GBK-encoded
// spider with its Chinese strings already replaced by U+FFFD and still exit 0, so refuse it by name instead.
function decodeSource(bytes, name) {
    try { return new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(bytes); }
    catch { throw new Error(`${name}: not UTF-8; convert the source to UTF-8 before encrypting`); }
}
