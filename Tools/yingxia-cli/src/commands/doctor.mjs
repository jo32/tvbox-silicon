import fs from 'node:fs';
import path from 'node:path';
import { execFile } from 'node:child_process';
import { parse } from '../args.mjs';
import { layout, manifest, dataDir } from '../paths.mjs';
import { sandboxKind } from '../sandbox.mjs';
import { helperPath } from '../device/quickjs.mjs';
import { findSimulator } from '../device/apple.mjs';
import { version } from '../cli.mjs';
import { bold, dim, green, red, yellow, out } from '../log.mjs';

export const help = `yingxia doctor [--json]

Shows where the bundled runtimes are and checks that each one starts.`;

function run(file, args) {
    return new Promise(resolve => {
        if (!file || !fs.existsSync(file)) return resolve({ ok: false, text: 'missing' });
        execFile(file, args, { timeout: 20000, windowsHide: true }, (error, stdout, stderr) => {
            const text = (stdout + stderr).trim().split('\n')[0];
            resolve(error && !text ? { ok: false, text: error.message } : { ok: !error, text });
        });
    });
}

// Everything a host needs beside its entry point, as package.sh stages it (and paths.mjs assembles a
// checkout): a bundle missing any of these passes a check of the three entry files and then fails at
// run time, one source at a time. Answers the missing ones by their place in the bundle; a file that
// is there but empty counts as missing, as does a folder with nothing in it. The one exception is
// python/base/__init__.py, a package marker that is empty by design: only its absence counts.
export function missingHostAssets(L, platform = process.platform) {
    const files = [
        ['script/host.mjs', path.join(L.scriptHost, 'host.mjs')],
        ['python/host.py', path.join(L.pythonHost, 'host.py')],
        ['python/cancellation.py', path.join(L.pythonHost, 'cancellation.py')],
        ...['spider.py', 'proxy_children.py', 'music.py', 'music_client.py', 'music_helpers.py']
            .map(name => [`python/base/${name}`, path.join(L.pythonHost, 'base', name)]),
        ['java/host.jar', path.join(L.javaHost, 'host.jar')],
        ...(L.nodeHost ? ['main.mjs', 'agents.mjs', 'operations.mjs', 'worker.mjs']
            .map(name => [`node/${name}`, path.join(L.nodeHost, name)]) : []),
        ...(L.quickjs ? [
            ['quickjs/tvbox/prelude.js', path.join(L.quickjs, 'tvbox', 'prelude.js')],
            // The Venera runtime a comic source check loads first (#9026): the folder being
            // non-empty is not enough when either entry file is the one missing.
            ['quickjs/venera/init.js', path.join(L.quickjs, 'venera', 'init.js')],
            ['quickjs/venera/prelude.js', path.join(L.quickjs, 'venera', 'prelude.js')],
        ] : []),
        // The macOS sandbox profile the script and Python hosts are wrapped with.
        ...(platform === 'darwin' ? [
            ['script/spider.sb', path.join(L.scriptHost, 'spider.sb')],
            ['python/spider.sb', path.join(L.pythonHost, 'spider.sb')],
        ] : []),
    ];
    const folders = [
        ['script/assets/js', path.join(L.scriptHost, 'assets', 'js')],
        ['python/site-packages', path.join(L.pythonHost, 'site-packages')],
        ['java/lib', path.join(L.javaHost, 'lib')],
        ...(L.quickjs ? [
            ['quickjs/js', path.join(L.quickjs, 'js')],
            ['quickjs/venera', path.join(L.quickjs, 'venera')],
        ] : []),
    ];
    const missing = [];
    if (!fs.existsSync(path.join(L.pythonHost, 'base', '__init__.py'))) missing.push('python/base/__init__.py');
    for (const [name, file] of files) {
        let size = 0;
        try { size = fs.statSync(file).size; } catch { }
        if (!size) missing.push(name);
    }
    for (const [name, folder] of folders) {
        let entries = 0;
        try { entries = fs.readdirSync(folder).length; } catch { }
        if (!entries) missing.push(name + '/');
    }
    return missing;
}

export default async function doctor(argv) {
    const { options } = parse(argv, { boolean: ['json'], maxPositional: 0 });
    const L = layout(), info = manifest();
    const checks = {
        node: await run(L.node, ['--version']),
        python: await run(L.python, ['-I', '-c', 'import sys; sys.path[:0]=[sys.argv[1], sys.argv[1]+"/site-packages"]; import requests, lxml, bs4, Crypto; print("Python", sys.version.split()[0], "+ spider libraries")', L.pythonHost]),
        java: await run(L.java, ['-version']),
        quickjs: helperPath() ? { ok: true, text: path.basename(helperPath()) + ' (the app\'s QuickJS-ng 0.17)' } : { ok: false, text: 'missing' },
        hosts: (() => {
            const missing = missingHostAssets(L);
            const shown = missing.slice(0, 8).join(', ') + (missing.length > 8 ? `, +${missing.length - 8} more` : '');
            return { ok: !missing.length, text: missing.length ? `missing ${shown}` : L.kind, missing };
        })(),
    };
    const sandbox = sandboxKind();
    const simulator = process.platform === 'darwin' ? findSimulator() : null;
    const ok = Object.values(checks).every(c => c.ok);
    if (options.json) { out(JSON.stringify({ version, layout: L, manifest: info, checks, sandbox, simulator: simulator?.name ?? null, data: dataDir() }, null, 2)); return ok ? 0 : 1; }
    out(bold(`yingxia ${version}`) + dim(` · ${L.kind} at ${L.root}`));
    if (info) out(dim(`hosts from Yingxia ${info.app ?? '?'} (${info.commit ?? '?'}), built ${info.built ?? '?'}`));
    const row = (name, check, note = '') => out(`  ${check.ok ? green('✓') : red('✗')} ${name.padEnd(9)} ${check.text}${note ? dim('  ' + note) : ''}`);
    row('Node', checks.node, 'JavaScript and CatPaw sources (Mac/Windows/Linux); CatPaw on iPhone with --jitless');
    row('Python', checks.python, 'Python sources');
    row('Java', checks.java, 'JAR sources');
    row('QuickJS', checks.quickjs, 'JavaScript sources with --device iphone|tv');
    row('Hosts', checks.hosts);
    out(`  ${sandbox ? green('✓') : yellow('!')} Sandbox   ${sandbox ?? (process.platform === 'linux' ? 'none (install bubblewrap)' : 'none on Windows')}`);
    if (process.platform === 'darwin') out(`  ${simulator ? green('✓') : dim('·')} Simulator ${simulator ? `${simulator.name} has SourceSweep: --exact available` : dim('no booted simulator with SourceSweep (optional, for --exact)')}`);
    out(dim(`  data      ${dataDir()}`));
    return ok ? 0 : 1;
}
