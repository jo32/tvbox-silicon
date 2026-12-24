// The short browsing chain a Venera comic source must survive before a viewer ever opens it (#4703):
// load → explore → a category page → details → the first image's bytes → settings/translation sanity.
// It reports the same shape as a TVBox `check` record so `yingxia check` can print both.
import { Failure } from './session.mjs';
import { perform } from './device/scripthttp.mjs';
import { CALLS, VeneraCaller } from './device/venera.mjs';

const text = value => value == null ? '' : String(value);
// The app's desktop browser agent for comic requests (MangaHTTP.userAgent), when the source names none.
const USER_AGENT = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/137.0.0.0 Safari/537.36';

function comicsIn(value, seen = new Set()) {
    if (!value || typeof value !== 'object') return [];
    if (Array.isArray(value)) return value.flatMap(item => comicsIn(item, seen));
    if (typeof value.id === 'string' && value.id) {
        if (seen.has(value.id)) return [];
        seen.add(value.id);
        return [{ id: value.id, title: text(value.title), cover: text(value.cover ?? value.thumb ?? value.image) }];
    }
    const out = [];
    for (const key of ['comics', 'data', 'items', 'list']) if (value[key]) out.push(...comicsIn(value[key], seen));
    if (value.parts) out.push(...comicsIn(value.parts, seen));
    return out;
}

// The comics of an explore page where MangaRuntime.exploreAfresh looks for them: `[{title, comics}]` or `{title: [comics]}`
// for a page of shelves, `data` (shelves and loose lists) for a mixed one, `comics` for a list.
export function exploreComics(type, value) {
    const list = item => Array.isArray(item) ? item : [];
    if (type === 'mixed') return comicsIn(list(value?.data).map(part => Array.isArray(part) ? part : part?.comics));
    if (!['multiPartPage', 'singlePageWithMultiPart'].includes(type)) return comicsIn(list(value?.comics));
    return comicsIn(Array.isArray(value) ? value.map(part => list(part?.comics)) : Object.values(value ?? {}).map(list));
}

// Chapter ids in the app's reading (MangaDetails.init): a chapter's id is its *key* and its title the value, either
// flat ({id: title}) or grouped ({group: {id: title}}). Anything else has no chapters: a one-shot comic.
export function chapterIds(value) {
    if (!isMap(value)) return [];
    const flat = [], grouped = [];
    for (const [key, entry] of Object.entries(value)) isMap(entry) ? grouped.push(...Object.keys(entry)) : flat.push(key);
    return flat.length ? flat : grouped;
}
const isMap = value => Boolean(value) && typeof value === 'object' && !Array.isArray(value);

async function stage(record, name, work) {
    const started = Date.now();
    try {
        const detail = await work();
        record.stages[name] = { ok: true, seconds: (Date.now() - started) / 1000, ...(detail ?? {}) };
        return detail;
    } catch (error) {
        record.stages[name] = { ok: false, seconds: (Date.now() - started) / 1000, error: String(error.message ?? error) };
        throw Object.assign(new Failure(`[${name}] ${error.message ?? error}`, { code: 'comic' }), { failed: name, diag: error.diag ?? [] });
    }
}

