import fs from 'node:fs';
import path from 'node:path';
import { parse } from '../args.mjs';
import { openSubscription } from '../local.mjs';
import { selectSites, spiderURL, sniffSites, kindOf } from '../subscription.mjs';
import { checkSite } from '../pipeline.mjs';
import { checkComicSource } from '../comic.mjs';
import { supportOn } from '../device/support.mjs';
import { sandboxKind } from '../sandbox.mjs';
import { callTimeout, device, sandboxMode, warnUnsandboxed } from './common.mjs';
import { bold, dim, green, red, yellow, out, err } from '../log.mjs';
import { readReport, compareReports, describe } from '../check-compare.mjs';

export const help = `yingxia check [subscription|spider file] [options]
       yingxia check --compare <before> <after> [--json]

Runs each source the way a viewer uses it: home → category → search → detail → play → the first bytes of the
media. It plays the first episode of each line (up to 3) and lists each line's verdict; a source passes when any
line plays. When home or category already has videos it still searches once with the first keyword: a failed
search is only a warning, never a failed source. A Venera comic source (class X extends ComicSource) instead runs
load → explore → category → details → the first image's bytes → settings. Exit code 0 when every checked source passes.

Options:
  --device mac|iphone|tv       which app's runtimes to check against (default mac)
  --site <key>                 only this source (repeatable; every key must exist in the subscription)
  --only <text>                only sources whose entry contains the text (repeatable)
  --runtime js|python|jar|catpaw|api|comic  only sources of this runtime (repeatable)
  --workers <n>                sources checked at once (default 4; 1 for the iPhone simulator; --jobs is an alias)
  --timeout <seconds>          per call (default 60; the iPhone's Apple runtime gets 240)
  --keyword <text>             search keyword (repeatable; default 爱, 我的): search-only sources try each in turn,
                               the others search once with the first
  --output <dir>               write results.json and each call's log there
  --json                       print results as JSON (one object per source)
  --summary                    print a machine-readable summary (counts, failed stages, seconds)
  --verbose                    print each stage as it passes
  --exact                      iPhone JAR/Python sources on the app's real Apple runtime in an iOS simulator (macOS + Xcode)
  --simulator <udid|name>      which booted simulator --exact uses
  --sandbox auto|on|off        run spiders in a sandbox (auto: when the OS has one)
  --compare <before> <after>   compare two reports already written (results.json, an --output folder or saved
                               --json output) without asking any source again: sources added or gone, now
                               failing, now passing, failing at another stage. Exit code 1 when a source that
                               passed before fails now

With --json each result has an explicit verdict (PASS / FAIL / SNIF) and stage (where a failed source stopped).
--summary adds verdict / stage to the same rows and wraps them with a summary block:
{ summary: { total, passed, failed, partial, searchFailed, seconds, failedStages, exitCode }, results: [...] }.
seconds is the slowest source, not wall-clock time (sources run together); exitCode is what the command returns.`;

const RUNTIME = { js: 'javascript', javascript: 'javascript', py: 'python', python: 'python', jar: 'jar', catpaw: 'catpaw', api: 'api', comic: 'comic' };

