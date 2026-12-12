// A small argument parser: `--name value`, `--name=value`, boolean flags and repeated options.
export function parse(argv, spec = {}) {
    const booleans = new Set(spec.boolean ?? []), repeated = new Set(spec.repeat ?? []), aliases = spec.alias ?? {};
    const known = new Set([...booleans, ...repeated, ...(spec.value ?? [])]);
    const options = {}, positional = [];
    for (let i = 0; i < argv.length; i++) {
        const item = argv[i];
        if (item === '--') { positional.push(...argv.slice(i + 1)); break; }
        if (!item.startsWith('-') || item === '-') { positional.push(item); continue; }
        let name = item.replace(/^--?/, ''), value;
        const equals = name.indexOf('=');
        if (equals >= 0) { value = name.slice(equals + 1); name = name.slice(0, equals); }
        name = aliases[name] ?? name;
        if (!known.has(name) && !(name.startsWith('no-') && booleans.has(name.slice(3)))) throw new Error(`unknown option --${name}`);
        if (name.startsWith('no-') && booleans.has(name.slice(3))) { options[name.slice(3)] = false; continue; }
        if (booleans.has(name)) { options[name] = value === undefined ? true : !/^(0|false|no)$/i.test(value); continue; }
        if (value === undefined) {
            if (i + 1 >= argv.length) throw new Error(`--${name} needs a value`);
            value = argv[++i];
        }
        if (repeated.has(name)) (options[name] ??= []).push(value);
        else options[name] = value;
    }
    return { options, positional };
}
