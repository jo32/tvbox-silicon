// The short browsing chain a Venera comic source must survive before a viewer ever opens it (#4703):
// load → explore → a category page → details → the first image's bytes → settings/translation sanity.
// It reports the same shape as a TVBox `check` record so `yingxia check` can print both.
import { Failure } from './session.mjs';
import { perform } from './device/scripthttp.mjs';
import { VeneraCaller } from './device/venera.mjs';

const text = value => value == null ? '' : String(value);
const first = value => Array.isArray(value) ? value[0] : value;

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

function chapterIds(value) {
    if (Array.isArray(value)) return value.map(chapter => text(chapter?.id ?? chapter)).filter(Boolean);
    if (value && typeof value === 'object') {
        const values = Object.values(value);
        return values.flatMap(entry => Array.isArray(entry) ? entry.map(chapter => text(chapter?.id ?? chapter)) : [text(entry?.id ?? entry)]).filter(Boolean);
    }
    return [];
}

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
                const path = `explore.${index}.load`;
                const arg = page.type === 'mixed' ? 1 : null;
                const answer = await caller.callPath(path, [arg]);
                const found = comicsIn(answer.result);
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
                    const answer = await caller.callPath('categoryComics.load', [name, params[index] ?? null, [], 1]);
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
            if (!chapterList.length) throw new Error('loadInfo returned no chapters');
            onStage?.('info', `${value.title}: ${chapterList.length} chapters`);
            return { title: text(value.title), chapters: chapterList.length };
        });

        await stage(record, 'ep', async () => {
            const answer = await caller.callPath('comic.loadEp', [comic.id, chapterList[0]]);
            const url = text(first(answer.result));
            if (!url) throw new Error('loadEp returned no image');
            const probe = await probeImage(url);
            onStage?.('ep', `${url.slice(0, 80)} · ${probe.media ?? probe.error}`);
            if (probe.error) throw new Error(probe.error);
            return { url: url.slice(0, 200), media: probe.media };
        });

        await stage(record, 'settings', async () => {
            const value = caller.describe() ?? {};
            for (const setting of value.settings ?? []) {
                if (!['input', 'select', 'switch', 'button', 'textarea'].includes(text(setting.type))) throw new Error(`unknown setting type ${setting.type}`);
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

async function probeImage(url) {
    if (!/^https?:\/\//i.test(url)) return { media: `non-HTTP image ${url.slice(0, 40)}` };
    try {
        const answer = JSON.parse(await perform(JSON.stringify({ url, binary: true, timeout: 15000 })));
        if (answer.code < 200 || answer.code >= 300) return { error: `image HTTP ${answer.code}` };
        const bytes = Buffer.from(answer.base64 ?? '', 'base64');
        const type = text(answer.headers?.['content-type']);
        const magic = bytes.subarray(0, 12).toString('hex');
        const looksImage = /^image\//i.test(type) || /^(ffd8ff|89504e470d0a1a0a|47494638|52494646)/i.test(magic);
        if (!looksImage) return { error: `image is not image bytes (content-type ${type || 'none'}, first bytes ${magic.slice(0, 20)})` };
        return { media: `${type || 'image'} ${bytes.length} bytes · ${magic.slice(0, 12)}` };
    } catch (error) { return { error: `image probe failed: ${error.message}` }; }
}
