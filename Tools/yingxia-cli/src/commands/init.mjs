import fs from 'node:fs';
import path from 'node:path';
import { parse } from '../args.mjs';
import { cliRoot } from '../paths.mjs';
import { bold, cyan, dim, green, out } from '../log.mjs';

export const help = `yingxia init [folder] [--type js|py|api] [--name <name>] [--key <key>]

Creates a folder with a tvbox.json and a starter spider that already passes \`yingxia check\`.`;

export default async function init(argv) {
    const { options, positional } = parse(argv, { value: ['type', 'name', 'key'], maxPositional: 1 });
    const folder = path.resolve(positional[0] ?? '.');
    const type = { javascript: 'js', python: 'py' }[options.type] ?? options.type ?? 'js';
    if (!['js', 'py', 'api'].includes(type)) throw new Error('--type must be js, py or api');
    const key = (options.key ?? path.basename(folder)).replace(/[^\w-]/g, '_') || 'my_site';
    const name = options.name ?? key;
    const values = { key, name: name.replace(/[\r\n\u2028\u2029]/g, ' '), nameJSON: JSON.stringify(name) };
    fs.mkdirSync(folder, { recursive: true });
    const template = path.join(cliRoot, 'templates', type);
    const written = [];
    for (const file of fs.readdirSync(template)) {
        const target = path.join(folder, file === 'site.js' ? `${key}.js` : file === 'site.py' ? `${key}.py` : file);
        if (fs.existsSync(target)) throw new Error(`${target} already exists`);
        // JSON string literals also work in Python; keep the display name on one line in comments.
        const source = fs.readFileSync(path.join(template, file), 'utf8').replace(/{{(key|name|nameJSON)}}/g, (_, field) => values[field]);
        fs.writeFileSync(target, source);
        written.push(path.relative(process.cwd(), target) || target);
    }
    out(green(`Created ${written.join(', ')}`));
    const at = path.relative(process.cwd(), folder) || '.';
    out(`
${bold('Next:')}
  ${cyan(`yingxia run ${path.join(at, 'tvbox.json')} ${key} home`)}         ${dim('call one method')}
  ${cyan(`yingxia check ${path.join(at, 'tvbox.json')}`)}                   ${dim('the whole viewer flow, as on the Mac')}
  ${cyan(`yingxia check ${path.join(at, 'tvbox.json')} --device iphone`)}   ${dim('… as on iPhone')}
  ${cyan(`yingxia serve ${at}`)}                                ${dim('try it in Yingxia on your phone or TV')}`);
    return 0;
}