export default async function check(argv) {
    const { options, positional } = parse(argv, { boolean: ['json', 'summary', 'verbose', 'exact'], repeat: ['site', 'only', 'runtime', 'keyword'], value: ['device', 'workers', 'output', 'simulator', 'sandbox', 'api', 'ext', 'timeout', 'compare'], alias: { v: 'verbose', jobs: 'workers' }, maxPositional: 1 });
    if (options.compare !== undefined) return compare(options, positional);
    const dev = device(options), sandbox = sandboxMode(options);
    const workers = Number(options.workers ?? (dev === 'mac' ? 4 : 2));
    if (!Number.isSafeInteger(workers) || workers < 1) throw new Error('--workers must be a positive safe integer');
    const timeout = callTimeout(options);
    const sub = await openSubscription(positional[0], { api: options.api, ext: options.ext });
    const runtimes = (options.runtime ?? []).map(r => { if (!RUNTIME[r]) throw new Error(`unknown runtime ${r}`); return RUNTIME[r]; });
    const keys = options.site ?? [];
    if (keys.length) {
        const available = new Set(sub.config.sites.map(site => site.key));
        for (const key of keys) {
            if (!available.has(key)) throw new Error(`unknown --site key: ${JSON.stringify(key)}`);
        }
    }
    const sites = selectSites(sub.config, { only: options.only ?? [], keys });
    await sniffSites(sites, sub.origin);
    const chosen = runtimes.length ? selectSites({ sites }, { runtimes }) : sites;
    if (!chosen.length) throw new Error('no source matches');
    if (!options.json && !options.summary) {
        out(bold(`Checking ${chosen.length} source${chosen.length === 1 ? '' : 's'}`) + dim(` · device ${dev} · ${workers} at a time`));
        warnUnsandboxed(sandboxKind(), sandbox);
    }
    const context = { origin: sub.origin, jar: spiderURL(sub.config, sub.origin), device: dev, sandbox, keywords: options.keyword, exact: options.simulator ?? (options.exact ? true : undefined),
        timeout, probeSniffPage: true };
    const results = new Array(chosen.length);
    let next = 0;
    await Promise.all(Array.from({ length: Math.min(workers, chosen.length) }, async () => {
        while (next < chosen.length) {
            const index = next++, site = chosen[index];
            const support = supportOn(site, dev);
            let record;
            if (support !== true) record = { key: site.key, name: site.name, type: site.type, ok: false, failed: 'support', error: support, stages: {}, calls: [], seconds: 0 };
            else if (kindOf(site) === 'comic') record = await checkComicSource(site, context, { onStage: options.verbose && !options.json ? (stage, text) => err(dim(`  ${site.key}: ${stage}: ${text}`)) : undefined });
            else record = await checkSite(site, context, { onStage: options.verbose && !options.json ? (stage, text) => err(dim(`  ${site.key}: ${stage}: ${text}`)) : undefined });
            results[index] = record;
            if (!options.json && !options.summary) report(record, options.verbose);
        }
    }));
    const rows = results.map(({ calls, ...r }) => ({
        verdict: r.partial === true ? 'SNIF' : r.ok ? 'PASS' : 'FAIL',
        stage: r.ok ? null : (r.failed ?? null),
        // Which app's runtimes it was checked against, so --compare can tell a Mac run from an iPhone one.
        device: dev,
        ...r,
    }));
    if (options.output) writeEvidence(options.output, sub, results, rows);
    const passed = results.filter(r => r.ok === true && r.partial !== true).length, sniffed = results.filter(r => r.partial === true).length;
    const searchFailed = results.filter(r => r.search?.ok === false).length;
    const exitCode = passed + sniffed === results.length ? 0 : 1;
    if (options.summary) {
        const failedStages = {};
        for (const r of results) if (r.ok !== true) failedStages[r.failed ?? 'unknown'] = (failedStages[r.failed ?? 'unknown'] ?? 0) + 1;
        const summary = {
            total: results.length, passed, failed: results.length - passed - sniffed, partial: sniffed,
            searchFailed, seconds: results.reduce((max, r) => Math.max(max, r.seconds ?? 0), 0),
            failedStages, exitCode,
        };
        out(JSON.stringify(options.json ? { summary, results: rows } : { summary }, null, 2));
    } else if (options.json) out(JSON.stringify(rows, null, 2));
    else {
        out('');
        out((exitCode === 0 ? green : passed ? yellow : red)(`${passed}/${results.length} sources passed the full pipeline`)
            + (sniffed ? yellow(`, ${sniffed} more up to play (they need the app's web sniffer)`) : '')
            + (searchFailed ? yellow(` · search failed on ${searchFailed} (a warning)`) : '') + (options.output ? dim(` · details in ${options.output}`) : ''));
    }
    return exitCode;
}

