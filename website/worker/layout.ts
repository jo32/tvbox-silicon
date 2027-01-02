// /l/<id>: a layout of the store (the app's Sources › Layouts), shared by its link: its pages in phones to swipe through, who made
// it, and a button that opens it in the app. Data: GET /v1/layouts/l-<id> of yingxia-accounts (src/layouts.ts there).
// /l/<id>/live: its music player, running (src/layouts/preview.ts), in the first of the phones. Not of one that is sold or only
// for Pro: its code is for who has it, so that one shows its pictures, and its price or who it is for.

export type Lang = "en" | "ja" | "ko" | "zh-Hant" | "zh-Hans";
interface Person { id: string | null; name: string; avatar: string | null; tier: string }
export interface SharedLayout {
  id: string; title: string; summary: string; words: Record<string, { title?: string; summary?: string }>; pages: string[];
  shots: { page: string; url: string }[]; files: string; source: string; price?: number; pro?: boolean; version: number; person: Person | null; uses: number; likes: number; updated: number;
}
interface Tools {
  esc: (value: unknown) => string; fill: (text: string, values: Record<string, string | number>) => string; https: (url?: string) => string;
  avatar: (person: Person, size: number) => string; tier: (tier: string) => string; name: (name: string) => string; date: (seconds: number) => string; cta: () => string;
}

const STRINGS = {
  kind: { en: "Layout for Yingxia", ja: "映匣のレイアウト", ko: "Yingxia 레이아웃", "zh-Hant": "映匣版面", "zh-Hans": "映匣布局" },
  title: { en: "{title}, a layout by {name}", ja: "{name}さんのレイアウト「{title}」", ko: "{name}님의 레이아웃 「{title}」", "zh-Hant": "{name} 製作的版面「{title}」", "zh-Hans": "{name} 制作的布局“{title}”" },
  own: { en: "{title}, a layout by Yingxia", ja: "映匣のレイアウト「{title}」", ko: "Yingxia의 레이아웃 「{title}」", "zh-Hant": "映匣製作的版面「{title}」", "zh-Hans": "映匣制作的布局“{title}”" },
  open: { en: "Open in Yingxia", ja: "映匣で開く", ko: "Yingxia에서 열기", "zh-Hant": "在映匣中打開", "zh-Hans": "在映匣中打开" },
  hint: {
    en: "For iPhone and iPad, with the latest version of Yingxia. You can preview it there before you use it.",
    ja: "最新バージョンの映匣が入った iPhone と iPad 用です。使う前にアプリでプレビューできます。",
    ko: "최신 버전의 Yingxia가 설치된 iPhone 및 iPad용입니다. 사용하기 전에 앱에서 미리 볼 수 있습니다.",
    "zh-Hant": "適用於 iPhone 與 iPad，需要最新版映匣。使用前可以先在 App 裡預覽。",
    "zh-Hans": "适用于 iPhone 和 iPad，需要最新版映匣。使用前可以先在 App 里预览。",
  },
  albums: { en: "Albums in the preview", ja: "プレビューのアルバム", ko: "미리보기에 쓰인 앨범", "zh-Hant": "預覽中的專輯", "zh-Hans": "预览中的专辑" },
  resized: { en: "covers made smaller", ja: "カバーは縮小", ko: "커버 크기 줄임", "zh-Hant": "封面已縮小", "zh-Hans": "封面已缩小" },
  live: { en: "Live preview: tap, swipe and play", ja: "ライブプレビュー：タップ、スワイプ、再生", ko: "라이브 미리보기: 탭하고 밀고 재생하세요", "zh-Hant": "即時預覽：可以點按、滑動和播放", "zh-Hans": "实时预览：可以点按、滑动和播放" },
  price: { en: "{n} points", ja: "{n} ポイント", ko: "{n}포인트", "zh-Hant": "{n} 積分", "zh-Hans": "{n} 积分" },
  pro: { en: "Only for Pro members", ja: "Proメンバー限定", ko: "Pro 회원 전용", "zh-Hant": "僅限 Pro 會員", "zh-Hans": "仅限 Pro 会员" },
  closed: {
    en: "For iPhone and iPad, with the latest version of Yingxia.", ja: "最新バージョンの映匣が入った iPhone と iPad 用です。", ko: "최신 버전의 Yingxia가 설치된 iPhone 및 iPad용입니다.",
    "zh-Hant": "適用於 iPhone 與 iPad，需要最新版映匣。", "zh-Hans": "适用于 iPhone 和 iPad，需要最新版映匣。",
  },
  pages: { en: "Pages It Changes", ja: "変更されるページ", ko: "바뀌는 페이지", "zh-Hant": "會改變的頁面", "zh-Hans": "会改变的页面" },
  uses: { en: "People Use It", ja: "人が使用", ko: "명이 사용", "zh-Hant": "人在用", "zh-Hans": "人在用" },
  likes: { en: "Likes", ja: "いいね", ko: "좋아요", "zh-Hant": "喜歡", "zh-Hans": "喜欢" },
  version: { en: "Version", ja: "バージョン", ko: "버전", "zh-Hant": "版本", "zh-Hans": "版本" },
  updated: { en: "Updated", ja: "更新日", ko: "업데이트", "zh-Hant": "更新", "zh-Hans": "更新" },
  brand: { en: "Yingxia", ja: "映匣", ko: "Yingxia", "zh-Hant": "映匣", "zh-Hans": "映匣" },
} satisfies Record<string, Record<Lang, string>>;

