// The website's only server code: the pages people share from the app's Audiences (all else is the Vite build,
// served as static assets).
//   /u/<person id>   someone's profile: what they recommend (with their notes) and what they watched lately
//   /r/<id>          one recommendation: a film or show and the note that came with it
//   /y/<id>          someone's year: what they watched, played and read (worker/recap.ts)
//   /p/<id>          a playlist shared from the Music page: its songs, and a button that opens it in the app to import
//   /l/<id>          a layout of the store: its pages, and a button that opens it in the app (worker/layout.ts)
// Data: yingxia-accounts (GET /v1/people/<id>, /v1/recommendations/<id>, /v1/playlists/<id>; private repo
// jo32/yingxia-accounts, src/recommend.ts and src/music.ts) and yingxia-tmdb (GET /v1/details, pictures through /v1/proxy/ so they load where TMDB's hosts
// are blocked). Pages are kept at the edge for a few minutes, the TMDB details for a day.

import { layoutPage, livePage, type SharedLayout } from "./layout";
import { recapPage, type Recap } from "./recap";

// ACCOUNTS_ORIGIN: only for local QA (.dev.vars), a yingxia-accounts test server instead of the live one. TMDB_ORIGIN: the same for title details.
interface Env { ASSETS: { fetch: (request: Request) => Promise<Response> }; ACCOUNTS_ORIGIN?: string; TMDB_ORIGIN?: string }

let ACCOUNTS = "https://yingxia-accounts.getmegaportal.com";
const TMDB = "https://yingxia-tmdb.getmegaportal.com";
let DETAILS = TMDB;
const PAGE_SECONDS = 300;
const DETAILS_SECONDS = 86400;
const PROFILE_RECS = 12;
const PROFILE_WATCHED = 18;
const PROFILE_ROW = 12; // songs, and books, on /u/<id>

type Lang = "en" | "ja" | "ko" | "zh-Hant" | "zh-Hans";
const LANGS: Lang[] = ["en", "ja", "ko", "zh-Hant", "zh-Hans"];
const HOME: Record<Lang, string> = { en: "/", ja: "/ja/", ko: "/ko/", "zh-Hant": "/zh-hant/", "zh-Hans": "/zh-hant/" };
const TMDB_LANG: Record<Lang, string> = { en: "en-US", ja: "ja-JP", ko: "en-US", "zh-Hant": "zh-TW", "zh-Hans": "zh-CN" };
const OG_IMAGE: Record<Lang, string> = { en: "en", ja: "ja", ko: "ko", "zh-Hant": "zh-Hant", "zh-Hans": "zh-Hant" };

const STRINGS = {
  brand: { en: "Yingxia", ja: "映匣", ko: "Yingxia", "zh-Hant": "映匣", "zh-Hans": "映匣" },
  getApp: { en: "Get the App", ja: "アプリを入手", ko: "앱 받기", "zh-Hant": "取得 App", "zh-Hans": "获取 App" },
  ctaTitle: { en: "Watch more with Yingxia.", ja: "映匣で、もっと観よう。", ko: "Yingxia로 더 많이 보세요.", "zh-Hant": "用映匣，看更多。", "zh-Hans": "用映匣，看更多。" },
  ctaText: {
    en: "A free video player for iPhone, iPad, Mac and Apple TV.",
    ja: "iPhone、iPad、Mac、Apple TV のための無料ビデオプレーヤー。",
    ko: "iPhone, iPad, Mac, Apple TV를 위한 무료 비디오 플레이어.",
    "zh-Hant": "適用於 iPhone、iPad、Mac 與 Apple TV 的免費影片播放器。",
    "zh-Hans": "适用于 iPhone、iPad、Mac 和 Apple TV 的免费视频播放器。",
  },
  recommends: { en: "{name} recommends", ja: "{name}さんのおすすめ", ko: "{name}님의 추천", "zh-Hant": "{name} 推薦", "zh-Hans": "{name} 推荐" },
  recommendsTitle: { en: "{name} recommends {title}", ja: "{name}さんのおすすめ：{title}", ko: "{name}님의 추천: {title}", "zh-Hant": "{name} 推薦《{title}》", "zh-Hans": "{name} 推荐《{title}》" },
  moreFrom: { en: "More from {name}", ja: "{name}さんのページ", ko: "{name}님의 페이지", "zh-Hant": "{name} 的更多推薦", "zh-Hans": "{name} 的更多推荐" },
  profileTitle: { en: "{name} on Yingxia", ja: "映匣の{name}さん", ko: "Yingxia의 {name}님", "zh-Hant": "{name} 在映匣", "zh-Hans": "{name} 在映匣" },
  recSection: { en: "Recommends", ja: "おすすめ", ko: "추천", "zh-Hant": "推薦", "zh-Hans": "推荐" },
  watchedSection: { en: "Watched Lately", ja: "最近観たもの", ko: "최근 본 작품", "zh-Hant": "最近看過", "zh-Hans": "最近看过" },
  playedSection: { en: "Played Lately", ja: "最近聴いたもの", ko: "최근 들은 곡", "zh-Hant": "最近聽過", "zh-Hans": "最近听过" },
  readSection: { en: "Read Lately", ja: "最近読んだもの", ko: "최근 읽은 작품", "zh-Hant": "最近讀過", "zh-Hans": "最近读过" },
  historyPrivate: {
    en: "{name} keeps their watch history private.", ja: "{name}さんは視聴履歴を非公開にしています。", ko: "{name}님은 시청 기록을 비공개로 해 두었습니다.",
    "zh-Hant": "{name} 未公開觀看記錄。", "zh-Hans": "{name} 未公开观看记录。",
  },
  nothingYet: { en: "Nothing here yet.", ja: "まだ何もありません。", ko: "아직 아무것도 없습니다.", "zh-Hant": "這裡還沒有內容。", "zh-Hans": "这里还没有内容。" },
  memberSince: { en: "Member since {date}", ja: "{date}からのメンバー", ko: "{date}부터 회원", "zh-Hant": "{date} 加入", "zh-Hans": "{date} 加入" },
  watchedCount: { en: "{n} watched", ja: "{n} 本を視聴", ko: "{n}편 시청", "zh-Hant": "看過 {n} 部", "zh-Hans": "看过 {n} 部" },
  recCount: { en: "{n} recommended", ja: "{n} 本をおすすめ", ko: "{n}편 추천", "zh-Hant": "推薦 {n} 部", "zh-Hans": "推荐 {n} 部" },
  finished: { en: "Finished", ja: "視聴済み", ko: "다 봄", "zh-Hant": "已看完", "zh-Hans": "已看完" },
  episode: { en: "S{s} E{e}", ja: "S{s} E{e}", ko: "S{s} E{e}", "zh-Hant": "第 {s} 季第 {e} 集", "zh-Hans": "第 {s} 季第 {e} 集" },
  viewer: { en: "Yingxia Viewer", ja: "映匣ユーザー", ko: "Yingxia 사용자", "zh-Hant": "映匣觀眾", "zh-Hans": "映匣观众" },
  goneTitle: { en: "This page isn’t available", ja: "このページは表示できません", ko: "이 페이지를 볼 수 없습니다", "zh-Hant": "無法顯示此頁面", "zh-Hans": "无法显示此页面" },
  goneText: {
    en: "It may have been removed, or its owner stopped sharing.", ja: "削除されたか、共有が停止された可能性があります。", ko: "삭제되었거나 공유가 중지되었을 수 있습니다.",
    "zh-Hant": "它可能已被刪除，或分享者已停止分享。", "zh-Hans": "它可能已被删除，或分享者已停止分享。",
  },
  home: { en: "Yingxia home", ja: "映匣ホーム", ko: "Yingxia 홈", "zh-Hant": "映匣首頁", "zh-Hans": "映匣首页" },
  errorTitle: { en: "Something went wrong", ja: "問題が発生しました", ko: "문제가 발생했습니다", "zh-Hant": "出了點問題", "zh-Hans": "出了点问题" },
  errorText: { en: "Please try again in a moment.", ja: "しばらくしてからもう一度お試しください。", ko: "잠시 후 다시 시도해 주세요.", "zh-Hant": "請稍後再試。", "zh-Hans": "请稍后再试。" },
  movie: { en: "Film", ja: "映画", ko: "영화", "zh-Hant": "電影", "zh-Hans": "电影" },
  tv: { en: "Series", ja: "シリーズ", ko: "시리즈", "zh-Hant": "劇集", "zh-Hans": "剧集" },
  minutes: { en: "{n} min", ja: "{n}分", ko: "{n}분", "zh-Hant": "{n} 分鐘", "zh-Hans": "{n} 分钟" },
  playlist: { en: "Playlist", ja: "プレイリスト", ko: "플레이리스트", "zh-Hant": "歌單", "zh-Hans": "歌单" },
  playlistTitle: { en: "{title}, a playlist by {name}", ja: "{name}さんのプレイリスト「{title}」", ko: "{name}님의 플레이리스트 「{title}」", "zh-Hant": "{name} 分享的歌單《{title}》", "zh-Hans": "{name} 分享的歌单《{title}》" },
  sharedBy: { en: "Shared by {name}", ja: "{name}さんが共有", ko: "{name}님이 공유", "zh-Hant": "{name} 分享", "zh-Hans": "{name} 分享" },
  songCount: { en: "{n} songs", ja: "{n} 曲", ko: "{n}곡", "zh-Hant": "{n} 首歌", "zh-Hans": "{n} 首歌" },
  openInApp: { en: "Open in Yingxia", ja: "映匣で開く", ko: "Yingxia에서 열기", "zh-Hant": "在映匣中打開", "zh-Hans": "在映匣中打开" },
  importHint: {
    en: "Open it in Yingxia on iPhone, iPad or Mac to import the songs. On Apple TV, paste this page's link under Music › Import Playlist.",
    ja: "iPhone、iPad、Mac の映匣で開くと曲を読み込めます。Apple TV では、このページのリンクを「ミュージック › プレイリストを読み込む」に貼り付けてください。",
    ko: "iPhone, iPad, Mac의 Yingxia에서 열면 곡을 가져올 수 있습니다. Apple TV에서는 이 페이지의 링크를 음악 › 플레이리스트 가져오기에 붙여 넣으세요.",
    "zh-Hant": "在 iPhone、iPad 或 Mac 上用映匣打開，即可匯入這些歌曲。在 Apple TV 上，把本頁連結貼到「音樂 › 匯入歌單」。",
    "zh-Hans": "在 iPhone、iPad 或 Mac 上用映匣打开，即可导入这些歌曲。在 Apple TV 上，把本页链接粘贴到“音乐 › 导入歌单”。",
  },
  musicCtaTitle: { en: "Listen with Yingxia.", ja: "映匣で、もっと聴こう。", ko: "Yingxia로 더 많이 들으세요.", "zh-Hant": "用映匣，聽更多。", "zh-Hans": "用映匣，听更多。" },
  musicCtaText: {
    en: "A free player for music and video on iPhone, iPad, Mac and Apple TV.",
    ja: "iPhone、iPad、Mac、Apple TV のための無料の音楽・ビデオプレーヤー。",
    ko: "iPhone, iPad, Mac, Apple TV를 위한 무료 음악·비디오 플레이어.",
    "zh-Hant": "適用於 iPhone、iPad、Mac 與 Apple TV 的免費音樂與影片播放器。",
    "zh-Hans": "适用于 iPhone、iPad、Mac 和 Apple TV 的免费音乐与视频播放器。",
  },
} satisfies Record<string, Record<Lang, string>>;
type Key = keyof typeof STRINGS;

