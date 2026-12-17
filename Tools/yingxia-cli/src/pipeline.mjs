// The full source check the app's users go through: home → category → (search) → detail → play → first bytes of
// the media. A port of Scripts/test-sources.py, without any source-specific special cases.
import { createCaller, Failure } from './callers.mjs';
import { runtimeOf, kindOf } from './subscription.mjs';
import { fetchBytes } from './fetch.mjs';
import { stageOf } from './session.mjs';

// How many lines (flags) of a source check plays: the first episode of each.
const MAX_LINES = 3;
const num = value => { const n = parseInt(value || 0, 10); return Number.isNaN(n) ? 1 : n; };

// Only a plain object of name→value pairs is a header set. JSON.parse can also yield a string, number,
// array or null: Object.assign would spread a string into "0":"s","1":"o"… (bogus headers that can trip a
// server's WAF) or silently ignore null. Keep those malformed answers from becoming request headers.
const headerObject = value => value && typeof value === 'object' && !Array.isArray(value) ? value : null;

export function playHeaders(site, played) {
    const headers = { ...(site.header && typeof site.header === 'object' ? site.header : {}) };
    Object.assign(headers, headerObject(played.header) ?? {});
    if (typeof played.header === 'string') { try { Object.assign(headers, headerObject(JSON.parse(played.header)) ?? {}); } catch { } }
    if (played.UA || played.ua) headers['User-Agent'] = played.UA || played.ua;
    return Object.fromEntries(Object.entries(headers).map(([k, v]) => [k, String(v)]));
}

export function episodesOf(item) {
    const flags = String(item.vod_play_from || '').split('$$$'), episodes = [];
    String(item.vod_play_url || '').split('$$$').forEach((group, index) => {
        for (const entry of group.split('#')) {
            if (!entry) continue;
            const parts = entry.split('$');
            episodes.push({ flag: flags[index] ?? '', group: index, name: parts.length > 1 ? parts[0] : '', id: parts.length > 1 ? parts.slice(1).join('$') : parts[0] });
        }
    });
    return episodes;
}

// What kind of media the first bytes are: the app's players care (AVPlayer plays HLS/MP4; MKV/FLV need the app's own paths).
export function sniffMedia(data, url) {
    const head = data.subarray(0, 16), text = data.subarray(0, 64).toString('latin1').replace(/^\xef\xbb\xbf/, '').trimStart();
    if (text.startsWith('#EXTM3U')) return 'HLS playlist';
    if (head.subarray(4, 8).toString('latin1') === 'ftyp') return 'MP4';
    if (head[0] === 0x1a && head[1] === 0x45 && head[2] === 0xdf && head[3] === 0xa3) return 'Matroska (MKV/WebM)';
    if (text.startsWith('FLV')) return 'FLV';
    if (head[0] === 0x47) return 'MPEG-TS';
    if (/^\s*<(\?xml|MPD)/i.test(text)) return 'DASH manifest';
    if (/^\s*<(!doctype|html)/i.test(text)) return 'web page (not media)';
    if (text.startsWith('ID3') || (head[0] === 0xff && (head[1] & 0xe0) === 0xe0)) return 'audio';
    const sample = data.subarray(0, 200).toString('utf8');
    if (data.length && /^[\x09\x0a\x0d\x20-\x7e\u00a0-\uffff]+$/.test(sample) && !sample.includes('\ufffd')) return `text: ${sample.replace(/\s+/g, ' ').slice(0, 80)}`;
    const start = data.subarray(0, 8).toString('hex').replace(/(..)/g, '$1 ').trim();
    return /\.m3u8|do=m3u8/i.test(url) ? `HLS? (no #EXTM3U; starts ${start})` : `unknown (starts ${start})`;
}

