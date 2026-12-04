// Spider processes run code from the internet. macOS: the app's own Seatbelt profile (Runtime/sandbox/spider.sb,
// parameters as in Sources/TVCore/SpiderSandbox.swift). Linux: bubblewrap when installed (home hidden, network kept).
// Windows: no sandbox; `doctor` and `check` say so.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';

function canonical(file) {
    try { return fs.realpathSync.native(file); } catch {
        const parent = path.dirname(file);
        return parent === file ? file : path.join(canonical(parent), path.basename(file));
    }
}

let bwrap;
function findBwrap() {
    if (bwrap !== undefined) return bwrap;
    try { bwrap = execFileSync('sh', ['-c', 'command -v bwrap'], { encoding: 'utf8' }).trim() || null; } catch { bwrap = null; }
    return bwrap;
}

export function sandboxKind() {
    if (process.platform === 'darwin' && fs.existsSync('/usr/bin/sandbox-exec')) return 'seatbelt';
    if (process.platform === 'linux' && findBwrap()) return 'bubblewrap';
    return null;
}

// Returns [command, args] for a host process. `resources`: the folder holding the interpreter and host.
export function wrap(command, args, { mode = 'auto', resources, profileFile, cacheRoot, job, profile }) {
    if (mode === 'off' || mode === false) return [command, args];
    const kind = sandboxKind();
    if (!kind) {
        if (mode === 'on' || mode === true) throw new Error(`no sandbox is available on ${process.platform}${process.platform === 'linux' ? ' (install bubblewrap)' : ''}; run with --sandbox off to continue without one`);
        return [command, args];
    }
    if (kind === 'seatbelt') {
        if (!profileFile || !fs.existsSync(profileFile)) {
            if (mode === 'on' || mode === true) throw new Error('spider.sb is missing from the bundle');
            return [command, args];
        }
        const accounts = path.join(cacheRoot, 'no-accounts.json');
        const extra = path.basename(command) === 'java' ? ['-Djava.net.preferIPv4Stack=true'] : [];
        return ['/usr/bin/sandbox-exec', ['-f', profileFile,
            '-D', `RESOURCES=${canonical(resources)}`, '-D', `CACHE_ROOT=${canonical(cacheRoot)}`, '-D', `JOB=${canonical(job)}`,
            '-D', `PROFILE=${canonical(profile)}`, '-D', `ACCOUNTS=${canonical(accounts)}`, '-D', `HOME=${canonical(os.homedir())}`,
            '--', canonical(command), ...extra, ...args]];
    }
    const home = os.homedir();
    const binds = ['--ro-bind', '/', '/', '--dev', '/dev', '--proc', '/proc', '--tmpfs', '/tmp'];
    if (home && home !== '/') binds.push('--tmpfs', home);
    binds.push('--ro-bind', resources, resources, '--bind', cacheRoot, cacheRoot);
    return [findBwrap(), [...binds, '--unshare-all', '--share-net', '--die-with-parent', '--new-session', '--', command, ...args]];
}