// The app's own names (PlayerLayoutsView.name).
const PAGES: Record<string, Record<Lang, string>> = {
  player: { en: "Player", ja: "プレーヤー", ko: "플레이어", "zh-Hant": "播放器", "zh-Hans": "播放器" },
  "watch-now": { en: "Watch Now", ja: "今すぐ観る", ko: "지금 보기", "zh-Hant": "立即觀看", "zh-Hans": "现在观看" },
  explore: { en: "Discover", ja: "見つける", ko: "둘러보기", "zh-Hant": "探索", "zh-Hans": "发现" },
  detail: { en: "Title Page", ja: "作品ページ", ko: "작품 페이지", "zh-Hant": "影片詳情頁", "zh-Hans": "影片详情页" },
  watch: { en: "Video Page", ja: "動画の詳細ページ", ko: "비디오 페이지", "zh-Hant": "視訊詳情頁", "zh-Hans": "视频详情页" },
  album: { en: "Album Page", ja: "アルバムページ", ko: "앨범 페이지", "zh-Hant": "專輯詳情頁", "zh-Hans": "专辑详情页" },
  artist: { en: "Artist Page", ja: "アーティストページ", ko: "아티스트 페이지", "zh-Hant": "藝人詳情頁", "zh-Hans": "艺人详情页" },
  book: { en: "Book Page", ja: "本のページ", ko: "책 페이지", "zh-Hant": "書籍詳情頁", "zh-Hans": "书籍详情页" },
  comic: { en: "Comic Page", ja: "マンガの詳細", ko: "만화 정보", "zh-Hant": "漫畫詳情", "zh-Hans": "漫画详情" },
  "music-player": { en: "Music Player", ja: "ミュージックプレーヤー", ko: "음악 플레이어", "zh-Hant": "音樂播放器", "zh-Hans": "音乐播放器" },
  music: { en: "Music", ja: "ミュージック", ko: "음악", "zh-Hant": "音樂", "zh-Hans": "音乐" },
  comics: { en: "Manga", ja: "漫画", ko: "만화", "zh-Hant": "漫畫", "zh-Hans": "漫画" },
  books: { en: "Novels", ja: "小説", ko: "소설", "zh-Hant": "小說", "zh-Hans": "小说" },
};

// The albums of src/layouts/songs.ts, all CC BY 4.0: what, by whom, whose cover, where.
const ALBUMS = [
  ["Let Yourself Be Huge", "Cloudkicker", "Three Bears Design", "https://cloudkicker.bandcamp.com/album/let-yourself-be-huge"],
  ["Slam Funk", "Broke For Free", "", "https://brokeforfree.bandcamp.com/album/slam-funk"],
  ["Unending", "Cloudkicker", "Suruchi, Charlie Wagers", "https://cloudkicker.bandcamp.com/album/unending"],
  ["The Wake", "Josh Woodward", "", "https://joshwoodward.bandcamp.com/album/the-wake"],
  ["Cylinders", "Chris Zabriskie", "Patrick Scott Bell", "https://chriszabriskie.bandcamp.com/album/cylinders"],
  ["Library Songs 6", "Scott Buckley", "", "https://scottbuckley.bandcamp.com/album/library-songs-6"],
];

