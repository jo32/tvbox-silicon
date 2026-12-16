// Updates an installed bundle from GitHub Releases. Install layout (install.sh / install.ps1):
//   <home>/versions/<version>/   one bundle per version
//   <home>/bin/yingxia[.cmd]     a shim that starts the current version
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { parse } from '../args.mjs';
import { layout } from '../paths.mjs';
import { version } from '../cli.mjs';
import { fetchBytes, fetchText } from '../fetch.mjs';
import { bold, dim, green, out } from '../log.mjs';

export const REPO = 'jo32/tvbox-silicon';
export const help = `yingxia update [--check] [--version <x.y.z>]

Downloads the newest Yingxia CLI from https://github.com/${REPO}/releases (tags cli-v*), checks its SHA-256 and
switches to it. The previous version stays in versions/ until the next update.`;

export function platformAsset(release) {
    const osName = { darwin: 'macos', linux: 'linux', win32: 'windows' }[process.platform];
    const arch = { arm64: 'arm64', x64: 'x64' }[process.arch];
    const ext = process.platform === 'win32' ? 'zip' : 'tar.gz';
    return `yingxia-${release}-${osName}-${arch}.${ext}`;
}

const newer = (a, b) => { const x = a.split('.').map(Number), y = b.split('.').map(Number); for (let i = 0; i < 3; i++) if ((x[i] ?? 0) !== (y[i] ?? 0)) return (x[i] ?? 0) > (y[i] ?? 0); return false; };

const DOWNLOADS = `https://github.com/${REPO}/releases/download`;

// The newest version, if possible without GitHub's API (60 calls an hour per address, shared by everyone behind it):
// the version on main, once its release is out. Between a version bump on main and its release, the API decides.
export async function latestVersion() {
    try {
        const { version: main } = JSON.parse(await fetchText(`https://raw.githubusercontent.com/${REPO}/main/Tools/yingxia-cli/package.json`));
        await fetchBytes(`${DOWNLOADS}/cli-v${main}/SHA256SUMS.txt`);
        return main;
    } catch { /* not released yet, or raw.githubusercontent.com unreachable */ }
    const releases = JSON.parse(await fetchText(`https://api.github.com/repos/${REPO}/releases?per_page=100`, { headers: { Accept: 'application/vnd.github+json' } }));
    const tag = releases.find(r => r.tag_name.startsWith('cli-v') && !r.draft && !r.prerelease)?.tag_name;
    if (!tag) throw new Error('no CLI release found');
    return tag.slice('cli-v'.length);
}

export default async function update(argv) {
    const { options } = parse(argv, { boolean: ['check'], value: ['version'], maxPositional: 0 });
    const latest = options.version || await latestVersion();
    if (!options.version && !newer(latest, version)) { out(green(`yingxia ${version} is up to date`)); return 0; }
    out(`${bold(latest)} is available ${dim(`(you have ${version})`)}`);
    if (options.check) return 0;
    const L = layout();
    const versions = path.dirname(L.root), home = path.dirname(versions);
    if (L.kind !== 'bundle' || path.basename(versions) !== 'versions') throw new Error(`this copy was not installed by the installer (${L.root}); download the release by hand`);
    const name = platformAsset(latest);
    let sums;
    try { sums = await fetchText(`${DOWNLOADS}/cli-v${latest}/SHA256SUMS.txt`); } catch { throw new Error(`no release cli-v${latest}`); }
    const expected = sums.split('\n').find(l => l.trim().endsWith(name))?.split(/\s+/)[0];
    if (!expected) throw new Error(`the release has no ${name}`);
    out(dim(`downloading ${name}`));
    const { data } = await fetchBytes(`${DOWNLOADS}/cli-v${latest}/${name}`, { timeout: 600000 });
    const actual = crypto.createHash('sha256').update(data).digest('hex');
    if (!expected || actual !== expected) throw new Error(`checksum mismatch for ${name}`);
    const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'yingxia-'));
    const archive = path.join(temp, name);
    fs.writeFileSync(archive, data);
    const target = path.join(versions, latest);
    fs.rmSync(target, { recursive: true, force: true });
    fs.mkdirSync(target, { recursive: true });
    // Archives hold one top folder, yingxia-<version>-<platform>/.
    if (process.platform === 'win32') execFileSync('tar', ['-xf', archive, '-C', target, '--strip-components=1']);
    else execFileSync('tar', ['-xzf', archive, '-C', target, '--strip-components=1']);
    fs.rmSync(temp, { recursive: true, force: true });
    writeShim(home, target);
    for (const old of fs.readdirSync(versions)) if (old !== latest && old !== path.basename(L.root)) fs.rmSync(path.join(versions, old), { recursive: true, force: true });
    out(green(`✓ yingxia ${latest} installed`));
    return 0;
}

export function writeShim(home, target) {
    const bin = path.join(home, 'bin');
    fs.mkdirSync(bin, { recursive: true });
    if (process.platform === 'win32') {
        fs.writeFileSync(path.join(bin, 'yingxia.cmd'), `@echo off\r\n"${path.join(target, 'yingxia.cmd')}" %*\r\n`);
    } else {
        fs.writeFileSync(path.join(bin, 'yingxia'), `#!/bin/sh\nexec "${path.join(target, 'yingxia')}" "$@"\n`, { mode: 0o755 });
    }
}
