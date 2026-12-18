// `yingxia check --compare <before> <after>` (#7737): two reports that `check --output`, `--json` or
// `--summary --json` already wrote, compared without asking any source again. A source is the same source when
// its key and the device it was checked for match; a report from before rows carried their device matches on
// the key alone.
import fs from 'node:fs';
import path from 'node:path';

/// The rows of a report: a `results.json`, the folder `--output` wrote it into, a `--json` array or a
/// `--summary --json` object.
export function readReport(where) {
    let file = where;
    if (fs.existsSync(where) && fs.statSync(where).isDirectory()) file = path.join(where, 'results.json');
    if (!fs.existsSync(file)) throw new Error(`no report at ${where}`);
    let value;
    try { value = JSON.parse(fs.readFileSync(file, 'utf8')); } catch { throw new Error(`${file} is not a check report (not JSON)`); }
    const rows = Array.isArray(value) ? value : Array.isArray(value?.results) ? value.results : null;
    if (!rows) throw new Error(`${file} is not a check report: it needs the rows of --json or --output (a --summary without --json has none)`);
    for (const row of rows) if (typeof row?.key !== 'string') throw new Error(`${file} is not a check report: a row has no key`);
    return rows;
}

function verdictOf(row) {
    if (row.verdict === 'PASS' || row.verdict === 'FAIL' || row.verdict === 'SNIF') return row.verdict;
    return row.partial === true ? 'SNIF' : row.ok === true ? 'PASS' : 'FAIL';
}

function stateOf(row) {
    const verdict = verdictOf(row);
    return { verdict, stage: verdict === 'FAIL' ? (row.stage ?? row.failed ?? null) : null };
}

/// `FAIL at home`, `PASS`.
export function describe(state) {
    return state.verdict === 'FAIL' && state.stage ? `FAIL at ${state.stage}` : state.verdict;
}

/// What changed from `before` to `after`, source by source, in the after report's order (then the ones gone).
/// kind: added | gone | failing (passed or sniffed, now fails) | passing (failed, now passes or sniffs)
/// | stage (fails at another stage) | verdict (PASS ↔ SNIF).
export function compareReports(before, after) {
    // Rows written before they named their device are matched on the key alone, so an old report still compares.
    const devices = before.every(r => r.device) && after.every(r => r.device);
    const id = row => devices ? `${row.device}\u0000${row.key}` : row.key;
    const earlier = new Map(before.map(row => [id(row), row]));
    const later = new Set(after.map(id));
    const changes = [];
    let unchanged = 0;
    for (const row of after) {
        const old = earlier.get(id(row)), now = stateOf(row);
        const base = { key: row.key, name: row.name ?? row.key, device: row.device ?? null };
        if (!old) { changes.push({ ...base, kind: 'added', after: now }); continue; }
        const was = stateOf(old);
        if (was.verdict === now.verdict && was.stage === now.stage) { unchanged++; continue; }
        const kind = now.verdict === 'FAIL' && was.verdict !== 'FAIL' ? 'failing'
            : was.verdict === 'FAIL' && now.verdict !== 'FAIL' ? 'passing'
            : now.verdict === 'FAIL' ? 'stage' : 'verdict';
        changes.push({ ...base, kind, before: was, after: now });
    }
    for (const row of before) {
        if (!later.has(id(row))) changes.push({ key: row.key, name: row.name ?? row.key, device: row.device ?? null, kind: 'gone', before: stateOf(row) });
    }
    const count = kind => changes.filter(c => c.kind === kind).length;
    return {
        summary: { before: before.length, after: after.length, unchanged, failing: count('failing'), passing: count('passing'),
            stage: count('stage'), verdict: count('verdict'), added: count('added'), gone: count('gone') },
        changes,
    };
}
