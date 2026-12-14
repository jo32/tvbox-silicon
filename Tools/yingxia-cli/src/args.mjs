// A small argument parser: fixed-parameter commands pass maxPositional so an extra
// argument errors instead of being silently ignored (`check good.json missing.json`
// checked only the first file and still exited green; `update chek` fell through to
// a real install). `--name value`, `--name=value`, boolean flags and repeated options.
// A value option never swallows the next option: `update --version --check` used to take
// "--check" as the version and drop the check flag, so a forgotten value could turn a
// check-only run into one that writes or installs. A value that really starts with a dash
// still works in the `--name=value` form; a negative number (`--timeout -1`) is taken as
// the value so its own validator can name the option in the error.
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
        if (name.startsWith('no-') && booleans.has(name.slice(3))) {
            if (value !== undefined) throw new Error(`--${name} does not take a value`);
            options[name.slice(3)] = false; continue;
        }
        if (booleans.has(name)) {
            if (value === undefined) options[name] = true;
            else if (/^(1|true|yes|on)$/i.test(value)) options[name] = true;
            else if (/^(0|false|no|off)$/i.test(value)) options[name] = false;
            else throw new Error(`--${name} must be true or false`);
            continue;
        }
        if (value === undefined) {
            const next = argv[i + 1];
            if (next === undefined || next === '--' || (next.startsWith('-') && next !== '-' && !/^-\d/.test(next) && !/^-\.\d/.test(next)))
                throw new Error(`--${name} needs a value`);
            value = argv[++i];
        }
        if (repeated.has(name)) (options[name] ??= []).push(value);
        else options[name] = value;
    }
    if (spec.maxPositional !== undefined && positional.length > spec.maxPositional)
        throw new Error(spec.maxPositional === 0
            ? `unexpected argument: ${positional[0]}`
            : `unexpected extra argument: ${positional[spec.maxPositional]}`);
    return { options, positional };
}