export async function checkComicSource(site, context, { onStage } = {}) {
    const started = Date.now();
    const record = { key: site.key, name: site.name ?? site.key, type: site.type, kind: 'comic', ok: false, stages: {}, calls: [], seconds: 0, warnings: [] };
    const caller = new VeneraCaller({ site, origin: context.origin, device: context.device, onLog: text => { record.calls.push({ stage: 'script', params: {}, log: text }); onStage?.('script', text); } });
    let comic = null, chapterList = [];
    try {
        const info = await stage(record, 'load', async () => {
            await caller.start();
            const info = caller.describe() ?? {};
            onStage?.('load', `${info.name ?? info.key} v${info.version ?? ''}`);
            return { name: info.name, key: info.key, version: info.version };
        });

        await stage(record, 'init', async () => {
            const failed = record.calls.filter(c => (c.log ?? '').includes('init failed')).map(c => c.log.trim());
            for (const line of failed) record.warnings.push(line);
            return { init: true };
        });

        const pages = [];
        await stage(record, 'explore', async () => {
            const explore = caller.describe()?.explore ?? [];
            for (const [index, page] of explore.slice(0, 2).entries()) {
                const { path, args } = CALLS.explore(caller.describe(), index);
                const answer = await caller.callPath(path, args);
                const found = exploreComics(page.type, answer.result);
                pages.push(...found);
                onStage?.('explore', `${path}: ${found.length} comics`);
                if (!found.length) throw new Error(`${path} returned no comics`);
            }
            return { pages: pages.length, empty: explore.length === 0 };
        });

        await stage(record, 'category', async () => {
            const parts = caller.describe()?.category?.parts ?? [];
            if (!parts.length) return { parts: 0, skipped: true };
            let found = 0;
            for (const part of parts.slice(0, 3)) {
                const categories = part.categories ?? [];
                const params = part.categoryParams ?? [];
                for (const [index, name] of categories.slice(0, 2).entries()) {
                    const { path, args } = part.itemType === 'search' ? CALLS.search(caller.describe(), String(params[index] ?? name)) : CALLS.category(caller.describe(), name, params[index]);
                    const answer = await caller.callPath(path, args);
                    const comics = comicsIn(answer.result);
                    found += comics.length;
                    pages.push(...comics);
                    onStage?.('category', `${name}: ${comics.length} comics`);
                    if (!comics.length) throw new Error(`category ${name} returned no comics`);
                }
            }
            return { parts: parts.length, comics: found };
        });

        comic = pages[0];
        if (!comic) throw Object.assign(new Failure('comic source gave no comic to open', { code: 'comic' }), { failed: 'explore', diag: [] });

        const details = await stage(record, 'info', async () => {
            const answer = await caller.callPath('comic.loadInfo', [comic.id]);
            const value = answer.result && typeof answer.result === 'object' ? answer.result : {};
            chapterList = chapterIds(value.chapters);
            if (!text(value.title)) throw new Error('loadInfo returned no title');
            onStage?.('info', `${value.title}: ${chapterList.length ? `${chapterList.length} chapters` : 'no chapters (a one-shot comic)'}`);
            return { title: text(value.title), chapters: chapterList.length };
        });

        await stage(record, 'ep', async () => {
            // As MangaRuntime.pages: the chapter's id, or null for a one-shot comic; the answer is { images: [address] }.
            const chapter = chapterList[0] ?? null;
            const answer = await caller.callPath('comic.loadEp', [comic.id, chapter]);
            const images = answer.result?.images;
            const url = Array.isArray(images) ? images.find(image => typeof image === 'string' && image) : undefined;
            if (!url) throw new Error('loadEp returned no pages (the app reads { images: [address, ...] })');
            const probe = await probeImage(url, caller, comic.id, chapter);
            onStage?.('ep', `${url.slice(0, 80)} · ${probe.media ?? probe.error}`);
            if (probe.error) throw new Error(probe.error);
            return { url: url.slice(0, 200), media: probe.media };
        });

        await stage(record, 'settings', async () => {
            const value = caller.describe() ?? {};
            for (const setting of value.settings ?? []) {
                if (!['input', 'select', 'switch', 'button', 'callback', 'textarea'].includes(text(setting.type))) throw new Error(`unknown setting type ${setting.type}`);
                if (setting.type === 'select' && !(setting.options ?? []).length) throw new Error(`setting ${setting.key} has no options`);
            }
            for (const [key, translated] of Object.entries(value.translation ?? {})) if (typeof translated !== 'string') throw new Error(`translation ${key} is not a string`);
            return { settings: (value.settings ?? []).length, translation: Object.keys(value.translation ?? {}).length };
        });

        record.ok = true;
        record.media = record.stages.ep?.media;
        record.name = info.name ?? record.name;
    } catch (error) {
        record.failed = error.failed ?? 'comic';
        record.error = String(error.message ?? error);
        record.diag = error.diag ?? [];
    } finally {
        caller.close();
        record.seconds = (Date.now() - started) / 1000;
    }
    return record;
}

// One page as MangaImages.download fetches it: the address, headers and body the source's onImageLoad asks for, its
// onLoadFailed retry, and its onResponse (decryption) on the bytes. `modifyImage` needs the app's image decoder.
async function probeImage(url, caller, comicId, chapter) {
    let config = null;
    try {
        if (caller.describe()?.comic?.imageConfig) config = await caller.invoke(`__venera.imageConfig("image", ${JSON.stringify(url)}, ${JSON.stringify(comicId)}, ${JSON.stringify(chapter)})`);
        const target = text(config?.url ?? url);
        if (!/^https?:\/\//i.test(target)) return { media: `non-HTTP image ${target.slice(0, 40)}` };
        // One attempt whole, as the app: fetch, onResponse, then the is-it-a-picture
        // check. A challenge page answered 200 fails only that last check, after
        // decryption had its chance. A network failure answers code 0 with `failed`,
        // so it already counts as not succeeded.
        const attempt = async current => {
            const answer = await fetchImage({ url: text(current?.url ?? target), method: current?.method, headers: current?.headers, bodyBase64: current?.body ?? undefined });
            if (!succeeded(answer)) return { failed: answer.failed || `image HTTP ${answer.code}` };
            let base64 = answer.base64 ?? '';
            if (current?.onResponse) base64 = text(await caller.invoke(`__venera.onResponse(${current.id}, ${JSON.stringify(base64)})`));
            const bytes = Buffer.from(base64, 'base64');
            const type = text(answer.headers?.['content-type']);
            const magic = bytes.subarray(0, 12).toString('hex');
            const looksImage = /^image\//i.test(type) || /^(ffd8ff|89504e470d0a1a0a|47494638|52494646)/i.test(magic);
            if (!looksImage) return { failed: `image is not image bytes (content-type ${type || 'none'}, first bytes ${magic.slice(0, 20)})` };
            return { media: `${type || 'image'} ${bytes.length} bytes · ${magic.slice(0, 12)}` };
        };
        let result = await attempt(config);
        if (result.failed && config?.onLoadFailed) {
            // Asked once, like the app: the retry answers a whole config, loaded with
            // its own method, body and headers — none of the failed request's headers
            // travel to its address — and its failure is the answer, never a second ask.
            const retry = await caller.invoke(`__venera.onLoadFailed(${config.id})`);
            if (retry?.url) {
                config = retry;
                result = await attempt(retry);
            }
        }
        return result.failed ? { error: result.failed } : result;
    } catch (error) { return { error: `image probe failed: ${error.message}` }; }
    finally { if (config) await caller.invoke(`__venera.release(${config.id})`, 5).catch(() => { }); }
}

const succeeded = answer => answer.code >= 200 && answer.code < 300;
async function fetchImage(request) {
    const headers = { ...request.headers };
    if (!Object.keys(headers).some(name => name.toLowerCase() === 'user-agent')) headers['User-Agent'] = USER_AGENT;
    return JSON.parse(await perform(JSON.stringify({ ...request, headers, binary: true, timeout: 15000 })));
}
