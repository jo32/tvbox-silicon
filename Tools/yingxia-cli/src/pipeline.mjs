// The full source check the app's users go through: home → category → (search) → detail → play → first bytes of
// the media. A port of Scripts/test-sources.py, without any source-specific special cases.
import { createCaller, Failure } from './callers.mjs';
import { runtimeOf, kindOf } from './subscription.mjs';
import { fetchBytes } from './fetch.mjs';
import { stageOf } from './session.mjs';

const num = value => { const n = parseInt(value || 0, 10); return Number.isNaN(n) ? 1 : n; };

export function playHeaders(site, played) {
    const headers = { ...(site.header && typeof site.header === 'object' ? site.header : {}) };
    if (played.header && typeof played.header === 'object') Object.assign(headers, played.header);
    if (typeof played.header === 'string') { try { Object.assign(headers, JSON.parse(played.header)); } catch { } }
    if (played.UA || played.ua) headers['User-Agent'] = played.UA || played.ua;
    return Object.fromEntries(Object.entries(headers).map(([k, v]) => [k, String(v)]));
}

export function episodesOf(item) {
    const flags = String(item.vod_play_from || '').split('$$$'), episodes = [];
    String(item.vod_play_url || '').split('$$$').forEach((group, index) => {
        for (const entry of group.split('#')) {
            if (!entry) continue;
            const parts = entry.split('$');
            episodes.push({ flag: flags[index] ?? '', name: parts.length > 1 ? parts[0] : '', id: parts.length > 1 ? parts.slice(1).join('$') : parts[0] });
        }
    });
    return episodes;
}