const esc = (value: unknown) => String(value ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]!);
const fill = (text: string, values: Record<string, string | number>) => text.replace(/\{(\w+)\}/g, (_, key) => String(values[key] ?? ""));

function pickLang(request: Request): Lang {
  const asked = new URL(request.url).searchParams.get("lang")?.toLowerCase();
  const named = LANGS.find((lang) => lang.toLowerCase() === asked);
  if (named) return named;
  for (const part of (request.headers.get("accept-language") ?? "").toLowerCase().split(",")) {
    const tag = part.split(";")[0].trim();
    if (tag.startsWith("zh")) return /hant|tw|hk|mo/.test(tag) ? "zh-Hant" : "zh-Hans";
    if (tag.startsWith("ja")) return "ja";
    if (tag.startsWith("ko")) return "ko";
    if (tag.startsWith("en")) return "en";
  }
  return "en";
}

// ---- Data -------------------------------------------------------------------------------------------------------

interface Person { id: string | null; name: string; avatar: string | null; tier: string }
interface Rec { id: string; work: string; note: string; created: number; updated: number }
interface Watched { work: string; last: number; progress: number | null; season: number | null; episode: number | null }
interface Listened { key: string; last: number; plays: number; info: Song }
interface Read { key: string; kind: "novel" | "comic"; title: string; author: string | null; cover: string | null; last: number; chapter: number | null; chapters: number | null }
interface Profile {
  id: string; name: string; avatar: string | null; tier: string; memberSince: number | null; history?: boolean;
  watched: { count: number; items: Watched[] } | null; listened?: { count: number; items: Listened[] } | null; read?: { count: number; items: Read[] } | null; recommendations?: { count: number; items: Rec[] };
}
interface Song { title: string; artists: string[]; album?: string; duration?: number; artwork?: string }
interface SharedPlaylist { id: string; name: string; count: number; tracks: Song[]; created: number; updated: number; person: Person }
interface Details {
  mediaType: "movie" | "tv"; id: number; name: string; originalName?: string; overview?: string; year?: number; genres?: string[];
  runtime?: number; rating?: number; poster?: string; backdrop?: string; logo?: string; link?: string; trailer?: string; // an IMDb title
}

class Missing extends Error {}

async function getJSON<T>(url: string): Promise<T> {
  const response = await fetch(url, { headers: { accept: "application/json" } });
  if (response.status === 404 || response.status === 403) throw new Missing(String(response.status));
  if (!response.ok) throw new Error(`${response.status} from ${new URL(url).host}`);
  return response.json() as Promise<T>;
}

