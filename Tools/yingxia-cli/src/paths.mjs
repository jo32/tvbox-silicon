// Where the runtimes are. Two layouts:
//  - a release bundle: <root>/cli (this package), <root>/runtime/{node,python,jre}, <root>/hosts/{script,python,java,node,quickjs}
//  - a tvbox-silicon checkout (development): Tools/yingxia-cli plus build/{ScriptHost,PythonHost,JavaHost}
//    made by Scripts/build-*-host.sh, and Runtime/ + Sources/TVCore/ScriptAssets for the iPhone hosts.
// YINGXIA_HOME overrides the bundle root.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
export const cliRoot = path.resolve(here, '..');
const windows = process.platform === 'win32';
const exe = name => windows ? name + '.exe' : name;

// Canonical paths: the macOS sandbox matches real paths, so a symlinked host folder would be unreadable.
const real = file => { try { return fs.realpathSync.native(file); } catch { return file; } };
function first(...candidates) { const found = candidates.find(file => file && fs.existsSync(file)); return found && real(found); }

function bundleLayout(root) {
    const runtime = path.join(root, 'runtime'), hosts = path.join(root, 'hosts');
    return {
        kind: 'bundle', root,
        node: first(path.join(runtime, 'node', 'bin', 'node'), path.join(runtime, 'node', 'node.exe')) ?? process.execPath,
        python: first(path.join(runtime, 'python', 'bin', 'python3'), path.join(runtime, 'python', 'python.exe')),
        java: first(path.join(runtime, 'jre', 'bin', exe('java'))),
        scriptHost: path.join(hosts, 'script'),
        pythonHost: path.join(hosts, 'python'),
        javaHost: path.join(hosts, 'java'),
        nodeHost: path.join(hosts, 'node'),
        quickjs: path.join(hosts, 'quickjs'),
        manifest: path.join(root, 'manifest.json'),
        resources: root,
    };
}

// In a checkout the hosts come from Runtime/ as they are now (build/ copies go stale between Scripts/build-*-host.sh
// runs), assembled in build/yingxia-cli/hosts; only the interpreters, site-packages and host.jar come from build/.
function syncFile(from, to) {
    try { const a = fs.statSync(from), b = fs.statSync(to); if (a.size === b.size && a.mtimeMs <= b.mtimeMs) return; } catch { }
    fs.mkdirSync(path.dirname(to), { recursive: true });
    fs.copyFileSync(from, to);
}
function syncTree(from, to) {
    if (!fs.existsSync(from)) return;
    for (const entry of fs.readdirSync(from, { withFileTypes: true })) {
        if (entry.name === '__pycache__' || entry.name.startsWith('.')) continue;
        const a = path.join(from, entry.name), b = path.join(to, entry.name);
        if (entry.isDirectory()) syncTree(a, b); else syncFile(a, b);
    }
}
function link(target, at) {
    try { if (fs.readlinkSync(at) === target) return; fs.rmSync(at, { force: true }); } catch { }
    if (fs.existsSync(target)) fs.symlinkSync(target, at);
}

function checkoutLayout(repo) {
    const build = path.join(repo, 'build'), runtime = path.join(repo, 'Runtime');
    const hosts = path.join(build, 'yingxia-cli', 'hosts');
    const script = path.join(hosts, 'script'), python = path.join(hosts, 'python');
    try {
        syncFile(path.join(runtime, 'ScriptHost', 'host.mjs'), path.join(script, 'host.mjs'));
        syncTree(path.join(repo, 'Sources', 'TVCore', 'ScriptAssets', 'js'), path.join(script, 'assets', 'js'));
        for (const file of ['host.py', 'cancellation.py']) syncFile(path.join(runtime, 'PythonHost', file), path.join(python, file));
        syncTree(path.join(runtime, 'PythonHost', 'base'), path.join(python, 'base'));
        link(real(path.join(build, 'PythonHost', 'site-packages')), path.join(python, 'site-packages'));
        for (const dir of [script, python]) syncFile(path.join(runtime, 'sandbox', 'spider.sb'), path.join(dir, 'spider.sb'));
    } catch (error) { process.stderr.write(`yingxia: could not assemble the checkout's hosts: ${error.message}\n`); }
    const javaHost = real(path.join(build, 'JavaHost'));
    const layout = {
        kind: 'checkout', root: real(repo),
        node: first(path.join(build, 'ScriptHost', 'node')) ?? process.execPath,
        python: first(path.join(build, 'PythonHost', 'python', 'bin', 'python3')),
        java: first(path.join(javaHost, 'jre', 'bin', 'java')),
        scriptHost: real(script), pythonHost: real(python), javaHost,
        nodeHost: real(path.join(runtime, 'NodeHost')),
        quickjs: real(path.join(repo, 'Sources', 'TVCore', 'ScriptAssets')),
        manifest: null,
    };
    // What the macOS sandbox lets hosts read and run: the deepest folder holding all of the above.
    layout.resources = commonFolder([layout.root, layout.node, layout.python, layout.java, layout.pythonHost && real(path.join(layout.pythonHost, 'site-packages'))].filter(Boolean));
    return layout;
}

function commonFolder(paths) {
    // Every path here is a folder (the repo root, interpreter folders), so all of its
    // segments may be common. Treating the first as a file dropped the repo root's last
    // segment and made RESOURCES the repo's parent, readable in full by the sandbox.
    const split = paths.map(p => path.resolve(p).split(path.sep));
    const common = [];
    for (let i = 0; split.every(parts => i < parts.length && parts[i] === split[0][i]); i++) common.push(split[0][i]);
    return common.join(path.sep) || path.sep;
}

let cached;
export function layout() {
    if (cached) return cached;
    const home = process.env.YINGXIA_HOME;
    if (home) return cached = bundleLayout(path.resolve(home));
    const bundle = path.resolve(cliRoot, '..');
    if (fs.existsSync(path.join(bundle, 'hosts'))) return cached = bundleLayout(bundle);
    const repo = path.resolve(cliRoot, '..', '..');
    if (fs.existsSync(path.join(repo, 'Runtime', 'ScriptHost', 'host.mjs'))) return cached = checkoutLayout(repo);
    return cached = bundleLayout(bundle);
}

export function manifest() {
    const file = layout().manifest;
    try { return file ? JSON.parse(fs.readFileSync(file, 'utf8')) : null; } catch { return null; }
}

// Per-user working folder: caches, jobs, evidence. Never inside the bundle (it may be read-only).
export function dataDir() {
    if (process.env.YINGXIA_DATA) return path.resolve(process.env.YINGXIA_DATA);
    if (windows) return path.join(process.env.LOCALAPPDATA || path.join(os.homedir(), 'AppData', 'Local'), 'Yingxia', 'cli');
    if (process.platform === 'darwin') return path.join(os.homedir(), 'Library', 'Caches', 'yingxia-cli');
    return path.join(process.env.XDG_CACHE_HOME || path.join(os.homedir(), '.cache'), 'yingxia-cli');
}

export function ensureDir(dir) { fs.mkdirSync(dir, { recursive: true }); return dir; }
