// What a copied Watch Together link opens in a browser: the title on its screen, who is waiting, and one button that opens
// the room in the app.

import { SEATS, type Title } from "./room.ts";

interface Face { name: string; avatar?: string }
export interface Summary { code: string; title: Title; started: boolean; count: number; host?: Face; people: Face[] }

type Lang = "en" | "ja" | "ko" | "zh-Hant" | "zh-Hans";
const SITE = "https://yingxia.getmegaportal.com";
const HOME: Record<Lang, string> = { en: "/", ja: "/ja/", ko: "/ko/", "zh-Hant": "/zh-hant/", "zh-Hans": "/zh-hant/" };
const WORDS = {
  invites: { en: "{name} invites you to watch", ja: "{name}さんが一緒に観ようと誘っています", ko: "{name}님이 함께 보자고 초대했어요", "zh-Hant": "{name} 邀請你一起看", "zh-Hans": "{name} 邀请你一起看" },
  invited: { en: "You're invited to watch", ja: "一緒に観ませんか", ko: "함께 보기에 초대받았어요", "zh-Hant": "邀請你一起看", "zh-Hans": "邀请你一起看" },
  join: { en: "Join in Yingxia", ja: "映匣で参加", ko: "Yingxia에서 참여", "zh-Hant": "在映匣中加入", "zh-Hans": "在映匣中加入" },
  get: { en: "Get the App", ja: "アプリを入手", ko: "앱 받기", "zh-Hant": "取得 App", "zh-Hans": "获取 App" },
  note: {
    en: "Free for iPhone, iPad, Mac and Apple TV. Everyone plays the title from their own sources.",
    ja: "iPhone、iPad、Mac、Apple TV で無料。再生には各自のソースを使います。",
    ko: "iPhone, iPad, Mac, Apple TV에서 무료입니다. 각자 자신의 소스로 재생합니다.",
    "zh-Hant": "iPhone、iPad、Mac 與 Apple TV 免費使用。每個人都用自己的來源播放。",
    "zh-Hans": "iPhone、iPad、Mac 和 Apple TV 免费使用。每个人都用自己的源播放。",
  },
  code: { en: "Room code", ja: "ルームコード", ko: "방 코드", "zh-Hant": "房間代碼", "zh-Hans": "房间代码" },
  playing: { en: "Playing now", ja: "再生中", ko: "재생 중", "zh-Hant": "正在播放", "zh-Hans": "正在播放" },
  waiting: { en: "Waiting to start", ja: "開始待ち", ko: "시작 대기 중", "zh-Hant": "等待開始", "zh-Hans": "等待开始" },
  episode: { en: "Season {s}, Episode {e}", ja: "シーズン{s} 第{e}話", ko: "시즌 {s} {e}화", "zh-Hant": "第 {s} 季第 {e} 集", "zh-Hans": "第 {s} 季第 {e} 集" },
  goneTitle: { en: "This room has closed", ja: "このルームは終了しました", ko: "이 방은 닫혔어요", "zh-Hant": "這個房間已關閉", "zh-Hans": "这个房间已关闭" },
  goneText: { en: "Ask for a new link, or start a room of your own.", ja: "新しいリンクをもらうか、自分でルームを作ってください。", ko: "새 링크를 받거나 직접 방을 만들어 보세요.", "zh-Hant": "請對方再發一個連結，或自己開一個房間。", "zh-Hans": "请对方再发一个链接，或自己开一个房间。" },
  brand: { en: "Yingxia", ja: "映匣", ko: "Yingxia", "zh-Hant": "映匣", "zh-Hans": "映匣" },
} satisfies Record<string, Record<Lang, string>>;

function language(request: Request): Lang {
  const asked = new URL(request.url).searchParams.get("lang");
  for (const part of (asked ?? request.headers.get("accept-language") ?? "").toLowerCase().split(",")) {
    const tag = part.split(";")[0].trim();
    if (tag.startsWith("zh")) return /hant|tw|hk|mo/.test(tag) ? "zh-Hant" : "zh-Hans";
    for (const lang of ["ja", "ko", "en"] as const) if (tag.startsWith(lang)) return lang;
  }
  return "en";
}

