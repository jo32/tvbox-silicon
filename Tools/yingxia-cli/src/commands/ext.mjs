// Some spiders keep their account settings in the subscription's `ext` field, but Yingxia has no screen to
// show or edit it (#5071). This command reads ext through the same subscription decoder the app uses and writes
// a new copy when you change it. Values are masked by default: an ext often holds a password, and a terminal
// transcript or log must not spill it without the user asking for it.
import fs from 'node:fs';
import path from 'node:path';
import { pathToFileURL, fileURLToPath } from 'node:url';
import { parse } from '../args.mjs';
import { openSubscription } from '../local.mjs';
import { toURL, redact } from '../fetch.mjs';
import { bold, dim, out, err } from '../log.mjs';

export const help = `yingxia ext <subscription> [--site <key>] [--json] [--show]
yingxia ext <subscription> [--site <key>] (--set <key=value> | --unset <key>) [-o <file>]

Shows or edits the ext field of every source in a subscription. Some spiders keep their account settings there,
and Yingxia has no screen to view or change it: this reads the same decoded subscription the app loads.

  --site <key>        show only this source (repeatable)
  --json              machine-readable rows
  --show              print ext values in full (they often hold a password)
  --set <key=value>   set one source's ext; a JSON object/array stays structured, other text is a string
  --unset <key>       remove one source's ext
  -o, --output <file> where to write the edited subscription (default: beside a local subscription)

Values are masked by default: use --show only where you can see who is watching. Edits never overwrite the
input; the result is a new subscription you can add in Yingxia. Relative api/jar/ext addresses keep pointing
at the same scripts when -o puts the copy in another folder.`;

const RELATIVE = /^\.{1,2}\//;

function shape(value) {
    if (value === undefined || value === null) return { type: 'none', size: 0 };
    if (typeof value === 'string') return { type: 'string', size: value.length };
    if (Array.isArray(value)) return { type: 'array', size: value.length };
    return { type: typeof value, size: Object.keys(value).length };
}

// A short description of the value's shape with no bytes of the value itself.
function masked(value) {
    const { type, size } = shape(value);
    if (type === 'none') return 'none';
    if (type === 'string') return `string · ${size} chars · …`;
    if (type === 'array') return `array · ${size} items · …`;
    if (type === 'object') return `object · ${size} keys · …`;
    return `${type} · …`;
}

