#!/usr/bin/env node
import { main } from '../src/cli.mjs';
import { cleanup } from '../src/session.mjs';

// Exit as soon as the command is done: idle keep-alive sockets and finished hosts must not hold the terminal.
const finish = code => { cleanup(); process.stdout.write('', () => process.stderr.write('', () => process.exit(code))); };
main(process.argv.slice(2)).then(code => finish(code ?? 0), error => {
    process.stderr.write(`yingxia: ${error?.stack && process.env.YINGXIA_DEBUG ? error.stack : error?.message ?? error}\n`);
    finish(1);
});
for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, () => finish(130));
