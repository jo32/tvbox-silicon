import { parse } from '../args.mjs';
import { openSubscription } from '../local.mjs';
import { kindOf, sniffSites } from '../subscription.mjs';
import { supportOn } from '../device/support.mjs';
import { bold, dim, yellow, out } from '../log.mjs';
import { redact } from '../fetch.mjs';

export const help = `yingxia sites <subscription> [--json]

Lists every source with the runtime the app picks for it and whether it runs on Mac, iPhone/iPad and Apple TV.`;

export default async function sites(argv) {
    const { options, positional } = parse(argv, { boolean: ['json'], maxPositional: 1 });
    const sub = await openSubscription(positional[0]);
    await sniffSites(sub.config.sites, sub.origin);
    const rows = sub.config.sites.map(site => ({ key: site.key, name: site.name, type: site.type, runtime: kindOf(site),
        mac: supportOn(site, 'mac'), iphone: supportOn(site, 'iphone'), tv: supportOn(site, 'tv') }));
    if (options.json) { out(JSON.stringify(rows, null, 2)); return 0; }
    out(bold(`${rows.length} sources`) + dim(` in ${redact(sub.origin)}`));
    for (const row of rows) {
        const flags = ['mac', 'iphone', 'tv'].map(d => row[d] === true ? d : yellow(`no ${d}`)).join(' ');
        out(`  ${String(row.key).padEnd(24)} ${String(row.runtime).padEnd(10)} ${flags}  ${dim(row.name ?? '')}`);
    }
    return 0;
}
