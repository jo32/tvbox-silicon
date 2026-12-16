import fs from 'node:fs';
import path from 'node:path';
import { parse } from '../args.mjs';
import { singleSiteConfig } from '../local.mjs';
import { bold, dim, out, err } from '../log.mjs';

const SCRIPT = /\.(js|mjs|py|yxjs|yxpy)$/i;

export const help = `yingxia bundle <folder> [-o <tvbox.json>] [--name <name>] [--recursive]

Writes one subscription that points at every local spider in a folder, so a folder of sources can be opened as a
single subscription instead of one source at a time. Scripts are kept where they are; the subscription only refers
to them. Works with \`yingxia serve <folder>\`: serve the folder and add the resulting address in Yingxia.

  -o, --output <file>   where to write (default: <folder>/tvbox.json)
  --name <name>         the subscription's display name
  --recursive           include spiders in subfolders as well

JavaScript (.js/.mjs), Python (.py) and private (.yxjs/.yxpy) scripts become type 3 sources. JAR spiders need a
class name and are left out. Files with the same name get distinct source keys. The output is not overwritten:
use -o if a subscription already sits in the folder.`;

function collect(folder, recursive, output) {
    const found = [];
    const walk = dir => {
        for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
            if (entry.name.startsWith('.')) continue;
            const file = path.join(dir, entry.name);
            if (entry.isDirectory()) { if (recursive) walk(file); continue; }
            if (!entry.isFile() || !SCRIPT.test(entry.name) || path.resolve(file) === output) continue;
            found.push(file);
        }
    };
    walk(folder);
    return found.sort((a, b) => a.localeCompare(b));
}

export default function bundle(argv) {
    const { options, positional } = parse(argv, { boolean: ['recursive'], value: ['output', 'name'], alias: { o: 'output' } });
    if (positional.length !== 1) throw new Error('name one folder (yingxia bundle --help)');
    const folder = path.resolve(positional[0]);
    if (!fs.existsSync(folder) || !fs.statSync(folder).isDirectory()) throw new Error(`not a folder: ${positional[0]}`);
    const output = options.output ? path.resolve(options.output) : path.join(folder, 'tvbox.json');
    if (fs.existsSync(output)) throw new Error(`${output} already exists; use -o to choose another name`);
    const files = collect(folder, options.recursive, output);
    if (!files.length) throw new Error(`no .js/.mjs/.py/.yxjs/.yxpy files in ${folder}`);

    const used = new Map(), taken = new Set(), sites = [];
    for (const file of files) {
        const site = singleSiteConfig(file).sites[0];
        // Relative to the subscription file, which is where the app resolves "./" from (-o may put it elsewhere).
        const relative = path.relative(path.dirname(output), file).split(path.sep).join('/');
        const encoded = relative.split('/').map(part => part === '..' ? part : encodeURIComponent(part)).join('/');
        site.api = encoded.startsWith('../') ? encoded : './' + encoded;
        const base = site.key, seen = (used.get(base) ?? 0) + 1;
        used.set(base, seen);
        if (seen > 1 || taken.has(base)) {
            // A generated key can collide with a real file's key (a.py -> a-py-2 beside a-py-2.js),
            // in either order, so keep incrementing until the final key is unused.
            const suffix = path.extname(file).slice(1).toLowerCase();
            let number = Math.max(seen, 2);
            while (taken.has(`${base}-${suffix}-${number}`)) number++;
            site.key = `${base}-${suffix}-${number}`;
            site.name = `${site.name} (${suffix} ${number})`;
        }
        taken.add(site.key);
        sites.push(site);
    }
    const config = { ...(options.name ? { name: options.name } : {}), sites };
    fs.mkdirSync(path.dirname(output), { recursive: true });
    fs.writeFileSync(output, JSON.stringify(config, null, 2) + '\n');
    out(bold(output) + dim(` · ${sites.length} sources`));
    for (const site of sites) out(`  ${site.key}: ${site.api}`);
    err(dim(`Serve ${folder} with \`yingxia serve\` and add its address in Yingxia.`));
    return 0;
}