const CSS = `
.ly{position:relative;border-radius:32px;overflow:hidden;background:#29292b;color:#fff;display:grid;grid-template-columns:minmax(0,340px) minmax(0,1fr);gap:8px;align-items:center;isolation:isolate}
.ly .glow{position:absolute;inset:-25%;width:150%;height:150%;object-fit:cover;filter:blur(70px) saturate(1.25);z-index:-2}
.ly::before{content:"";position:absolute;inset:0;background:linear-gradient(90deg,rgba(0,0,0,.6),rgba(0,0,0,.28));z-index:-1}
.ly .say{padding:44px 12px 44px 40px}
.ly .kind{margin:0;font-size:14px;font-weight:600;opacity:.8}
.ly h1{margin:6px 0 0;font-size:48px;line-height:1.08;font-weight:600;letter-spacing:-.03em;overflow-wrap:anywhere}
.ly h1:lang(zh),.ly h1:lang(ja),.ly h1:lang(ko){letter-spacing:0}
.ly .byline{color:#fff;margin-top:16px}
.ly .about{margin:18px 0 0;font-size:17px;opacity:.9;overflow-wrap:anywhere}
.ly .btn.big{margin-top:26px;background:#fff;color:#1d1d1f;min-height:48px}
.ly .btn.big:hover{background:#ececef}
.ly .hint{text-wrap:pretty;margin:14px 0 0;font-size:13px;opacity:.78;max-width:320px}
.ly .row{display:flex;gap:22px;align-items:center;overflow-x:auto;scroll-snap-type:x proximity;scroll-padding-left:28px;padding:44px 40px 36px 28px;margin:0;scrollbar-width:none}
.ly .row::-webkit-scrollbar{display:none}
.ly .row:focus-visible{outline:3px solid #fff;outline-offset:-6px;border-radius:32px}
.ly figure{margin:0;flex:none;scroll-snap-align:start;text-align:center}
.ly figure img{width:232px;aspect-ratio:402/874;object-fit:cover;background:#1c1c1e;border-radius:34px;border:5px solid #121213;box-shadow:0 0 0 1px rgba(255,255,255,.3),0 22px 44px rgba(0,0,0,.4)}
.ly figure.side img{width:420px;aspect-ratio:874/402;border-radius:28px}
.ly figure.live .phone{position:relative;box-sizing:content-box;width:272px;height:591px;max-width:none;border-radius:42px;overflow:hidden;background:#000;border:5px solid #121213;box-shadow:0 0 0 1px rgba(255,255,255,.3),0 22px 44px rgba(0,0,0,.4)}
.ly figure.live img{position:absolute;inset:0;width:100%;height:100%;border:0;border-radius:0;box-shadow:none}
.ly figure.live iframe{position:absolute;left:0;top:0;width:402px;height:874px;border:0;transform:scale(.67662);transform-origin:0 0;opacity:0;transition:opacity .5s}
.ly figure.live.on iframe{opacity:1}
.ly .go{margin-top:20px}
/* One phone: the words and the phone share the card evenly, each in the middle of its half. */
.ly.one{grid-template-columns:minmax(0,1fr) minmax(0,1fr);gap:0}
.ly.one .say{padding:44px 24px 44px 64px}
.ly.one h1{font-size:54px;text-wrap:balance}
.ly.one .about{font-size:19px;max-width:400px}
.ly.one .hint{max-width:360px}
.ly.one .row{justify-content:center;padding:44px 40px 36px}
/* The light of the first song, which the preview opens with: a dark layout would leave the card black. */
.ly.one:has(.live)::before{background:radial-gradient(75% 95% at 76% 48%,rgba(226,132,98,.6),rgba(150,70,82,.26) 55%,transparent),linear-gradient(90deg,rgba(0,0,0,.45),rgba(0,0,0,.2))}
.ly .cost+.cost{margin-left:8px}
.ly .cost{display:inline-flex;align-items:center;gap:6px;margin-top:20px;padding:6px 14px;border-radius:99px;background:linear-gradient(100deg,#f8dc8f,#c98f2e);color:#3a2606;font-size:15px;font-weight:700}
.ly figcaption{margin-top:14px;font-size:15px;font-weight:600;opacity:.88}
.lf{display:flex;flex-wrap:wrap;gap:20px 56px;margin:40px 0 0}
.lf dt{color:var(--sub);font-size:14px}
.lf dd{margin:0;font-size:24px;font-weight:600;font-variant-numeric:tabular-nums}
.lf div{display:flex;flex-direction:column-reverse}
.lc{margin:28px 0 0;color:var(--sub);font-size:13px;line-height:1.6;max-width:760px}
.lc a{color:inherit;text-decoration:underline;text-underline-offset:2px}
.lp{margin:0;color:var(--sub);font-size:17px}
@media (max-width:820px){
  .ly{grid-template-columns:minmax(0,1fr);border-radius:26px;gap:0}
  .ly::before{background:linear-gradient(180deg,rgba(0,0,0,.55),rgba(0,0,0,.25))}
  .ly .say{padding:28px 22px 0}
  .ly h1{font-size:38px}
  .ly .btn.big{width:100%}
  .ly .hint{max-width:none}
  .ly.one{grid-template-columns:minmax(0,1fr)}
  .ly.one:has(.live)::before{background:radial-gradient(130% 60% at 50% 68%,rgba(226,132,98,.58),rgba(150,70,82,.24) 60%,transparent)}
  .ly.one .say{padding:28px 22px 0}
  .ly.one h1{font-size:38px}
  .ly.one .about{font-size:17px;max-width:none}
  .ly.one .hint{max-width:none}
  .ly .row,.ly.one .row{padding:28px 22px;gap:16px;scroll-padding-left:22px}
  .ly figure img{width:206px;border-radius:30px}
  .ly figure.side img{width:290px;border-radius:20px}
  .lf{gap:18px 36px;margin-top:30px}
}
`;