// One sample per line (flag), in source order, capped like the other bounded loops in this pipeline. The old check
// only ever played episodes[0] — the first line's first episode — so a dead first line failed the whole source even
// when the other lines worked. Sampling each line lets check report per-line results and pass on a working line.
export function lineSamples(episodes) {
    const seen = new Set(), samples = [];
    for (const ep of episodes) {
        if (seen.has(ep.flag)) continue;
        seen.add(ep.flag);
        samples.push(ep);
        if (samples.length === 4) break;
    }
    return samples;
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

export async function checkSite(site, context, { onStage, record: base = {}, callerFactory = createCaller, fetcher = fetchBytes } = {}) {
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
        if (!videos.length && classes.length) {
            stage = 'category';
            for (const category of classes.slice(0, 4)) {
                let listing;
                try { listing = await call({ t: String(category.type_id), pg: '1', ac: 'detail' }); }
                catch (failure) { (record.category_warnings ??= []).push(failure.message); continue; }
                videos = (listing.list || []).filter(v => v.vod_id !== undefined && v.vod_id !== null && v.vod_id !== '');
                note('category', `${videos.length} videos in category ${category.type_name}`);
                if (videos.length) break;
            }
        }
        let searchError;
        if (!videos.length) {
            stage = 'search';
            for (const keyword of context.keywords ?? ['爱', '我的']) {
                let found;
                try { found = await call({ wd: keyword, pg: '1', quick: 'false' }); } catch (failure) { searchError = failure; continue; }
                videos = found.list || [];
                if (videos.length) { note('search', `${videos.length} results for ${keyword} (no home page: search-only source)`); break; }
            }
        }
        if (!videos.length) {
            const why = classes.length ? 'home/category empty' : 'no categories';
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
            if (!item) { last = new Failure('detail returned no list'); continue; }
            episodes = episodesOf(item);
            if (episodes.length) { note('detail', `${String(video.vod_name).slice(0, 20)}: ${episodes.length} episodes`); break; }
            last = new Failure('detail has no playable episodes');
        }
        if (!episodes.length) throw last ?? new Failure('detail has no playable episodes');
        stage = 'play';
        // Check one episode from every line, not just episodes[0] (#4735). A source's lines vary in quality: a dead
        // first line (token, web page) used to fail the whole source, and a live first line hid dead ones. Each line
        // is judged on its own; the source passes if any line yields media, and every line's verdict is reported.
        const samples = lineSamples(episodes), lineResults = [];
        let winner, sniffed, lastError;
        for (const { flag, id } of samples) {
            const label = flag || 'default';
            try {
                const played = site.type === 3 || site.type === 4 ? await call({ play: id, flag, detailID: String(video.vod_id) }) : { url: id };
                let url = played.url;
                const direct = typeof url === 'string' && /\.(mp4|m4v|m3u8|mp3|m4a|aac)$/i.test(safePath(url)) && !played.playUrl;
                if (!direct && (num(played.parse) !== 0 || num(played.jx) !== 0 || played.playUrl)) {
                    // Needs the app's web sniffer: this line is reachable but can't be verified from here.
                    const sniff = `parse=${played.parse ?? 0} jx=${played.jx ?? 0}${played.playUrl ? ' playUrl' : ''}`;
                    const fullUrl = typeof url === 'string' ? url : undefined;
                    lineResults.push({ flag: label, ok: true, partial: true, sniff });
                    sniffed ??= { sniff, fullUrl };
                    continue;
                }
                let qualities;
                if (Array.isArray(url)) { qualities = url.filter((_, i) => i % 2 === 0); url = url[1]; }
                if (typeof url !== 'string' || !/^https?:/i.test(url)) {
                    const detail = played.errMsg || played.msg;
                    throw new Failure(`no single http url: ${JSON.stringify(String(url).slice(0, 100))}${detail ? `; plugin: ${detail}` : ''}`);
                }
                stage = 'media';
                let data, status;
                try { ({ data, status } = await fetcher(url, { headers: playHeaders(site, played), timeout: 25000, limit: 4096 })); }
                catch (error) { throw new Failure(error.status ? `media URL returned HTTP ${error.status}` : `media URL failed: ${error.message}`); }
                const media = sniffMedia(data, url);
                if (media === 'web page (not media)') throw new Failure('the play URL serves a web page, not media');
                if (media.startsWith('text: ')) throw new Failure(`the play URL answered text, not media: "${media.slice(6)}"`);
                lineResults.push({ flag: label, ok: true, media });
                winner ??= { url, media, status, played, qualities, proxy: /^https?:\/\/(127\.0\.0\.1|localhost)[:/]/i.test(url) };
            } catch (failure) {
                lastError = failure;
                lineResults.push({ flag: label, ok: false, error: failure instanceof Failure ? failure.message : `harness: ${failure.message}` });
            }
            stage = 'play';
        }
        record.lines = lineResults;
        if (winner) {
            record.playUrlFull = winner.url;
            record.media = winner.media;
            if (winner.qualities) record.qualities = winner.qualities;
            note('play', winner.url.slice(0, 110));
            note('media', `HTTP ${winner.status}, ${record.media}`);
            if (winner.proxy) record.proxy = 'served by the spider\'s own local proxy';
            record.ok = true;
        } else if (sniffed) {
            // No verifiable media line, but at least one line is reachable through the app's sniffer.
            record.sniff = sniffed.sniff;
            if (sniffed.fullUrl) record.playUrlFull = sniffed.fullUrl;
            note('play', `${String(sniffed.fullUrl).slice(0, 90)} (needs the app's web sniffer or parse lines)`);
            record.ok = true;
            record.partial = true;
        } else {
            const bad = lineResults.filter(l => !l.ok).map(l => `${l.flag}: ${l.error}`).join('; ');
            throw lastError ?? new Failure(`no line could be played${bad ? ` (${bad})` : ''}`);
        }
    } catch (failure) {
        Object.assign(record, { ok: false, failed: stage, error: failure instanceof Failure ? failure.message : `harness: ${failure.message}`, code: failure.code, diag: failure.diag ?? [] });
    } finally { caller?.close(); }
    return finish();
    function finish() { record.seconds = Math.round((Date.now() - started) / 100) / 10; return record; }
}

function safePath(url) { try { return new URL(url).pathname; } catch { return ''; } }
