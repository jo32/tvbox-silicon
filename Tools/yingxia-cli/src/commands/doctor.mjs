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

export default async function doctor(argv) {
    const { options } = parse(argv, { boolean: ['json'], maxPositional: 0 });
    const L = layout(), info = manifest();
    const checks = {
        node: await run(L.node, ['--version']),
        python: await run(L.python, ['-I', '-c', 'import sys; sys.path[:0]=[sys.argv[1], sys.argv[1]+"/site-packages"]; import requests, lxml, bs4, Crypto; print("Python", sys.version.split()[0], "+ spider libraries")', L.pythonHost]),
        java: await run(L.java, ['-version']),
        quickjs: helperPath() ? { ok: true, text: path.basename(helperPath()) + ' (the app\'s QuickJS-ng 0.17)' } : { ok: false, text: 'missing' },
        hosts: { ok: ['host.mjs'].every(f => fs.existsSync(path.join(L.scriptHost, f))) && fs.existsSync(path.join(L.pythonHost, 'host.py')) && fs.existsSync(path.join(L.javaHost, 'host.jar')), text: L.kind },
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
