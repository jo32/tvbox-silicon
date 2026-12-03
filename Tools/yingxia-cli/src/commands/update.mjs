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
import { fetchBytes } from '../fetch.mjs';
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

export default async function update(argv) {
    const { options } = parse(argv, { boolean: ['check'] });
    const releases = JSON.parse((await fetchBytes(`https://api.github.com/repos/${REPO}/releases?per_page=50`, { headers: { Accept: 'application/vnd.github+json' } })).data);
    const cli = releases.filter(r => r.tag_name.startsWith('cli-v') && !r.draft && (options.version || !r.prerelease));
    const release = options.version ? cli.find(r => r.tag_name === `cli-v${options.version}`) : cli[0];
    if (!release) throw new Error(options.version ? `no release cli-v${options.version}` : 'no CLI release found');
    const latest = release.tag_name.slice('cli-v'.length);
    if (!options.version && !newer(latest, version)) { out(green(`yingxia ${version} is up to date`)); return 0; }
    out(`${bold(latest)} is available ${dim(`(you have ${version})`)}`);
    if (options.check) return 0;
    const L = layout();
    const versions = path.dirname(L.root), home = path.dirname(versions);
    if (L.kind !== 'bundle' || path.basename(versions) !== 'versions') throw new Error(`this copy was not installed by the installer (${L.root}); download the release by hand`);
    const name = platformAsset(latest);
    const asset = release.assets.find(a => a.name === name), sums = release.assets.find(a => a.name === 'SHA256SUMS.txt');
    if (!asset || !sums) throw new Error(`the release has no ${name}`);
    const expected = (await fetchBytes(sums.browser_download_url)).data.toString().split('\n').find(l => l.trim().endsWith(name))?.split(/\s+/)[0];
    out(dim(`downloading ${name} (${Math.round(asset.size / 1048576)} MB)`));
    const { data } = await fetchBytes(asset.browser_download_url, { timeout: 600000 });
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