// --compare: reads the two reports and says what changed, source by source. Nothing is fetched or run.
function compare(options, positional) {
    const others = ['site', 'only', 'runtime', 'keyword', 'device', 'workers', 'output', 'simulator', 'sandbox', 'api', 'ext', 'timeout', 'summary', 'verbose', 'exact']
        .filter(name => options[name] !== undefined);
    if (others.length) throw new Error(`--compare only reads two reports; it doesn't take --${others[0]}`);
    if (positional.length !== 1) throw new Error('--compare needs two reports: --compare <before> <after>');
    const before = options.compare, after = positional[0];
    const result = compareReports(readReport(before), readReport(after));
    const exitCode = result.summary.failing ? 1 : 0;
    if (options.json) { out(JSON.stringify({ ...result, exitCode }, null, 2)); return exitCode; }
    const { summary } = result;
    out(bold(`Compared ${summary.before} → ${summary.after} sources`) + dim(` · before ${before} · after ${after}`));
    const marks = { failing: red('FAIL '), passing: green('PASS '), stage: yellow('STAGE'), verdict: yellow('SNIF '), added: dim('NEW  '), gone: dim('GONE ') };
    for (const change of result.changes) {
        const label = String(change.name).slice(0, 24).padEnd(24) + (change.device ? dim(` (${change.device})`) : '');
        const text = change.kind === 'added' ? `new · ${describe(change.after)}`
            : change.kind === 'gone' ? `gone · was ${describe(change.before)}`
            : `${describe(change.before)} → ${describe(change.after)}`;
        out(`${marks[change.kind]} ${label} ${text}`);
    }
    out('');
    const parts = [`${summary.failing} now failing`, `${summary.passing} now passing`, `${summary.stage} failing at another stage`];
    if (summary.verdict) parts.push(`${summary.verdict} between PASS and SNIF`);
    parts.push(`${summary.added} new`, `${summary.gone} gone`, `${summary.unchanged} unchanged`);
    out((summary.failing ? red : green)(parts.join(' · ')));
    return exitCode;
}

function report(r, verbose) {
    const label = String(r.name ?? r.key).slice(0, 24).padEnd(24);
    if (r.partial === true) out(`${yellow('SNIF')} ${label} ${dim(`${r.kind ?? ''} ${r.seconds}s · play needs the app's web sniffer (${r.sniff})${r.sniffProbe ? ` · ${r.sniffProbe} (a hint only, not proof it plays)` : ''}`)}`);
    else if (r.ok) out(`${green('PASS')} ${label} ${dim(`${r.kind ?? ''} ${r.seconds}s · ${r.media ?? ''}`)}`);
    else {
        out(`${red('FAIL')} ${label} ${dim(`[${r.failed}]`)} ${String(r.error).slice(0, 140)}`);
        for (const line of (r.diag ?? []).filter(l => verbose || !l.startsWith('TAIL|')).slice(0, verbose ? 20 : 3)) out(dim(`       ${line}`));
    }
    // Warnings never change the verdict: a search that failed on a source whose home page works (#4980).
    for (const warning of r.warnings ?? []) out(yellow(`       warning: ${String(warning).slice(0, 140)}`));
    // One verdict per line (flag) when a source has several, so a dead line shows next to the ones that play (#4735).
    if (r.lines?.length > 1 || (verbose && r.lines?.length)) {
        const mark = l => l.ok ? (l.partial ? yellow('?') : green('✓')) : red('✗');
        out(dim(`       lines: ${r.lines.map(l => `${mark(l)} ${l.flag || 'default'} ${String(l.media ?? l.sniff ?? l.error ?? '').slice(0, 48)}`).join(' · ')}`));
    }
}

function writeEvidence(dir, sub, results, rows) {
    fs.mkdirSync(dir, { recursive: true });
    fs.writeFileSync(path.join(dir, 'subscription.json'), sub.raw);
    fs.writeFileSync(path.join(dir, 'results.json'), JSON.stringify(rows, null, 1));
    for (const [index, r] of results.entries()) {
        // Keep sanitized keys distinct and leave room for the index in the directory name.
        const folder = path.join(dir, 'evidence', `${index + 1}-${String(r.key).replace(/[^\w.-]/g, '_').slice(0, 200)}`);
        (r.calls ?? []).forEach((c, i) => {
            fs.mkdirSync(folder, { recursive: true });
            const prefix = path.join(folder, `${i + 1}-${c.stage}`);
            fs.writeFileSync(prefix + '.params.json', JSON.stringify(c.params, null, 1));
            fs.writeFileSync(prefix + '.log', c.log ?? '');
            if (c.error) fs.writeFileSync(prefix + '.error.txt', c.error);
            else fs.rmSync(prefix + '.error.txt', { force: true });
        });
    }
}
