import { bold, dim, out } from './log.mjs';
import { readFileSync } from 'node:fs';
import { cliRoot } from './paths.mjs';
import path from 'node:path';

export const version = JSON.parse(readFileSync(path.join(cliRoot, 'package.json'), 'utf8')).version;

const COMMANDS = {
    run: ['Call one spider method and print the answer', () => import('./commands/run.mjs')],
    check: ['Test every source: home → category → detail → play → media', () => import('./commands/check.mjs')],
    sites: ['List the sources of a subscription and how the app runs them', () => import('./commands/sites.mjs')],
| `yingxia ext <sub>` | View or edit the `ext` settings a spider keeps in a subscription. `--site`, `--json`, `--set key=value`, `--unset`, `-o`; values masked unless `--show`. |
    bundle: ['Turn a folder of local spiders into one subscription', () => import('./commands/bundle.mjs')],
    serve: ['Serve a folder to Yingxia on your phone or TV, with live logs', () => import('./commands/serve.mjs')],
    init: ['Start a new source from a template', () => import('./commands/init.mjs')],
    lint: ['Check a subscription for mistakes the app rejects', () => import('./commands/lint.mjs')],
    encrypt: ['Encrypt sources into private scripts only Yingxia runs', () => import('./commands/encrypt.mjs')],
    doctor: ['Show the bundled runtimes and check that they start', () => import('./commands/doctor.mjs')],
    update: ['Update the CLI to the latest GitHub release', () => import('./commands/update.mjs')],
};

export function usage() {
    out(`${bold('yingxia')} ${version} — develop TVBox sources with the runtimes Yingxia uses

${bold('Usage:')} yingxia <command> [options]

${Object.entries(COMMANDS).map(([name, [text]]) => `  ${name.padEnd(8)} ${text}`).join('\n')}

${bold('Devices')} (--device, for run and check):
  mac      the Mac app's runtimes: Node, CPython, Java (default; same on Windows and Linux)
  iphone   what iPhone and iPad run: QuickJS for JavaScript, the iOS Python set, nodejs-mobile for CatPaw,
           the Apple JAR runtime (exact on a Mac with the SourceSweep simulator app, emulated elsewhere)
  tv       Apple TV: like iphone; CatPaw bundles do not run

${dim('yingxia <command> --help shows the options of a command.')}`);
}

export async function main(argv) {
    const [name, ...rest] = argv;
    if (!name || name === 'help' || name === '--help' || name === '-h') { usage(); return 0; }
    if (name === '--version' || name === '-v' || name === 'version') { out(version); return 0; }
    const command = COMMANDS[name];
    if (!command) { usage(); throw new Error(`unknown command: ${name}`); }
    const module = await command[1]();
    if (rest.includes('--help') || rest.includes('-h')) { out(module.help); return 0; }
    return module.default(rest);
}