export function layoutPage(layout: SharedLayout, lang: Lang, t: Tools) {
  const { esc, fill } = t, said = layout.words?.[lang];
  const title = said?.title || layout.title, about = said?.summary || layout.summary;
  const person = layout.person, name = person ? t.name(person.name) : STRINGS.brand[lang];
  const pageName = (page: string) => PAGES[page]?.[lang] ?? "";
  const shots = layout.shots.filter((shot) => t.https(shot.url) && PAGES[shot.page]);
  const byline = person
    ? `<a class="byline"${person.id ? ` href="/u/${esc(person.id)}"` : ""}>${t.avatar(person, 36)}<span><strong>${esc(name)}</strong>${t.tier(person.tier)}</span></a>`
    : `<div class="byline"><strong>${esc(name)}</strong></div>`;
  const number = new Intl.NumberFormat(lang, { notation: "compact" });
  const fact = (value: string, label: string) => `<div><dt>${esc(label)}</dt><dd>${esc(value)}</dd></div>`;
  const live = !layout.price && !layout.pro && layout.pages.includes("music-player") ? shots.find((shot) => shot.page === "music-player") : undefined;
  // The picture stays until it runs, and when it can't.
  const first = live ? `<figure class="live"><div class="phone"><img src="${esc(live.url)}" alt="${esc(pageName(live.page))}"><iframe src="/l/${esc(layout.id.replace(/^l-/, ""))}/live" sandbox="allow-scripts" title="${esc(STRINGS.live[lang])}" tabindex="-1"></iframe></div><figcaption>${esc(STRINGS.live[lang])}</figcaption></figure>` : "";
  const phones = first + shots.filter((shot) => shot !== live).map((shot, index) =>
    `<figure${shot.page === "player" ? ' class="side"' : ""}><img src="${esc(shot.url)}" alt="${esc(pageName(shot.page))}"${index > 2 ? ' loading="lazy"' : ""}><figcaption aria-hidden="true">${esc(pageName(shot.page))}</figcaption></figure>`).join("");
  const credits = `<p class="lc">${esc(STRINGS.albums[lang])}: ${ALBUMS.map(([album, artist, art, url]) => `<a href="${url}" rel="noopener">${esc(album)}</a>, ${esc(artist)}${art ? ` (${esc(art)})` : ""}`).join(" · ")}. <a href="https://creativecommons.org/licenses/by/4.0/" rel="license noopener">CC BY 4.0</a>, ${esc(STRINGS.resized[lang])}.</p>`;
  const body = `
<div class="ly${shots.length === 1 ? " one" : ""}">${shots[0] ? `<img class="glow" src="${esc(shots[0].url)}" alt="">` : ""}
  <div class="say"><p class="kind">${esc(STRINGS.kind[lang])}</p><h1>${esc(title)}</h1>${byline}
    ${about ? `<p class="about">${esc(about)}</p>` : ""}
    ${layout.pro ? `<div class="cost">${esc(STRINGS.pro[lang])}</div>` : ""}${layout.price ? `<div class="cost"><span aria-hidden="true">★</span>${esc(lang === "en" && layout.price === 1 ? "1 point" : fill(STRINGS.price[lang], { n: layout.price.toLocaleString(lang) }))}</div>` : ""}<div class="go"><a class="btn big" href="yingxia://layout/${esc(layout.id)}">${esc(STRINGS.open[lang])}</a></div>
    <p class="hint">${esc((layout.price || layout.pro ? STRINGS.closed : STRINGS.hint)[lang])}</p></div>
  <div class="row" tabindex="0" role="region" aria-label="${esc(STRINGS.pages[lang])}">${phones}</div>
</div>
<dl class="lf">${layout.uses > 0 ? fact(number.format(layout.uses), STRINGS.uses[lang]) : ""}${layout.likes > 0 ? fact(number.format(layout.likes), STRINGS.likes[lang]) : ""}${fact(String(layout.version), STRINGS.version[lang])}${fact(t.date(layout.updated), STRINGS.updated[lang])}</dl>
<section><h2>${esc(STRINGS.pages[lang])}</h2><p class="lp">${esc(layout.pages.map(pageName).filter(Boolean).join(" · "))}</p>${live ? credits : ""}</section>
${t.cta()}`;
  return { title: fill(person ? STRINGS.title[lang] : STRINGS.own[lang], { title, name }), description: about || layout.pages.map(pageName).filter(Boolean).join(" · "), image: shots[0]?.url ?? "", css: CSS, body, script: live ? SCRIPT : undefined };
}

