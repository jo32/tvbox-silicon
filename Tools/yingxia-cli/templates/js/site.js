// {{name}}: a TVBox JavaScript spider. Yingxia runs it on Node on the Mac and on QuickJS on iPhone, iPad and
// Apple TV, so use only what both have: the prelude's req()/http(), pdfh/pdfa (cheerio), local, md5X, base64 helpers.
// Avoid require(), process, Buffer methods beyond from/concat/toString, and Intl.
//   yingxia run tvbox.json {{key}} home
//   yingxia check --device iphone
const HOST = 'https://example.com';

function json(value) { return JSON.stringify(value); }

async function init(ext) { }

async function home(filter) {
    return json({
        class: [{ type_id: 'movie', type_name: 'Movies' }, { type_id: 'tv', type_name: 'Series' }],
        filters: {},
    });
}

async function homeVod() {
    return json({ list: [] });
}

async function category(tid, pg, filter, extend) {
    // const html = req(`${HOST}/list/${tid}/${pg}`, { headers: { 'User-Agent': 'Mozilla/5.0' } }).content;
    // const list = pdfa(html, '.item').map(item => ({ vod_id: pdfh(item, 'a&&href'), vod_name: pdfh(item, 'a&&title'), vod_pic: pdfh(item, 'img&&src') }));
    const list = [{ vod_id: 'demo-1', vod_name: 'Big Buck Bunny', vod_pic: '', vod_remarks: 'Demo' }];
    return json({ page: Number(pg), pagecount: 1, limit: list.length, total: list.length, list });
}

async function detail(id) {
    return json({
        list: [{
            vod_id: id,
            vod_name: 'Big Buck Bunny',
            vod_content: 'A demo entry. Replace it with what the site returns.',
            vod_play_from: 'Demo',
            vod_play_url: 'Episode 1$https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_16x9/bipbop_16x9_variant.m3u8',
        }],
    });
}

async function search(wd, quick, pg) {
    return json({ list: [] });
}

async function play(flag, id, flags) {
    return json({ parse: 0, url: id, header: {} });
}

export default { init, home, homeVod, category, detail, search, play };