export async function checkSite(site, context, { onStage, record: base = {}, callerFactory = createCaller } = {}) {
    const record = { key: site.key, name: site.name, type: site.type, api: site.api, runtime: runtimeOf(site), kind: kindOf(site), stages: {}, calls: [], ...base };
    const started = Date.now();
    if (record.runtime === 'unsupported') {
        return { ...record, ok: false, failed: 'support', error: `the app has no runner for type ${site.type} api ${String(site.api).slice(0, 60)}`, seconds: 0 };
    }
    let caller, stage = 'home';
    const note = (name, text) => { record.stages[name] = text; onStage?.(name, text); };
    const call = async params => {
        const result = await caller.call(params).catch(error => { record.calls.push({ stage: stageOf(params), params, error: error.message, ms: error.ms, log: error.log }); throw error; });
        record.calls.push({ stage: stageOf(params), params, ms: result.ms, log: result.log });
        return result.result;
    };
    try {
        caller = await callerFactory({ ...context, site });
        if (caller.note) record.engine = caller.note;
        let home;
        try { home = await call(site.type === 4 ? { filter: 'true' } : {}); }
        catch (failure) {
            if (failure.code !== 'empty') throw failure;
            record.home_warning = failure.message; home = {};
        }
        let videos = home.list || [];
        const classes = home.class || [];
        note('home', `${classes.length} categories, ${videos.length} videos`);
        // Category calls that throw a network code say so themselves; keep
        // their messages as evidence for the pre-search check below. The
        // warnings in the record keep the message only, not the code.
        const categoryNetworkErrors = [];
        const homeVideos = videos.length;
        if (!videos.length && classes.length) {
            stage = 'category';
            for (const category of classes.slice(0, 4)) {
                let listing;
                try { listing = await call({ t: String(category.type_id), pg: '1', ac: 'detail' }); }
                catch (failure) {
                    (record.category_warnings ??= []).push(failure.message);
                    if (['timeout', 'network', 'source_http', 'source_network'].includes(failure.code)) categoryNetworkErrors.push(failure.message);
                    continue;
                }
                videos = (listing.list || []).filter(v => v.vod_id !== undefined && v.vod_id !== null && v.vod_id !== '');
                note('category', `${videos.length} videos in category ${category.type_name}`);
                if (videos.length) break;
            }
        }
        // Before spending the search fallback on an empty home and category,
        // check whether the emptiness is an upstream network failure the
        // spider swallowed into an empty list. The Python host logs those as
        // PY_HTTP_FAILED lines in the home and category call logs, the same
        // marker detailFailure() reads for the detail stage. A network
        // failure is not a search failure: fail here as home with code
        // source_network, and do not run search at all. A genuinely empty
        // home and category leave no such evidence, so they fall through to
        // the search fallback as before.
        if (!videos.length) {
            const network = [];
            for (const entry of record.calls) {
                if (entry.stage !== 'home' && entry.stage !== 'category') continue;
                for (const line of networkLines(entry.log ?? '')) {
                    if (!network.includes(line)) network.push(line);
                    if (network.length === 3) break;
                }
                if (network.length === 3) break;
            }
            const evidence = network.length ? network : categoryNetworkErrors.slice(0, 3);
            if (evidence.length) {
                stage = 'home';
                throw new Failure(`home/category empty; upstream network request failed: ${evidence[0]}`, { code: 'source_network', diag: evidence });
            }
        }
        let searchError;
        let searchReturnedEmpty = false;
        if (!videos.length) {
            stage = 'search';
            for (const keyword of context.keywords ?? ['爱', '我的']) {
                let found;
                try { found = await call({ wd: keyword, pg: '1', quick: 'false' }); } catch (failure) { searchError = failure; continue; }
                searchReturnedEmpty = true;
                videos = found.list || [];
                if (videos.length) { note('search', `${videos.length} results for ${keyword} (no home page: search-only source)`); break; }
            }
        } else if (site.searchable !== 0 && site.searchable !== '0' && site.searchable !== false) {
            // Home or category gave videos, but viewers search these sources too (#4980): search once with the first
            // keyword, so a broken searchContent shows up. Only a warning (`search`, `warnings`): a failed search never
            // fails the source or keeps detail and play from being checked. No results is fine: the keyword may not match.
            const keyword = (context.keywords ?? ['爱', '我的'])[0];
            try {
                const found = await call({ wd: keyword, pg: '1', quick: 'false' });
                record.search = { ok: true, keyword, results: (found?.list || []).length };
            } catch (failure) {
                if (failure.code === 'empty') record.search = { ok: true, keyword, results: 0 };
                else {
                    record.search = { ok: false, keyword, error: failure instanceof Failure ? failure.message : `harness: ${failure.message}` };
                    (record.warnings ??= []).push(`search for ${keyword} failed: ${record.search.error}`);
                    // A host still busy with the timed-out search would hold detail and play up behind it.
                    if (failure.code === 'timeout') { caller.close(); caller = await callerFactory({ ...context, site }); }
                }
            }
            note('search', record.search.ok ? `${record.search.results} results for ${keyword}` : `failed (a warning only): ${record.search.error}`);
        }
        if (!videos.length) {
            const why = classes.length ? 'home/category empty' : 'no categories';
            // The search fallback ran last, but it is not what failed first:
            // home came back with no videos, and the categories after it did
            // not either. Label the earliest empty stage instead of search.
            // When every stage came back empty the whole chain is empty, not
            // the search step. A source with no home page at all (no
            // categories) is all-empty too, never home: search-only sources
            // have no home page by design, so home did not fail for them.
            if (searchReturnedEmpty || !classes.length) stage = 'all-empty';
            else if (homeVideos === 0) stage = 'home';
            throw new Failure(`${why} and search found nothing${searchError ? ` (search error: ${searchError.message})` : ` (searchable=${site.searchable})`}`, { diag: searchError?.diag });
        }
        const withId = videos.filter(v => v.vod_id !== undefined && v.vod_id !== null && v.vod_id !== '');
        if (!withId.length) throw new Failure(`${videos.length} entries but none is an openable video (missing vod_id, or plugin action entries)`);
        stage = 'detail';
        let episodes = [], last, video;
        for (video of withId.slice(0, 4)) {
            let detail;
            try { detail = await call({ ac: 'detail', ids: String(video.vod_id) }); } catch (failure) { last = failure; continue; }
            const item = (detail.list || [])[0];
            if (!item) { last = detailFailure('detail returned no list', record.calls.at(-1)?.log); continue; }
            episodes = episodesOf(item);
            if (episodes.length) { note('detail', `${String(video.vod_name).slice(0, 20)}: ${episodes.length} episodes`); break; }
            last = detailFailure('detail has no playable episodes', record.calls.at(-1)?.log);
        }
        if (!episodes.length) throw last ?? new Failure('detail has no playable episodes');
        stage = 'play';
        // A source can carry several lines (flags) for one episode, and only the first line was
        // ever played: a dead first line failed the whole source, while a live first line hid
        // dead lines behind it (#4735). Play the first episode of each distinct line instead (up to
        // 3), report each line's verdict, and pass the source when any line plays. Play calls go one
        // at a time through the spider; each line's media probe runs while the next line is asked for.
        // A "$$$" group is a line even when the source omits vod_play_from: then every flag is "".
        // Keying only by flag collapsed those distinct lines into one and checked just the first,
        // hiding a dead line behind a live one (and failing a healthy all-unnamed source if the
        // first line was dead). Fall back to the group's ordinal so each unnamed line is checked.
        // Named lines keep the exact old key (flag), so their order and count never change.
        const lineKey = episode => episode.flag !== '' ? episode.flag : `#${episode.group + 1}`;
        const byFlag = new Map();
        for (const episode of episodes) {
            const key = lineKey(episode);
            if (!byFlag.has(key)) byFlag.set(key, episode);
        }
        const lines = [...byFlag.values()].slice(0, MAX_LINES);
        const verdicts = [], probes = [];
        const failLine = (verdict, at, failure) => Object.assign(verdict, { ok: false, stage: at, error: failure instanceof Failure ? failure.message : `harness: ${failure.message}`, failure });
        for (const episode of lines) {
            const verdict = { flag: lineKey(episode), episode: episode.name || episode.id };
            verdicts.push(verdict);
            try {
                const played = site.type === 3 || site.type === 4 ? await call({ play: episode.id, flag: episode.flag, detailID: String(video.vod_id) }) : { url: episode.id };
                let url = played.url;
                // A `[name, url]` pair answers as an array: unpack it before the
                // direct/sniff decision, or the array never tests as direct media
                // and the sniff branch below skips the unpack entirely.
                if (Array.isArray(url)) { verdict.qualities = url.filter((_, i) => i % 2 === 0); url = url[1]; }
                const direct = typeof url === 'string' && /\.(mp4|m4v|m3u8|mp3|m4a|aac)$/i.test(safePath(url)) && !played.playUrl;
                if (!direct && (num(played.parse) !== 0 || num(played.jx) !== 0 || played.playUrl)) {
                    // The app plays these through its web sniffer (parse=1) or the subscription's parse lines (jx=1, playUrl):
                    // everything up to here works, but the last step needs a browser, so it can't be checked from here.
                    verdict.sniff = `parse=${played.parse ?? 0} jx=${played.jx ?? 0}${played.playUrl ? ' playUrl' : ''}`;
                    if (typeof url === 'string') verdict.playUrlFull = url;
                    verdict.ok = true; verdict.partial = true;
                    Object.defineProperty(verdict, 'headers', { value: playHeaders(site, played) }); // for the page probe below, not the results
                    continue;
                }
                if (typeof url !== 'string' || !/^https?:/i.test(url)) {
                    const detail = played.errMsg || played.msg;
                    throw new Failure(`no single http url: ${JSON.stringify(String(url).slice(0, 100))}${detail ? `; plugin: ${detail}` : ''}`);
                }
                verdict.playUrlFull = url;
                if (/^https?:\/\/(127\.0\.0\.1|localhost)[:/]/i.test(url)) verdict.proxy = 'served by the spider\'s own local proxy';
                probes.push((async () => {
                    try {
                        let data, status;
                        try { ({ data, status } = await fetchBytes(url, { headers: playHeaders(site, played), timeout: 25000, limit: 4096 })); }
                        catch (error) { throw new Failure(error.status ? `media URL returned HTTP ${error.status}` : `media URL failed: ${error.message}`); }
                        verdict.media = sniffMedia(data, url);
                        verdict.status = status;
                        if (!data.length) throw new Failure('media URL returned no bytes');
                        if (verdict.media === 'web page (not media)') throw new Failure('the play URL serves a web page, not media');
                        if (verdict.media.startsWith('text: ')) throw new Failure(`the play URL answered text, not media: "${verdict.media.slice(6)}"`);
                        verdict.ok = true;
                    } catch (failure) {
                        failLine(verdict, 'media', failure);
                        // A failed probe carries no timestamp, so a short-lived
                        // signed URL looks exactly like a dead line. Stamp the
                        // failure minute (UTC) and mark it unverified: a follow-up
                        // same-minute, dual-exit comparison can then decide whether
                        // the source is really dead. The line still fails the check.
                        verdict.mediaFailedMinute = new Date().toISOString().slice(0, 16) + 'Z';
                        verdict.mediaUnverified = true;
                    }
                })());
            } catch (failure) { failLine(verdict, 'play', failure); }
        }
        await Promise.all(probes);
        const good = verdicts.filter(v => v.ok && !v.partial), sniffed = verdicts.filter(v => v.ok && v.partial);
        record.lines = verdicts.map(({ failure, ...verdict }) => verdict);
        const firstGood = good[0] ?? sniffed[0];
        if (!firstGood) {
            // Every line failed: a one-line source fails exactly as before; with several lines the first line's stage and
            // code stand for the source, and the error lists every line.
            const [first] = verdicts;
            stage = first.stage;
            if (verdicts.length === 1) throw first.failure;
            throw new Failure(`all ${verdicts.length} lines failed: ${verdicts.map(v => `${v.flag || 'default'}: ${v.error}`).join('; ')}`, { code: first.failure.code, diag: first.failure.diag });
        }
        for (const field of ['playUrlFull', 'sniff', 'qualities', 'proxy']) if (firstGood[field] !== undefined) record[field] = firstGood[field];
        const failed = verdicts.length - good.length - sniffed.length;
        note('play', verdicts.length === 1
            ? (firstGood.partial ? `${String(firstGood.playUrlFull).slice(0, 90)} (needs the app's web sniffer or parse lines)` : String(firstGood.playUrlFull).slice(0, 110))
            : `${good.length + sniffed.length} of ${verdicts.length} lines play${sniffed.length ? ` (${sniffed.length} through the web sniffer)` : ''}${failed ? `, ${failed} failed` : ''}`);
        if (firstGood.media) { record.media = firstGood.media; note('media', `HTTP ${firstGood.status}, ${firstGood.media}`); }
        record.ok = true;
        if (!good.length) {
            record.partial = true;
            // The verdict stays partial either way, but a target page that already carries a .m3u8/.mp4 link is far more
            // likely to play in the app's sniffer than one that does not (#4922). One light fetch of the first working
            // line's page, a hint only; a failed probe never fails the check. Only `check` asks for it (context.probeSniffPage).
            if (context.probeSniffPage && /^https?:/i.test(record.playUrlFull ?? '')) record.sniffProbe = await probeSniffTarget(record.playUrlFull, firstGood.headers);
        }
    } catch (failure) {
        Object.assign(record, { ok: false, failed: stage, error: failure instanceof Failure ? failure.message : `harness: ${failure.message}`, code: failure.code, diag: failure.diag ?? [] });
    } finally { caller?.close(); }
    return finish();
    function finish() { record.seconds = Math.round((Date.now() - started) / 100) / 10; return record; }
}