const SCRIPT = `addEventListener("message",(e)=>{const f=document.querySelector(".live iframe");if(!f||e.source!==f.contentWindow)return;const s=e.data&&e.data.layoutPreview;if(s==="ready"){f.parentNode.parentNode.classList.add("on");f.removeAttribute("tabindex")}else if(s==="failed")f.remove()})`;

/** The frame: the layout's scripts are by people nobody knows, so it has an origin of its own (`sandbox`), reaches no network and can
 * only be shown by this site. */
export function livePage(origin: string, id: string, source: { files: Record<string, string>; assets: Record<string, string> }, lang: Lang): Response {
  const assets = Object.fromEntries(Object.entries(source.assets ?? {}).map(([path, name]) => [path, `/l/${id}/asset/${name}`]));
  const given = JSON.stringify({ files: source.files, assets, language: lang }).replace(/</g, "\\u003c");
  const html = `<!doctype html><html lang="${lang}"><head><meta charset="utf-8"><meta name="viewport" content="width=402"><meta name="robots" content="noindex"><meta name="color-scheme" content="dark"><meta name="darkreader-lock"><style id="own">
*{-webkit-tap-highlight-color:transparent}html,body{margin:0;height:100%;overflow:hidden;background:#000;color:#fff;font-family:-apple-system,system-ui,"Segoe UI",sans-serif;-webkit-user-select:none;user-select:none;-webkit-font-smoothing:antialiased}
button{background:none;border:0;padding:0;margin:0;color:inherit;font:inherit;cursor:pointer}button:active{opacity:.6}[hidden]{display:none!important}*{scrollbar-width:none}
.glass{-webkit-backdrop-filter:blur(18px) saturate(1.5);backdrop-filter:blur(18px) saturate(1.5);box-shadow:inset 0 0 0 1px #ffffff26,inset 0 1px 0 #ffffff40}
.bar{position:fixed;inset:0 0 auto;height:59px;z-index:9;pointer-events:none;font-size:17px;font-weight:600}.bar b{position:absolute;left:52px;top:20px;font-weight:600}.bar i{position:absolute;left:50%;top:14px;width:122px;height:36px;margin-left:-61px;border-radius:20px;background:#000}.bar u{position:absolute;left:50%;top:70px;width:36px;height:5px;margin-left:-18px;border-radius:3px;background:#ffffff66}
</style></head><body><div class="bar"><b>9:41</b><i></i><u></u></div><script type="application/json" id="layout">${given}</script><script src="/share/layout.js"></script></body></html>`;
  return new Response(html, { headers: {
    "content-type": "text/html; charset=utf-8", "cache-control": "public, max-age=300", "x-content-type-options": "nosniff", "referrer-policy": "no-referrer",
    "content-security-policy": `sandbox allow-scripts; default-src 'none'; script-src ${origin}/share/layout.js 'unsafe-eval'; style-src 'unsafe-inline'; img-src data: ${origin}/l/${id}/asset/; frame-ancestors ${origin}; form-action 'none'; base-uri 'none'`,
  } });
}