// TMDB details of a work, kept a day at this edge (yingxia-tmdb limits lookups per address).
async function details(work: string, lang: Lang, origin: string): Promise<Details | null> {
  const [type, id] = work.split(":");
  const key = new Request(`${origin}/__share-cache/details2/${type}/${id}/${TMDB_LANG[lang]}`);
  const cache = (caches as unknown as { default: Cache }).default;
  const kept = await cache.match(key);
  if (kept) return kept.json();
  try {
    const value = await getJSON<Omit<Details, "trailer"> & { trailer?: { site: string; key: string } }>(`${DETAILS}/v1/details?type=${type}&id=${id}&language=${TMDB_LANG[lang]}`);
    const slim: Details = {
      mediaType: value.mediaType, id: value.id, name: value.name, originalName: value.originalName, overview: value.overview, year: value.year,
      genres: (value.genres ?? []).slice(0, 3), runtime: value.runtime, rating: value.rating, poster: value.poster, backdrop: value.backdrop,
      logo: value.logo, link: value.link, trailer: value.trailer?.site === "IMDb" ? value.trailer.key : undefined,
    };
    await cache.put(key, Response.json(slim, { headers: { "cache-control": `public, max-age=${DETAILS_SECONDS}` } }));
    return slim;
  } catch {
    return null;
  }
}

