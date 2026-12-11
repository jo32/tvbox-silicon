// Whether a source can run on a device at all (Site.runtime and Discovery.canBrowse in the app): true, or the reason.
import { runtimeOf, kindOf, isNative } from '../subscription.mjs';

export function supportOn(site, device) {
    if (isNative(site)) return true;
    const runtime = runtimeOf(site);
    if (runtime === 'unsupported') return `the app has no runner for type ${site.type} api ${String(site.api ?? '').slice(0, 40)}`;
    return true;
}

// What runs a source on a device, for `sites` and notes.
export function engineOf(site, device) {
    const kind = kindOf(site);
    if (kind === 'api') return 'HTTP API';
    if (kind === 'comic') return 'QuickJS-ng 0.17 + Venera';
    if (device === 'mac') return { javascript: 'Node 26', catpaw: 'Node 26 (CatPaw)', python: 'CPython 3.12', jar: 'Java 21 + unidbg' }[kind] ?? kind;
    return { javascript: 'QuickJS-ng 0.17', catpaw: 'nodejs-mobile 26 (jitless)', python: 'CPython (iOS set)', jar: 'Apple JVM (interpreter)' }[kind] ?? kind;
}