function parseValue(text) {
    if (/^[{[]/.test(text)) {
        try { return JSON.parse(text); } catch { throw new Error(`--set value looks like JSON but is not: ${text.slice(0, 60)}`); }
    }
    return text;
}

// Resolve a relative address against where the subscription came from, then express it relative to the copy.
function rebase(value, origin, directory) {
    if (typeof value !== 'string' || !RELATIVE.test(value)) return value;
    const absolute = toURL(value, origin);
    if (absolute.protocol !== 'file:') return absolute.href;
    const relative = path.relative(directory, fileURLToPath(absolute)).split(path.sep).join('/')
        .split('/').map(part => part === '..' ? part : encodeURIComponent(part)).join('/');
    return relative.startsWith('../') ? relative : './' + relative;
}

export default async function ext(argv) {
    const { options, positional } = parse(argv, {
        boolean: ['json', 'show'], value: ['site', 'set', 'unset', 'output'],
        repeat: ['site', 'set', 'unset'], alias: { o: 'output' },
    });
    if (positional.length !== 1) throw new Error('name one subscription (yingxia ext --help)');
    if (options.set?.length && options.unset?.length) throw new Error('--set and --unset cannot be used together');
    const editing = Boolean(options.set?.length || options.unset?.length);
    if (editing && options.json) throw new Error('--json cannot be combined with --set or --unset');
    if (editing && options.show) throw new Error('--show cannot be combined with --set or --unset');

    const input = positional[0], isRemote = /^https?:\/\//i.test(input);
    const file = isRemote ? null : path.resolve(input);
    if (file && !fs.existsSync(file)) throw new Error(`no such subscription: ${input}`);
    // openSubscription serves a local file over HTTP; for rebasing we need the file's real location.
    const origin = file ? pathToFileURL(file).href : input;
    const sub = await openSubscription(input);
    const sites = sub.config.sites;
    if (!Array.isArray(sites)) throw new Error('the subscription has no "sites" list');
    const keys = new Set();
    for (const site of sites) if (site.key !== undefined) keys.add(String(site.key));
    for (const key of [...(options.site ?? []), ...(options.set ?? []).map(s => s.split('=')[0]),
        ...(options.unset ?? [])]) {
        if (!keys.has(key)) throw new Error(`no source with key ${key}; keys: ${[...keys].join(', ')}`);
    }

    if (editing) {
        const output = options.output ? path.resolve(options.output)
            : file ? path.join(path.dirname(file), path.basename(file, path.extname(file)) + '.ext.json') : null;
        if (!output) throw new Error('--set/--unset on a subscription address needs -o <file>');
        if (file && output === file) throw new Error('the output would replace the subscription');
        if (fs.existsSync(output)) throw new Error(`${output} already exists; use -o to choose another name`);
        const changes = [];
        for (const assignment of options.set ?? []) {
            const equal = assignment.indexOf('=');
            if (equal < 1) throw new Error(`--set needs key=value, got: ${assignment}`);
            const key = assignment.slice(0, equal), value = parseValue(assignment.slice(equal + 1));
            const site = sites.find(s => String(s.key) === key);
            site.ext = value;
            changes.push(`${key} = ${shape(value).type}`);
        }
        for (const key of options.unset ?? []) {
            const site = sites.find(s => String(s.key) === key);
            if (site.ext === undefined) throw new Error(`${key} has no ext to remove`);
            delete site.ext;
            changes.push(`${key} removed`);
        }
        const directory = path.dirname(output);
        // A copy in another folder must keep its scripts reachable from the new location.
        sub.config.spider = rebase(sub.config.spider, origin, directory);
        for (const site of sites) {
            for (const field of ['api', 'jar']) if (typeof site[field] === 'string') site[field] = rebase(site[field], origin, directory);
            if (typeof site.ext === 'string') site.ext = rebase(site.ext, origin, directory);
            if (Array.isArray(site.ext)) site.ext = site.ext.map(value => rebase(value, origin, directory));
        }
        fs.mkdirSync(directory, { recursive: true });
        fs.writeFileSync(output, JSON.stringify(sub.config, null, 2) + '\n');
        out(bold(output) + dim(` · ${changes.length} ext ${changes.length === 1 ? 'change' : 'changes'}`));
        for (const change of changes) out(`  ${change}`);
        err(dim('Add the new subscription in Yingxia; the original file was left untouched.'));
        return 0;
    }

    const filter = options.site?.length ? new Set(options.site) : null;
    const shown = options.show;
    const rows = sites.filter(site => !filter || filter.has(String(site.key))).map(site => ({
        key: site.key ?? '', name: site.name ?? '', ...shape(site.ext),
        ext: site.ext === undefined ? null
            : (shown ? (typeof site.ext === 'string' ? site.ext : JSON.stringify(site.ext)) : masked(site.ext)),
    }));
    if (options.json) { out(JSON.stringify(rows, null, 2)); return 0; }
    const total = rows.filter(row => row.type !== 'none').length;
    const scope = filter ? `${rows.length} of ${sites.length} sources` : `${rows.length} sources`;
    out(bold(scope) + dim(` in ${redact(input)} · ${total} with ext`));
    for (const row of rows) {
        const info = row.type === 'none' ? dim('no ext') : `${row.type.padEnd(6)} ${String(row.size).padEnd(5)} ${dim(row.ext)}`;
        out(`  ${String(row.key).padEnd(22)} ${info}  ${dim(row.name)}`);
    }
    if (rows.some(row => row.type !== 'none') && !options.show) err(dim('Values are masked; use --show to reveal them.'));
    return 0;
}
