import { dim, red, yellow, err } from '../log.mjs';

export const DEVICES = ['mac', 'iphone', 'ipad', 'tv'];
export function device(options) {
    const value = String(options.device ?? process.env.YINGXIA_DEVICE ?? 'mac').toLowerCase();
    const normalized = { ios: 'iphone', ipad: 'iphone', appletv: 'tv', tvos: 'tv', macos: 'mac', desktop: 'mac' }[value] ?? value;
    if (!['mac', 'iphone', 'tv'].includes(normalized)) throw new Error(`--device must be one of ${DEVICES.join(', ')}`);
    return normalized;
}
export function sandboxMode(options) {
    const value = options.sandbox ?? 'auto';
    if (value === true) return 'on';
    if (value === false) return 'off';
    if (!['auto', 'on', 'off'].includes(value)) throw new Error('--sandbox must be auto, on or off');
    return value;
}
export function printFailure(failure, verbose) {
    err(red('✗ ' + failure.message));
    const diag = failure.diag ?? [];
    for (const line of (verbose ? diag : diag.filter(l => !l.startsWith('TAIL|')).slice(0, 6))) err(dim('  ' + line));
    if (!verbose && failure.log) err(dim('  (--verbose shows the spider log)'));
}
export function warnUnsandboxed(kind, mode) {
    if (!kind && mode === 'auto' && process.platform !== 'darwin') {
        err(yellow(`note: spiders run without a sandbox on ${process.platform === 'win32' ? 'Windows' : 'this system (install bubblewrap to add one)'}; only run sources you trust.`));
    }
}