// TMDB pictures go through yingxia-tmdb's relay, in the size asked for.
const picture = (url: string | undefined, size: string) =>
  url ? url.replace(/^https:\/\/image(s)?\.tmdb\.org\/t\/p\/[a-z0-9_]+\//, `${TMDB}/v1/proxy/image$1.tmdb.org/t/p/${size}/`) : "";

// ---- Page parts ----------------------------------------------------------------------------------------------------

const CSS = `
@font-face{font-family:Inter;font-weight:400;font-display:swap;src:url(/share/fonts/inter-400.woff2) format("woff2")}
@font-face{font-family:Inter;font-weight:600;font-display:swap;src:url(/share/fonts/inter-600.woff2) format("woff2")}
@font-face{font-family:"Instrument Serif";font-style:italic;font-display:swap;src:url(/share/fonts/instrument-serif-italic.woff2) format("woff2")}
:root{--ink:#1d1d1f;--sub:#6e6e73;--card:#f5f5f7;--line:rgba(0,0,0,.08);--blue:#0071e3;--link:#0066cc;--serif:"Instrument Serif","Iowan Old Style",Georgia,"Songti SC","Hiragino Mincho ProN",serif;
--gold:linear-gradient(135deg,#f6dc8c,#c9973a);--violet:linear-gradient(135deg,#c4b5fd,#7c3aed)}
*{box-sizing:border-box}
body{margin:0;background:#fff;color:var(--ink);font:17px/1.47 Inter,-apple-system,BlinkMacSystemFont,"Helvetica Neue","PingFang SC","PingFang TC","Hiragino Sans","Apple SD Gothic Neo",sans-serif;-webkit-font-smoothing:antialiased;letter-spacing:-.01em}
a{color:var(--link);text-decoration:none}
img{display:block}
.nav{position:sticky;top:0;z-index:5;background:rgba(255,255,255,.82);-webkit-backdrop-filter:saturate(180%) blur(20px);backdrop-filter:saturate(180%) blur(20px);border-bottom:1px solid var(--line)}
.nav .in{max-width:1024px;margin:0 auto;padding:0 22px;height:52px;display:flex;align-items:center;justify-content:space-between}
.brand{display:flex;gap:10px;align-items:center;color:var(--ink);font-weight:600;font-size:17px}
.brand img{width:28px;height:28px;border-radius:22%}
.btn{display:inline-flex;align-items:center;justify-content:center;gap:8px;background:var(--blue);color:#fff;border-radius:980px;padding:7px 15px;font-size:14px;font-weight:600;white-space:nowrap}
.btn:hover{background:#0077ed}
.btn.big{padding:12px 24px;font-size:17px}
.btn.plain{background:none;color:var(--link);padding:12px 8px}
.btn.plain:hover{text-decoration:underline}
main{max-width:1024px;margin:0 auto;padding:28px 22px 72px}
.hero{position:relative;border-radius:28px;overflow:hidden;background:#111;color:#fff;min-height:460px;display:flex;align-items:flex-end}
.hero .bg{position:absolute;inset:0;width:100%;height:100%;object-fit:cover}
.hero::after{content:"";position:absolute;inset:0;background:linear-gradient(90deg,rgba(0,0,0,.5),rgba(0,0,0,0) 65%),linear-gradient(180deg,rgba(0,0,0,0) 30%,rgba(0,0,0,.35) 55%,rgba(0,0,0,.85) 100%)}
.hero .in{position:relative;z-index:1;display:flex;gap:28px;align-items:flex-end;padding:36px}
.poster{border-radius:14px;box-shadow:0 18px 40px rgba(0,0,0,.35);background:#2a2a2c;object-fit:cover;aspect-ratio:2/3}
.hero .poster{width:168px;flex:none}
.hero h1{margin:0;font-size:48px;line-height:1.06;font-weight:600;letter-spacing:-.03em}
.hero .orig{margin:6px 0 0;font-size:17px;opacity:.72}
.meta{display:flex;flex-wrap:wrap;gap:6px 14px;margin-top:14px;font-size:15px;opacity:.88}
.chip{display:inline-flex;align-items:center;gap:6px;padding:3px 10px;border-radius:980px;background:rgba(255,255,255,.18);font-weight:600;font-size:13px}
.quote{max-width:820px;margin:56px auto 0;text-align:center}
.quote blockquote{margin:0;font-family:var(--serif);font-style:italic;font-size:var(--qsize,40px);line-height:1.18;letter-spacing:-.01em;white-space:pre-line;overflow-wrap:anywhere}
.quote blockquote::before{content:"\\201C";display:block;font-size:96px;line-height:.6;height:40px;color:#d2d2d7}
.byline{display:inline-flex;align-items:center;gap:12px;margin-top:28px;color:var(--ink);text-align:left}
.byline .when{display:block;color:var(--sub);font-size:14px}
.avatar{border-radius:50%;object-fit:cover;background:var(--card);flex:none}
.initial .avatar{position:absolute;inset:0;width:100%!important;height:100%!important}
.initial{position:relative;overflow:hidden;display:grid;place-items:center;border-radius:50%;background:linear-gradient(135deg,#8e8e93,#48484a);color:#fff;font-weight:600;flex:none}
.tier{display:inline-block;margin-left:8px;padding:2px 8px;border-radius:980px;font-size:11px;font-weight:600;letter-spacing:.04em;color:#3b2a05;background:var(--gold);vertical-align:2px}
.tier.core{color:#fff;background:var(--violet)}
.cjk{font-style:normal!important;font-family:"Songti SC","STSong","Hiragino Mincho ProN","AppleMyungjo","Noto Serif CJK SC","Source Han Serif SC",serif!important;font-weight:500;letter-spacing:0!important}
.quote blockquote.cjk{font-size:calc(var(--qsize,40px)*.82);line-height:1.4}
.rec q.cjk{font-size:18px;line-height:1.5}
.cta h2.cjk{font-size:34px}
.rec .ov{display:-webkit-box;-webkit-line-clamp:4;-webkit-box-orient:vertical;overflow:hidden;margin:10px 0 0;color:var(--sub);font-size:14px}
.overview{max-width:720px;margin:40px auto 0;color:var(--sub);font-size:17px;text-align:center}
.cta{margin:64px auto 0;max-width:820px;background:var(--card);border-radius:28px;padding:44px 28px;text-align:center}
.cta img{width:72px;height:72px;margin:0 auto;border-radius:22%}
.cta h2{margin:18px 0 6px;font-family:var(--serif);font-style:italic;font-weight:400;font-size:40px;line-height:1.1}
.cta p{margin:0 0 22px;color:var(--sub)}
.cta .row{display:flex;flex-wrap:wrap;gap:8px 16px;justify-content:center;align-items:center}
.who{text-align:center;padding:20px 0 8px}
.who .avatar,.who .initial{width:112px;height:112px;margin:0 auto;font-size:44px}
.who h1{margin:18px 0 4px;font-size:44px;line-height:1.1;font-weight:600;letter-spacing:-.03em}
.who .tier{font-size:13px;vertical-align:10px}
.who .facts{color:var(--sub);font-size:15px}
section{margin-top:56px}
section h2{font-size:28px;font-weight:600;letter-spacing:-.02em;margin:0 0 18px}
.recs{display:grid;grid-template-columns:repeat(auto-fill,minmax(440px,1fr));gap:16px}
.rec{display:flex;gap:18px;background:var(--card);border-radius:22px;padding:18px;color:var(--ink);transition:transform .2s}
.rec:hover{transform:scale(1.01)}
.rec .poster{width:96px;flex:none;box-shadow:0 6px 16px rgba(0,0,0,.14)}
.rec h3{margin:2px 0 0;font-size:19px;font-weight:600;line-height:1.25}
.rec .year{color:var(--sub);font-size:14px}
.rec q{display:-webkit-box;-webkit-line-clamp:6;-webkit-box-orient:vertical;overflow:hidden;margin-top:10px;font-family:var(--serif);font-style:italic;font-size:22px;line-height:1.22;white-space:pre-line;quotes:"\\201C" "\\201D"}
.grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(132px,1fr));gap:22px 16px}
.tile{color:var(--ink);min-width:0}
.tile .poster{width:100%;box-shadow:0 6px 16px rgba(0,0,0,.12)}
.tile .t{margin-top:8px;font-size:14px;font-weight:600;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.tile .s{font-size:13px;color:var(--sub)}
.tile .s.one{white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.tile.sq .poster{aspect-ratio:1}
.board{position:relative;overflow:hidden;background:linear-gradient(135deg,hsl(var(--h) 24% 36%),hsl(var(--h) 32% 20%))}
.board span{position:absolute;inset:0;padding:14px;color:rgba(255,255,255,.9);font-size:15px;font-weight:600;line-height:1.3;overflow:hidden}
.board img{position:absolute;inset:0;width:100%;height:100%;object-fit:cover}
.bar{height:3px;border-radius:2px;background:#e5e5ea;margin-top:6px;overflow:hidden}
.bar i{display:block;height:100%;background:var(--blue)}
.note{background:var(--card);border-radius:22px;padding:28px;text-align:center;color:var(--sub)}
.gone{min-height:60vh;display:grid;place-items:center;text-align:center}
.gone img{width:72px;height:72px;margin:0 auto;border-radius:22%}
.gone h1{margin:20px 0 8px;font-size:32px;font-weight:600}
.gone p{margin:0 0 20px;color:var(--sub)}
.pl{display:flex;gap:32px;align-items:flex-end;padding:12px 0 8px}
.pl .art{width:220px;height:220px;flex:none;border-radius:20px;overflow:hidden;background:var(--card);box-shadow:0 18px 40px rgba(0,0,0,.18);display:grid;grid-template-columns:1fr 1fr}
.pl .art img{width:100%;height:100%;object-fit:cover}
.pl .art.one{grid-template-columns:1fr}
.pl .kind{margin:0;color:var(--sub);font-size:13px;font-weight:600;letter-spacing:.06em;text-transform:uppercase}
.pl h1{margin:6px 0 10px;font-size:44px;line-height:1.08;font-weight:600;letter-spacing:-.03em;overflow-wrap:anywhere}
.pl .byline{margin-top:0}
.pl .facts{margin-top:10px;color:var(--sub);font-size:15px}
.pl .row{display:flex;flex-wrap:wrap;gap:8px 16px;align-items:center;margin-top:20px}
.pl .hint{margin:12px 0 0;color:var(--sub);font-size:13px;max-width:520px}
.songs{list-style:none;margin:40px 0 0;padding:0;border-top:1px solid var(--line)}
.songs li{display:flex;gap:14px;align-items:center;padding:10px 4px;border-bottom:1px solid var(--line)}
.songs .n{width:28px;text-align:right;color:var(--sub);font-size:14px;font-variant-numeric:tabular-nums;flex:none}
.songs img,.songs .ph{width:44px;height:44px;border-radius:8px;object-fit:cover;background:var(--card);flex:none}
.songs .x{min-width:0;flex:1}
.songs .t{font-weight:600;font-size:15px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.songs .s{color:var(--sub);font-size:13px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.songs .d{color:var(--sub);font-size:13px;font-variant-numeric:tabular-nums;flex:none}
@media (max-width:720px){.pl{flex-direction:column;align-items:flex-start;gap:20px}.pl .art{width:180px;height:180px}.pl h1{font-size:32px}}
footer{border-top:1px solid var(--line);color:var(--sub);font-size:12px;text-align:center;padding:20px}
@media (max-width:720px){
  main{padding:16px 16px 56px}
  .hero{min-height:520px;border-radius:22px}
  .hero .in{flex-direction:column;align-items:flex-start;gap:18px;padding:22px}
  .hero .poster{width:116px}
  .hero h1{font-size:34px}
  .quote{margin-top:40px}
  .quote blockquote{font-size:calc(var(--qsize,40px)*.78)}
  .cta h2{font-size:32px}
  .recs{grid-template-columns:1fr}
  .rec .poster{width:80px}
  .rec q{font-size:20px}
  .grid{grid-template-columns:repeat(3,1fr);gap:18px 12px}
  .who h1{font-size:34px}
}
`;

const ICON = "/assets/icon-192.png";

function avatarHTML(person: { name: string; avatar: string | null }, size: number, lang: Lang) {
  const name = shownName(person.name, lang);
  // The initial under the picture: a picture that won't load (a Telegram name whose photo isn't public) goes, and
  // leaves the initial, as in the app.
  const picture = person.avatar ? `<img class="avatar" src="${esc(person.avatar)}" alt="" width="${size}" height="${size}" onerror="this.remove()">` : "";
  return `<span class="initial" style="width:${size}px;height:${size}px;font-size:${Math.round(size * 0.42)}px" aria-hidden="true">${esc([...name][0] ?? "?")}${picture}</span>`;
}
const tierHTML = (tier: string) => (tier === "pro" ? `<span class="tier">PRO</span>` : tier === "core" ? `<span class="tier core">CORE</span>` : "");
const shownName = (name: string, lang: Lang) => (name.trim() ? name.trim() : STRINGS.viewer[lang]);
const date = (seconds: number, lang: Lang, monthOnly = false) =>
  new Intl.DateTimeFormat(lang, monthOnly ? { year: "numeric", month: "long" } : { year: "numeric", month: "short", day: "numeric" }).format(new Date(seconds * 1000));

function metaLine(d: Details, lang: Lang) {
  const parts = [d.year ? String(d.year) : "", STRINGS[d.mediaType === "tv" ? "tv" : "movie"][lang], ...(d.genres ?? []).slice(0, 2),
    d.runtime ? fill(STRINGS.minutes[lang], { n: d.runtime }) : ""].filter(Boolean);
  return parts.map((part) => `<span>${esc(part)}</span>`).join("") + (d.rating ? `<span class="chip">TMDB ${d.rating.toFixed(1)}</span>` : "");
}

interface Head { title: string; description: string; image: string; url: string; lang: Lang; css?: string; script?: string; bodyClass?: string; themeColor?: string; headScript?: string; module?: string }
function page(head: Head, body: string, status = 200) {
  const { title, description, image, url, lang } = head;
  const html = `<!doctype html>
<html lang="${lang}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>${esc(title)}</title>
<meta name="description" content="${esc(description)}">
<meta name="robots" content="noindex">
<link rel="icon" type="image/png" href="/assets/icon-rounded-192.png">
<link rel="apple-touch-icon" href="/assets/icon-192.png">
<meta property="og:type" content="website">
<meta property="og:site_name" content="${esc(STRINGS.brand[lang])}">
<meta property="og:title" content="${esc(title)}">
<meta property="og:description" content="${esc(description)}">
<meta property="og:url" content="${esc(url)}">
<meta property="og:image" content="${esc(image)}">
<meta name="twitter:card" content="summary_large_image">
<meta name="twitter:title" content="${esc(title)}">
<meta name="twitter:description" content="${esc(description)}">
<meta name="twitter:image" content="${esc(image)}">
<meta name="theme-color" content="${head.themeColor ?? "#ffffff"}">
<style>${CSS}${head.css ?? ""}</style>${head.headScript ? `\n<script>${head.headScript}</script>` : ""}${head.module ? `\n<script type="module" src="${head.module}" onerror="document.documentElement.classList.remove('film-on')"></script>` : ""}
</head>
<body${head.bodyClass ? ` class="${head.bodyClass}"` : ""}>
<header class="nav"><div class="in"><a class="brand" href="${HOME[lang]}"><img src="${ICON}" alt="" width="28" height="28">${esc(STRINGS.brand[lang])}</a><a class="btn" href="${HOME[lang]}#install">${esc(STRINGS.getApp[lang])}</a></div></header>
<main>${body}</main>
<footer>© ${new Date().getUTCFullYear()} ${esc(STRINGS.brand[lang])} · TMDB</footer>${head.script ? `\n<script>${head.script}</script>` : ""}
</body>
</html>`;
  return new Response(html, {
    status,
    headers: { "content-type": "text/html; charset=utf-8", "cache-control": status === 200 ? `public, max-age=${PAGE_SECONDS}` : "public, max-age=60", vary: "accept-language" },
  });
}

function cta(lang: Lang, extra = "", music = false) {
  const title = STRINGS[music ? "musicCtaTitle" : "ctaTitle"][lang], text = STRINGS[music ? "musicCtaText" : "ctaText"][lang];
  return `<div class="cta"><img src="${ICON}" alt="" width="72" height="72"><h2${CJK_LANGS.has(lang) ? ' class="cjk"' : ""}>${esc(title)}</h2><p>${esc(text)}</p>
<div class="row"><a class="btn big" href="${HOME[lang]}#install">${esc(STRINGS.getApp[lang])}</a>${extra}</div></div>`;
}

function gone(request: Request, lang: Lang, status: number, kind: "gone" | "error") {
  const title = STRINGS[kind === "gone" ? "goneTitle" : "errorTitle"][lang];
  const text = STRINGS[kind === "gone" ? "goneText" : "errorText"][lang];
  return page({ title: `${title} · ${STRINGS.brand[lang]}`, description: text, image: `${new URL(request.url).origin}/og/${OG_IMAGE[lang]}.jpg`, url: request.url, lang },
    `<div class="gone"><div><img src="${ICON}" alt="" width="72" height="72"><h1>${esc(title)}</h1><p>${esc(text)}</p><a class="btn big" href="${HOME[lang]}">${esc(STRINGS.home[lang])}</a></div></div>`, status);
}

const isCJK = (text: string) => /[\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af]/.test(text);
const CJK_LANGS = new Set<Lang>(["ja", "ko", "zh-Hant", "zh-Hans"]);
const clip = (text: string, latin: number) => { const max = isCJK(text) ? Math.round(latin / 2) : latin; return [...text].length > max ? [...text].slice(0, max).join("").trimEnd() + "…" : text; };

// Quote size by length: a short note is set big, a long one smaller.
const quoteSize = (note: string) => { const n = [...note].length; return n <= 40 ? 52 : n <= 120 ? 40 : n <= 260 ? 32 : 26; };

// ---- /r/<id> ---------------------------------------------------------------------------------------------------------

async function recommendationPage(request: Request, id: string, lang: Lang): Promise<Response> {
  const origin = new URL(request.url).origin;
  let rec: Rec & { person: Person };
  try { rec = await getJSON(`${ACCOUNTS}/v1/recommendations/${id}`); } catch (problem) { return gone(request, lang, problem instanceof Missing ? 404 : 502, problem instanceof Missing ? "gone" : "error"); }
  const d = await details(rec.work, lang, origin);
  if (!d) return gone(request, lang, 502, "error");
  const name = shownName(rec.person.name, lang);
  const title = fill(STRINGS.recommendsTitle[lang], { name, title: d.name });
  const description = rec.note || d.overview?.slice(0, 200) || d.name;
  const backdrop = picture(d.backdrop, "w1280") || picture(d.poster, "w780");
  const more = rec.person.id ? `<a class="btn plain" href="/u/${rec.person.id}">${esc(fill(STRINGS.moreFrom[lang], { name }))}</a>` : "";
  const overview = d.overview ? clip(d.overview, 320) : "";
  const byline = `<a class="byline" ${rec.person.id ? `href="/u/${rec.person.id}"` : ""}>${avatarHTML(rec.person, 48, lang)}<span><strong>${esc(fill(STRINGS.recommends[lang], { name }))}</strong>${tierHTML(rec.person.tier)}<span class="when">${esc(date(rec.updated, lang))}</span></span></a>`;
  const body = `
<div class="hero">${backdrop ? `<img class="bg" src="${esc(backdrop)}" alt="">` : ""}
  <div class="in">${d.poster ? `<img class="poster" src="${esc(picture(d.poster, "w342"))}" alt="" width="168" height="252">` : ""}
    <div><h1>${esc(d.name)}</h1>${d.originalName && d.originalName !== d.name ? `<p class="orig">${esc(d.originalName)}</p>` : ""}<div class="meta">${metaLine(d, lang)}</div></div>
  </div>
</div>
<div class="quote">${rec.note ? `<blockquote${isCJK(rec.note) ? ' class="cjk"' : ""} style="--qsize:${quoteSize(rec.note)}px">${esc(rec.note)}</blockquote>` : ""}${byline}</div>
${overview ? `<p class="overview">${esc(overview)}</p>` : ""}
${cta(lang, more)}`;
  return page({ title, description, image: backdrop || `${origin}/og/${OG_IMAGE[lang]}.jpg`, url: `${origin}/r/${id}`, lang }, body);
}

// ---- /u/<id> ---------------------------------------------------------------------------------------------------------

function progressHTML(item: Watched, lang: Lang) {
  const finished = (item.progress ?? 0) >= 90;
  const label = item.season != null && item.episode != null ? fill(STRINGS.episode[lang], { s: item.season, e: item.episode }) : finished ? STRINGS.finished[lang] : "";
  const bar = !finished && (item.progress ?? 0) > 0 ? `<div class="bar"><i style="width:${Math.max(4, Math.min(100, item.progress ?? 0)).toFixed(0)}%"></i></div>` : "";
  return `${label ? `<div class="s">${esc(label)}</div>` : ""}${bar}`;
}

async function profilePage(request: Request, id: string, lang: Lang): Promise<Response> {
  const origin = new URL(request.url).origin;
  let person: Profile;
  try { person = await getJSON(`${ACCOUNTS}/v1/people/${id}`); } catch (problem) { return gone(request, lang, problem instanceof Missing ? 404 : 502, problem instanceof Missing ? "gone" : "error"); }
  const recs = (person.recommendations?.items ?? []).slice(0, PROFILE_RECS);
  const watched = (person.watched?.items ?? []).slice(0, PROFILE_WATCHED);
  const works = [...new Set([...recs.map((r) => r.work), ...watched.map((w) => w.work)])];
  const found = new Map((await Promise.all(works.map(async (work) => [work, await details(work, lang, origin)] as const))));
  const name = shownName(person.name, lang);

  const facts = [
    person.memberSince ? fill(STRINGS.memberSince[lang], { date: date(person.memberSince, lang, true) }) : "",
    person.watched ? fill(STRINGS.watchedCount[lang], { n: person.watched.count }) : "",
    person.recommendations?.count ? fill(STRINGS.recCount[lang], { n: person.recommendations.count }) : "",
  ].filter(Boolean).join(" · ");

  const recCards = recs.map((rec) => {
    const d = found.get(rec.work);
    if (!d) return "";
    return `<a class="rec" href="/r/${rec.id}">${d.poster ? `<img class="poster" src="${esc(picture(d.poster, "w185"))}" alt="" loading="lazy">` : ""}
<div><h3>${esc(d.name)}</h3><div class="year">${esc([d.year, STRINGS[d.mediaType === "tv" ? "tv" : "movie"][lang]].filter(Boolean).join(" · "))}</div>${rec.note ? `<q${isCJK(rec.note) ? ' class="cjk"' : ""}>${esc(rec.note)}</q>` : d.overview ? `<p class="ov">${esc(clip(d.overview, 220))}</p>` : ""}</div></a>`;
  }).join("");

  const tiles = watched.map((item) => {
    const d = found.get(item.work);
    if (!d) return "";
    const href = d.link ? ` href="${esc(d.link)}" target="_blank" rel="noopener"` : "";
    return `<a class="tile"${href}>${d.poster ? `<img class="poster" src="${esc(picture(d.poster, "w342"))}" alt="" loading="lazy">` : `<div class="poster"></div>`}<div class="t">${esc(d.name)}</div>${progressHTML(item, lang)}</a>`;
  }).join("");

  // Songs and books, one row each; a cover that is missing leaves its title on the board.
  const hue = (title: string) => [...title].reduce((sum, c) => (sum * 31 + c.codePointAt(0)!) % 3600, 0) % 360; // a title keeps its colour
  const tile = (cover: string, title: string, sub: string, square: boolean) =>
    `<div class="tile${square ? " sq" : ""}"><div class="poster board" style="--h:${hue(title)}"><span>${esc(title)}</span>${cover ? `<img src="${esc(cover)}" alt="" loading="lazy" referrerpolicy="no-referrer" onerror="this.remove()">` : ""}</div><div class="t">${esc(title)}</div>${sub ? `<div class="s one">${esc(sub)}</div>` : ""}</div>`;
  const songs = (person.listened?.items ?? []).slice(0, PROFILE_ROW).map((item) => tile(https(item.info.artwork), item.info.title, item.info.artists.join(" / "), true)).join("");
  const books = (person.read?.items ?? []).slice(0, PROFILE_ROW).map((item) => tile(https(item.cover ?? undefined), item.title,
    item.author ?? (item.chapter && item.chapters && item.chapters >= item.chapter ? `${item.chapter} / ${item.chapters}` : ""), false)).join("");

  const historyHidden = person.history === false || person.watched === null;
  const body = `
<div class="who">${avatarHTML(person, 112, lang)}<h1>${esc(name)}${tierHTML(person.tier)}</h1><div class="facts">${esc(facts)}</div></div>
${recCards ? `<section><h2>${esc(STRINGS.recSection[lang])}</h2><div class="recs">${recCards}</div></section>` : ""}
<section><h2>${esc(STRINGS.watchedSection[lang])}</h2>${historyHidden
    ? `<div class="note">${esc(fill(STRINGS.historyPrivate[lang], { name }))}</div>`
    : tiles ? `<div class="grid">${tiles}</div>` : `<div class="note">${esc(STRINGS.nothingYet[lang])}</div>`}</section>
${songs ? `<section><h2>${esc(STRINGS.playedSection[lang])}</h2><div class="grid">${songs}</div></section>` : ""}
${books ? `<section><h2>${esc(STRINGS.readSection[lang])}</h2><div class="grid">${books}</div></section>` : ""}
${cta(lang)}`;

  const firstRec = recs.map((rec) => found.get(rec.work)).find(Boolean);
  const firstSeen = watched.map((item) => found.get(item.work)).find(Boolean);
  const lead = firstRec ?? firstSeen;
  const image = picture(lead?.backdrop, "w1280") || person.avatar || `${origin}/og/${OG_IMAGE[lang]}.jpg`;
  const listed = [...recs.map((rec) => found.get(rec.work)?.name), ...(historyHidden ? [] : watched.map((item) => found.get(item.work)?.name))]
    .filter(Boolean).slice(0, 6).join(" · ");
  return page({ title: fill(STRINGS.profileTitle[lang], { name }), description: listed || facts, image, url: `${origin}/u/${id}`, lang }, body);
}

// ---- /p/<id> ---------------------------------------------------------------------------------------------------------

const songTime = (seconds?: number) => (seconds ? `${Math.floor(seconds / 60)}:${String(Math.round(seconds % 60)).padStart(2, "0")}` : "");
const https = (url?: string) => (url && /^https:\/\//.test(url) ? url : "");

async function playlistPage(request: Request, id: string, lang: Lang): Promise<Response> {
  const origin = new URL(request.url).origin;
  let list: SharedPlaylist;
  try { list = await getJSON(`${ACCOUNTS}/v1/playlists/${id}`); } catch (problem) { return gone(request, lang, problem instanceof Missing ? 404 : 502, problem instanceof Missing ? "gone" : "error"); }
  const name = shownName(list.person.name, lang);
  const covers = [...new Set(list.tracks.map((song) => https(song.artwork)).filter(Boolean))].slice(0, 4);
  const art = covers.length >= 4 ? `<div class="art">${covers.map((url) => `<img src="${esc(url)}" alt="">`).join("")}</div>`
    : covers.length ? `<div class="art one"><img src="${esc(covers[0])}" alt=""></div>` : `<div class="art one"><img src="${ICON}" alt=""></div>`;
  // The app's own link: Music › Import Playlist with this page's address filled in (App/MusicPlaylistImportView.swift).
  const open = `yingxia://music/import?url=${encodeURIComponent(`${origin}/p/${id}`)}`;
  const byline = `<a class="byline" ${list.person.id ? `href="/u/${list.person.id}"` : ""}>${avatarHTML(list.person, 40, lang)}<span><strong>${esc(fill(STRINGS.sharedBy[lang], { name }))}</strong>${tierHTML(list.person.tier)}<span class="when">${esc(date(list.updated, lang))}</span></span></a>`;
  const songs = list.tracks.map((song, index) => {
    const line = [song.artists.join(" / "), song.album ?? ""].filter(Boolean).join(" · ");
    const cover = https(song.artwork) ? `<img src="${esc(https(song.artwork))}" alt="" loading="lazy">` : `<span class="ph"></span>`;
    return `<li><span class="n">${index + 1}</span>${cover}<div class="x"><div class="t">${esc(song.title)}</div>${line ? `<div class="s">${esc(line)}</div>` : ""}</div><span class="d">${esc(songTime(song.duration))}</span></li>`;
  }).join("");
  const body = `
<div class="pl">${art}
  <div><p class="kind">${esc(STRINGS.playlist[lang])}</p><h1>${esc(list.name)}</h1>${byline}
    <div class="facts">${esc(fill(STRINGS.songCount[lang], { n: list.count }))}</div>
    <div class="row"><a class="btn big" href="${esc(open)}">${esc(STRINGS.openInApp[lang])}</a></div>
    <p class="hint">${esc(STRINGS.importHint[lang])}</p></div>
</div>
<ol class="songs">${songs}</ol>
${cta(lang, "", true)}`;
  const description = list.tracks.slice(0, 6).map((song) => song.title).join(" · ");
  return page({ title: fill(STRINGS.playlistTitle[lang], { name, title: list.name }), description, image: covers[0] || `${origin}/og/${OG_IMAGE[lang]}.jpg`, url: `${origin}/p/${id}`, lang }, body);
}

// ---- /y/<id> ---------------------------------------------------------------------------------------------------------

// The film draws with TMDB pictures, which a page may only do with ones from its own address (yingxia-tmdb's relay doesn't
// open them to others): /y/pic/<host>/<size>/<file>, nothing else.
const localPicture = (url: string | undefined, size: string) => {
  const found = /^https:\/\/(images?)\.tmdb\.org\/t\/p\/[a-z0-9_]+\/([A-Za-z0-9]+\.(?:jpg|png|webp))$/.exec(url ?? "");
  return found ? `/y/pic/${found[1]}/${size}/${found[2]}` : "";
};
async function relayPicture(host: string, size: string, file: string): Promise<Response> {
  const from = await fetch(`${TMDB}/v1/proxy/${host}.tmdb.org/t/p/${size}/${file}`);
  const type = from.headers.get("content-type") ?? "";
  if (!from.ok || !type.startsWith("image/")) return new Response(null, { status: 404, headers: { "cache-control": "public, max-age=60" } });
  return new Response(from.body, { headers: { "content-type": type, "cache-control": "public, max-age=2592000, immutable", "x-content-type-options": "nosniff" } });
}

// Where a title's trailer plays from (the lookup App/DiscoverTrailer.swift does). Only the address comes through here: the
// browser gets the film from IMDb itself. Addresses last a day; one is handed out for an hour.
async function trailer(title: string, small: boolean): Promise<Response> {
  const none = () => new Response(null, { status: 404, headers: { "cache-control": "public, max-age=3600" } });
  const query = `query { title(id: "${title}") { primaryVideos(first: 5) { edges { node { name { value } playbackURLs { url mimeType displayName { value } } } } } } }`;
  try {
    const from = await fetch("https://api.graphql.imdb.com/", {
      method: "POST", body: JSON.stringify({ query }),
      headers: { "content-type": "application/json", origin: "https://www.imdb.com", referer: "https://www.imdb.com/", "x-imdb-client-name": "imdb-web-next", "user-agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Safari/605.1.15" },
    });
    if (!from.ok) return none();
    type Video = { name: { value: string }; playbackURLs?: { url: string; mimeType: string; displayName: { value: string } }[] };
    const { data } = (await from.json()) as { data?: { title?: { primaryVideos: { edges: { node: Video }[] } } } };
    const videos = data?.title?.primaryVideos.edges.map(({ node }) => node) ?? [], named = videos.filter(({ name }) => /trailer|teaser/i.test(name.value));
    const sizes = small ? ["480p", "SD", "720p"] : ["720p", "1080p", "480p", "SD"];
    for (const video of named.length ? named : videos) for (const size of sizes) {
      const url = video.playbackURLs?.find((file) => file.mimeType === "video/mp4" && file.displayName.value === size)?.url;
      if (url && new URL(url).protocol === "https:" && new URL(url).hostname.endsWith(".media-imdb.com")) return Response.json({ url }, { headers: { "cache-control": "public, max-age=3600" } });
    }
  } catch { /* the still picture stays */ }
  return none();
}

// A recap's song and book covers, through the page's own address: the film can only draw with pictures it may read, and
// whoever looks at the page doesn't show up at the covers' hosts. Only what the recap itself names: /y/<id>/art/s0.
const ART_TYPES = /^image\/(jpeg|png|webp|gif|avif)\b/;
async function recapArt(id: string, kind: string, index: number, version: string): Promise<{ response: Response; keep: boolean }> {
  const none = (seconds: number) => new Response(null, { status: 404, headers: { "cache-control": `public, max-age=${seconds}` } });
  try {
    const recap = await getJSON<Recap>(`${ACCOUNTS}/v1/recaps/${id}${version ? `?v=${version}` : ""}`);
    const from = https(kind === "s" ? recap.songs?.[index]?.artwork : recap.books?.[index]?.cover);
    if (!from) return { response: none(60), keep: false };
    const art = await fetch(from, { headers: { accept: "image/webp,image/jpeg,image/png", "user-agent": "Mozilla/5.0" }, signal: AbortSignal.timeout(10_000) });
    const type = art.headers.get("content-type") ?? "";
    if (!art.ok || !ART_TYPES.test(type) || Number(art.headers.get("content-length") ?? 0) > 12_000_000) return { response: none(300), keep: true };
    return { response: new Response(art.body, { headers: { "content-type": type, "cache-control": "public, max-age=604800", "x-content-type-options": "nosniff", "content-security-policy": "default-src 'none'; sandbox" } }), keep: String(recap.updated ?? "") === version };
  } catch { return { response: none(60), keep: false }; }
}

async function yearPage(request: Request, id: string, lang: Lang, version: string): Promise<Response> {
  const origin = new URL(request.url).origin;
  let recap: Recap;
  try { recap = await getJSON(`${ACCOUNTS}/v1/recaps/${id}${version ? `?v=${version}` : ""}`); } catch (problem) { return gone(request, lang, problem instanceof Missing ? 404 : 502, problem instanceof Missing ? "gone" : "error"); }
  const { body, ...head } = await recapPage(recap, lang, {
    esc, fill, picture, https, isCJK, local: localPicture,
    art: (kind, i) => (https(kind === "s" ? recap.songs?.[i]?.artwork : recap.books?.[i]?.cover) ? `/y/${id}/art/${kind}${i}${recap.updated ? `?v=${recap.updated}` : ""}` : ""), details: (work) => details(work, lang, origin), avatar: (person, size) => avatarHTML(person, size, lang),
    tier: tierHTML, name: (name) => shownName(name, lang), cta: () => cta(lang), opened: `${ACCOUNTS}/v1/recaps/${id}/opened`,
  });
  return page({ ...head, image: head.image || `${origin}/og/${OG_IMAGE[lang]}.jpg`, url: `${origin}/y/${id}`, lang }, body);
}

// ---- /l/<id> ---------------------------------------------------------------------------------------------------------

async function sharedLayoutPage(request: Request, id: string, lang: Lang): Promise<Response> {
  const origin = new URL(request.url).origin;
  let layout: SharedLayout;
  try { layout = await getJSON(`${ACCOUNTS}/v1/layouts/l-${id}`); } catch (problem) { return gone(request, lang, problem instanceof Missing ? 404 : 502, problem instanceof Missing ? "gone" : "error"); }
  const { body, ...head } = layoutPage(layout, lang, { esc, fill, https, avatar: (person, size) => avatarHTML(person, size, lang), tier: tierHTML, name: (name) => shownName(name, lang), date: (seconds) => date(seconds, lang), cta: () => cta(lang) });
  const made = page({ ...head, image: head.image || `${origin}/og/${OG_IMAGE[lang]}.jpg`, url: `${origin}/l/${id}`, lang }, body);
  // The running preview can't lead its frame to another site.
  made.headers.set("content-security-policy", "frame-src 'self'");
  return made;
}

/** /l/<id>/live, the layout running, and /l/<id>/asset/<name>, a picture of its own. What isn't for everyone (one that is sold or only for Pro) the
 * server doesn't give. */
async function liveLayout(request: Request, id: string, asset: string | undefined, lang: Lang): Promise<Response> {
  const none = (status: number) => new Response(null, { status, headers: { "cache-control": "public, max-age=60" } });
  try {
    if (asset) {
      const art = await fetch(`${ACCOUNTS}/v1/layouts/l-${id}/files/${asset}`), type = art.headers.get("content-type") ?? "";
      if (!art.ok || !/^image\/(jpeg|png|webp)$/.test(type)) return none(404);
      return new Response(art.body, { headers: { "content-type": type, "cache-control": "public, max-age=3600", "access-control-allow-origin": "*", "x-content-type-options": "nosniff", "content-security-policy": "default-src 'none'; sandbox" } });
    }
    const layout = await getJSON<SharedLayout>(`${ACCOUNTS}/v1/layouts/l-${id}`);
    if (layout.price || layout.pro) return none(404);
    return livePage(new URL(request.url).origin, id, await getJSON(`${ACCOUNTS}/v1/layouts/l-${id}/files/${encodeURIComponent(layout.source)}.json`), lang);
  } catch (problem) { return none(problem instanceof Missing ? 404 : 502); }
}

// ---- Worker -----------------------------------------------------------------------------------------------------------

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);
    const profile = /^\/u\/([0-9a-f]{24})\/?$/.exec(url.pathname);
    const rec = /^\/r\/([A-Za-z0-9]{10})\/?$/.exec(url.pathname);
    const playlist = /^\/p\/([A-Za-z0-9]{10})\/?$/.exec(url.pathname);
    const still = /^\/y\/pic\/(images?)\/(w500|w780|w1280)\/([A-Za-z0-9]+\.(?:jpg|png|webp))$/.exec(url.pathname);
    if (still && request.method === "GET") {
      const cache = (caches as unknown as { default: Cache }).default, key = new Request(`${url.origin}${url.pathname}`);
      const kept = await cache.match(key);
      if (kept) return kept;
      const response = await relayPicture(still[1], still[2], still[3]);
      if (response.ok) await cache.put(key, response.clone());
      return response;
    }
    const art = /^\/y\/([A-Za-z0-9]{10})\/art\/([sb])(\d{1,2})$/.exec(url.pathname);
    if (art && request.method === "GET") {
      if (env.ACCOUNTS_ORIGIN) ACCOUNTS = env.ACCOUNTS_ORIGIN;
      const cache = (caches as unknown as { default: Cache }).default, version = /^\d{1,11}$/.exec(url.searchParams.get("v") ?? "")?.[0] ?? "", key = new Request(`${url.origin}${url.pathname}?v=${version}`);
      const kept = await cache.match(key);
      if (kept) return kept;
      const { response, keep } = await recapArt(art[1], art[2], Number(art[3]), version);
      if (keep) await cache.put(key, response.clone());
      return response;
    }
    const film = /^\/y\/trailer\/(tt[0-9]{5,12})$/.exec(url.pathname);
    if (film && request.method === "GET") {
      const small = url.searchParams.has("small"), cache = (caches as unknown as { default: Cache }).default, key = new Request(`${url.origin}${url.pathname}${small ? "?small" : ""}`);
      const kept = await cache.match(key);
      if (kept) return kept;
      const response = await trailer(film[1], small);
      await cache.put(key, response.clone());
      return response;
    }
    const running = /^\/l\/([0-9a-f]{16})\/(?:live|asset\/([0-9a-f]{64}\.(?:jpe?g|png|webp)))$/.exec(url.pathname);
    if (running && request.method === "GET") {
      if (env.ACCOUNTS_ORIGIN) ACCOUNTS = env.ACCOUNTS_ORIGIN;
      const cache = (caches as unknown as { default: Cache }).default, lang = pickLang(request), key = new Request(`${url.origin}${url.pathname}?lang=${lang}`), kept = await cache.match(key);
      if (kept) return kept;
      const response = await liveLayout(request, running[1], running[2], lang);
      if (response.ok) await cache.put(key, response.clone());
      return response;
    }
    const year = /^\/y\/([A-Za-z0-9]{10})\/?$/.exec(url.pathname);
    const shared = /^\/l\/([0-9a-f]{16})\/?$/.exec(url.pathname);
    if ((!profile && !rec && !playlist && !year && !shared) || (request.method !== "GET" && request.method !== "HEAD")) return env.ASSETS.fetch(request);
    if (env.ACCOUNTS_ORIGIN) ACCOUNTS = env.ACCOUNTS_ORIGIN;
    if (env.TMDB_ORIGIN) DETAILS = env.TMDB_ORIGIN;
    const lang = pickLang(request);
    // Kept per page and language; ?lang= and the Accept-Language header both lead to one key.
    const cache = (caches as unknown as { default: Cache }).default;
    // The app opens a recap it just changed with ?v=<when>, past the copies of the one before.
    const version = (year && /^\d{1,11}$/.exec(url.searchParams.get("v") ?? "")?.[0]) || "";
    const key = new Request(`${url.origin}${url.pathname.replace(/\/$/, "")}?lang=${lang}${version ? `&v=${version}` : ""}`);
    const kept = await cache.match(key);
    if (kept) return kept;
    const response = profile ? await profilePage(request, profile[1], lang)
      : year ? await yearPage(request, year[1], lang, version)
      : shared ? await sharedLayoutPage(request, shared[1], lang)
      : playlist ? await playlistPage(request, playlist[1], lang) : await recommendationPage(request, rec![1], lang);
    if (response.status === 200 || response.status === 404) await cache.put(key, response.clone());
    return response;
  },
};
