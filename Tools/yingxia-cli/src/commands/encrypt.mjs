import fs from 'node:fs';
import path from 'node:path';
import { parse } from '../args.mjs';
import { DEFAULT_KEY, PUBLIC_KEYS, header, languageOf, seal } from '../private-script.mjs';
import { bold, dim, yellow, out, err } from '../log.mjs';

export const help = `yingxia encrypt <file.py|file.js>... [-o <out>] [--key ${DEFAULT_KEY}] [--check]

Encrypts Python and JavaScript sources into Yingxia private scripts: name.py becomes name.yxpy and name.js
becomes name.yxjs. Only the Yingxia app opens them, so they can't be read or run in other players.
Point the source's "api" at the new file; nothing else in the subscription changes.

  -o, --output <file>   where to write (one input only; default: next to the input)
  --key <id>            the key to encrypt for: ${Object.keys(PUBLIC_KEYS).join(', ')} (default ${DEFAULT_KEY}; dev opens
                        only in debug builds of the app)
  --check               show what private scripts hold (language, key) without encrypting

Keep your original file: a private script can't be turned back into it.
Test the plain file first (yingxia run, yingxia check): the CLI can't run private scripts.
The format is in Docs/PRIVATE_SCRIPTS.md.`;

export default async function encrypt(argv) {
    const { options, positional } = parse(argv, { boolean: ['check'], value: ['output', 'key'], alias: { o: 'output' } });
    if (!positional.length) throw new Error('name the files to encrypt (yingxia encrypt --help)');
    if (options.output && positional.length > 1) throw new Error('--output works with one file');
    const keyId = options.key ?? DEFAULT_KEY;
    if (!PUBLIC_KEYS[keyId]) throw new Error(`unknown key ${keyId}; use one of ${Object.keys(PUBLIC_KEYS).join(', ')}`);
    for (const file of positional) {
        const text = fs.readFileSync(file, 'utf8');
        const sealed = header(text);
        if (options.check) {
            out(sealed ? `${file}: private ${sealed.language === 'py' ? 'Python' : 'JavaScript'} script, key ${sealed.keyId}` : `${file}: not a private script`);
            continue;
        }
        if (sealed) throw new Error(`${file} is already a private script`);
        const language = languageOf(file);
        if (!language) throw new Error(`${file}: name a .py or .js file`);
        if (!text.trim()) throw new Error(`${file} is empty`);
        const target = options.output ?? file.replace(/\.(py|m?js)$/i, '') + (language === 'py' ? '.yxpy' : '.yxjs');
        if (path.resolve(target) === path.resolve(file)) throw new Error('the output would replace the original');
        const result = seal(text, { language, keyId });
        fs.writeFileSync(target, result);
        out(`${bold(target)} ${dim(`${language === 'py' ? 'Python' : 'JavaScript'} · key ${keyId} · ${(result.length / 1024).toFixed(1)} KB`)}`);
    }
    if (!options.check) {
        if (keyId === 'dev') err(yellow('note: dev scripts open only in debug builds of Yingxia; use the default key for your users.'));
        err(dim('Keep the original files: private scripts can\'t be turned back into them.'));
    }
    return 0;
}