// Upstream network failures a spider swallowed into an empty result: the
// Python host logs them as PY_HTTP_FAILED lines in the call log. One
// definition, shared by every stage that reads them.
function networkLines(log = '') {
    return [...new Set(log.split(/\r?\n/).map(line => line.trim())
        .filter(line => /^PY_HTTP_FAILED\s/.test(line)).map(line => line.slice(0, 300)))].slice(0, 3);
}

// A spider can catch a requests error and return { list: [] } (or an item without episodes).
// That is a valid host response, so decode() cannot report the swallowed network failure. Only use this
// detail call's explicit Python-host marker: a timeout in an earlier call is not evidence about this result.
function detailFailure(message, log = '') {
    const network = networkLines(log);
    return network.length
        ? new Failure(`${message}; upstream network request failed: ${network[0]}`, { code: 'source_network', diag: network })
        : new Failure(message);
}

// Does the page a web-sniffer line points at mention a .m3u8/.mp4 link in its first 64 KB? Reference only (#4922).
export async function probeSniffTarget(url, headers = {}) {
    try {
        const { data } = await fetchBytes(url, { headers, timeout: 10000, limit: 65536 });
        const text = data.toString('latin1');
        return /\.m3u8/i.test(text) ? 'target page contains .m3u8'
            : /\.mp4/i.test(text) ? 'target page contains .mp4'
            : 'no .m3u8/.mp4 found in the first 64 KB of the target page';
    } catch (error) { return `target page could not be fetched: ${error.status ? `HTTP ${error.status}` : error.message}`; }
}

function safePath(url) { try { return new URL(url).pathname; } catch { return ''; } }