const esc = (value: unknown) => String(value ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]!);
/// Through Yingxia's own proxy: TMDB's pictures are blocked on some networks.
const picture = (url: string | undefined, size: string) => url?.replace(/^https:\/\/image\.tmdb\.org\/t\/p\/[A-Za-z0-9_]+\//, `https://yingxia-tmdb.getmegaportal.com/v1/proxy/image.tmdb.org/t/p/${size}/`);

function hue(name: string): number {
  let seed = 7;
  for (const letter of name) seed = (Math.imul(seed, 31) + letter.codePointAt(0)!) >>> 0;
  return seed % 360;
}
const face = ({ name, avatar }: Face, host: boolean) => {
  const tint = hue(name), initial = esc([...name.trim()][0]?.toUpperCase() ?? "•");
  return `<li style="--h:${tint}"${host ? ' class="host"' : ""}><span>${initial}</span>${avatar ? `<img src="${esc(avatar)}" alt="">` : ""}</li>`;
};

export function page(request: Request, code: string, room: Summary | undefined): Response {
  const lang = language(request), say = (key: keyof typeof WORDS, values: Record<string, string | number> = {}) => WORDS[key][lang].replace(/\{(\w+)\}/g, (_, name) => String(values[name] ?? ""));
  const title = room?.title, screen = picture(title?.backdrop, "w1280") ?? picture(title?.poster, "w780"), glow = picture(title?.backdrop, "w300") ?? picture(title?.poster, "w342");
  const invites = room?.host?.name ? say("invites", { name: room.host.name }) : say("invited");
  const line = title?.episode !== undefined ? say("episode", { s: title.season ?? 1, e: title.episode }) : title?.episodeName ?? title?.year ?? "";
  const seats = room ? [...room.people].map((person) => face(person, person.name === room.host?.name)).join("") + "<li class=\"empty\"></li>".repeat(Math.max(0, Math.min(5, SEATS) - room.people.length)) : "";
  const heading = title ? `${invites} ${title.name}` : say("goneTitle");
  const body = room && title
    ? `<div class="screen">${screen ? `<img src="${esc(screen)}" alt="">` : `<b>${esc(title.name)}</b>`}</div>
<p class="invite">${esc(invites)}</p><h1>${esc(title.name)}</h1>${line ? `<p class="line">${esc(line)}</p>` : ""}
<ul>${seats}</ul><p class="state${room.started ? " on" : ""}">${esc(say(room.started ? "playing" : "waiting"))}</p>
<a class="join" href="yingxia://watch/${code}">${esc(say("join"))}</a><a class="get" href="${SITE}${HOME[lang]}#install">${esc(say("get"))}</a>
<p class="code">${esc(say("code"))} <b>${code.slice(0, 4)} ${code.slice(4)}</b></p><p class="note">${esc(say("note"))}</p>`
    : `<h1>${esc(say("goneTitle"))}</h1><p class="line">${esc(say("goneText"))}</p><a class="join" href="${SITE}${HOME[lang]}">${esc(say("brand"))}</a>`;
  const html = `<!doctype html><html lang="${lang}"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>${esc(heading)}</title><meta name="robots" content="noindex"><meta name="theme-color" content="#08090d">
<meta property="og:title" content="${esc(heading)}"><meta property="og:description" content="${esc(say("note"))}"><meta property="og:site_name" content="${esc(say("brand"))}">
${screen ? `<meta property="og:image" content="${esc(screen)}"><meta name="twitter:card" content="summary_large_image">` : ""}
<style>${STYLE}</style>${glow ? `<div class="glow" style="background-image:url('${esc(glow)}')"></div>` : ""}<main>${body}</main></html>`;
  return new Response(html, {
    status: room ? 200 : 404,
    headers: { "content-type": "text/html; charset=utf-8", "cache-control": "no-store", vary: "accept-language", "referrer-policy": "no-referrer", "x-content-type-options": "nosniff",
      "content-security-policy": "default-src 'none'; img-src https:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'" },
  });
}

const STYLE = `*{box-sizing:border-box;margin:0}body{background:#08090d;color:#fff;font:16px/1.45 -apple-system,BlinkMacSystemFont,"SF Pro Text","PingFang SC","Hiragino Sans","Apple SD Gothic Neo","Segoe UI",sans-serif;-webkit-font-smoothing:antialiased;min-height:100svh;display:grid;place-items:center;overflow-x:hidden}
.glow{position:fixed;inset:-20%;background-size:cover;background-position:center;filter:blur(70px) saturate(1.5) brightness(.5);opacity:.75}
main{position:relative;width:min(480px,100%);padding:max(28px,env(safe-area-inset-top)) 24px max(28px,env(safe-area-inset-bottom));text-align:center}
.screen{aspect-ratio:16/9;border-radius:22px;overflow:hidden;display:grid;place-items:center;background:#15171f;box-shadow:0 30px 90px -10px rgba(0,0,0,.7),0 0 0 1px rgba(255,255,255,.09)}
.screen img{width:100%;height:100%;object-fit:cover;display:block}.screen b{font-size:26px;padding:0 24px}
.invite{margin-top:30px;color:rgba(255,255,255,.72)}h1{font-size:32px;line-height:1.15;font-weight:700;letter-spacing:-.02em;margin-top:6px;text-wrap:balance}.line{margin-top:8px;color:rgba(255,255,255,.72)}
ul{list-style:none;padding:0;margin:28px 0 0;display:flex;flex-wrap:wrap;justify-content:center;gap:12px}
li{position:relative;width:54px;height:54px;border-radius:50%;display:grid;place-items:center;font-weight:600;font-size:22px;background:linear-gradient(135deg,hsl(var(--h) 80% 66%),hsl(calc(var(--h) + 28) 70% 42%))}
li img{position:absolute;inset:0;width:100%;height:100%;border-radius:50%;object-fit:cover}li.host{box-shadow:0 0 0 2px #08090d,0 0 0 4.5px #ecc56a}li.empty{background:none;border:1.5px dashed rgba(255,255,255,.26)}
.state{display:inline-block;margin-top:18px;font-size:14px;color:rgba(255,255,255,.72)}.state.on:before{content:"";display:inline-block;width:8px;height:8px;border-radius:50%;background:#3ddc84;margin-right:7px}
a{display:block;text-decoration:none;color:#fff;font-weight:600;border-radius:999px;padding:16px;margin-top:12px;font-size:17px;transition:transform .15s}a:active{transform:scale(.97)}a:focus-visible{outline:3px solid #7ab8ff;outline-offset:3px}
.join{background:#fff;color:#0a0b10;margin-top:26px}.get{background:rgba(255,255,255,.13)}.code{margin-top:22px;color:rgba(255,255,255,.72)}.code b{color:#fff;letter-spacing:.08em;font-variant-numeric:tabular-nums}.note{margin-top:8px;font-size:13px;color:rgba(255,255,255,.6);text-wrap:balance}
@media(prefers-reduced-motion:reduce){a{transition:none}}`;
