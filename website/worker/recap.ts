// /y/<id>: someone's year on Yingxia, shared from the app. The app sends a snapshot of what it kept on the device when
// the person taps Share (nothing is published before that), and yingxia-accounts hands it back at GET /v1/recaps/<id>.
// Two looks: "basic" is a pile of printed color sheets (recap-print.ts), "premiere" the film Pro members get, below.
// The server picks the look from the account, so the app can't. A section with nothing in it is left out. There is no
// "hours watched": the app doesn't keep that.
import { SF } from "../src/sf-icons";
import { PRINT_CSS, PRINT_HEAD, PRINT_SCRIPT, printPage } from "./recap-print";
import { fit, P, S, TURN, WISH, type RecapLang } from "./recap-text";

interface Person { id: string | null; name: string; avatar: string | null; tier: string }
interface RecapWork { work: string; episodes?: number; at?: number; note?: string }
interface RecapSong { title: string; artists: string[]; artwork?: string; plays?: number }
interface RecapBook { title: string; author?: string; kind: "novel" | "comic"; cover?: string; chapters?: number }
export interface Recap {
  id: string; kind?: "year" | "profile"; year: number | null; until: number; updated?: number; style: "basic" | "premiere"; person: Person;
  title?: string; message?: string; topKind?: "recommended"; monthsYear?: number; // a personal recap's own
  totals: { movies?: number; shows?: number; episodes?: number; songs?: number; novels?: number; comics?: number };
  months?: number[]; // titles watched in each month, January first
  top?: RecapWork[]; // most watched first, at most 5
  watched?: string[]; // works for the poster wall, newest first, at most 24
  songs?: RecapSong[]; books?: RecapBook[]; first?: RecapWork; last?: RecapWork;
}
interface Details { mediaType: "movie" | "tv"; name: string; year?: number; genres?: string[]; poster?: string; backdrop?: string; link?: string; trailer?: string }

// What worker/share.ts lends this page (the Worker's entry can't export helpers).
export interface RecapKit {
  esc: (value: unknown) => string;
  fill: (text: string, values: Record<string, string | number>) => string;
  details: (work: string) => Promise<Details | null>;
  picture: (url: string | undefined, size: string) => string;
  local: (url: string | undefined, size: string) => string; // the same picture from this site, so the film may draw with it
  https: (url?: string) => string;
  art: (kind: "s" | "b", index: number) => string; // a song's or book's cover, by its place in the recap, or ""
  avatar: (person: Person, size: number) => string;
  tier: (tier: string) => string;
  name: (name: string) => string;
  isCJK: (text: string) => boolean;
  cta: () => string;
  opened: string; // where a visit is told (yingxia-accounts src/recap.ts)
}


const CSS = `
.in-app :is(.nav,.cta,footer){display:none}
html{overflow-x:hidden;overflow-y:scroll}
.y{--bg:#fff;--fg:#1d1d1f;--dim:#6e6e73;--panel:#f5f5f7;--mark:#0071e3;--rest:#b8d4f2;--rule:rgba(0,0,0,.1)}
.y section{margin-top:88px}
.y h2{font-family:var(--serif);font-style:italic;font-weight:400;font-size:44px;line-height:1.1;letter-spacing:-.01em;margin:0 0 26px}
.y .cjk{font-weight:600}
.y h2.cjk{font-size:34px}
.y-cover{position:relative;overflow:hidden;border-radius:28px;background:#0b0b0d;color:#fff;min-height:620px;display:flex;align-items:flex-end}
.y-cover .shot{position:absolute;inset:0;width:100%;height:100%;object-fit:cover}
.y-cover::after{content:"";position:absolute;inset:0;background:linear-gradient(180deg,rgba(11,11,13,.1) 0,rgba(11,11,13,0) 30%,rgba(11,11,13,.62) 68%,#0b0b0d 100%)}
.y-cover .in{position:relative;z-index:1;padding:44px;width:100%}
.y-year{font-family:var(--serif);font-style:italic;font-size:clamp(150px,27vw,310px);line-height:.76;letter-spacing:-.04em;margin:0 0 34px -8px}
.y-by{display:flex;align-items:center;gap:16px}
.y-by h1{margin:0;font-size:30px;line-height:1.15;font-weight:600;letter-spacing:-.02em}
.y-by p{margin:3px 0 0;font-size:15px;opacity:.75}
.y-totals{display:flex;justify-content:space-between;gap:0 28px;margin:0;border-bottom:1px solid var(--rule)}
.y-totals div{padding:0 0 26px}
.y-totals div:only-child{margin-right:auto}
.y-totals dd{margin:0;font-size:68px;line-height:1;font-weight:600;letter-spacing:-.045em;font-variant-numeric:tabular-nums}
.y-totals dt{margin-top:8px;color:var(--dim);font-size:16px}
.y-totals div{display:flex;flex-direction:column-reverse;justify-content:flex-end}
.y-one{position:relative;display:flex;align-items:flex-end;min-height:440px;border-radius:24px;overflow:hidden;background:#0b0b0d;color:#fff}
.y-one .shot,.y-pair .shot{position:absolute;inset:0;width:100%;height:100%;object-fit:cover}
.y-one::after,.y-pair a::after{content:"";position:absolute;inset:0;background:linear-gradient(180deg,rgba(0,0,0,0) 35%,rgba(0,0,0,.82) 100%)}
.y-one .in{position:relative;z-index:1;padding:32px}
.y-one h3{margin:0;font-size:46px;line-height:1.08;font-weight:600;letter-spacing:-.03em}
.y-one p{margin:8px 0 0;font-size:17px;opacity:.85}
.y-rank{display:grid;grid-template-columns:repeat(4,1fr);gap:20px;margin:20px 0 0;padding:0;list-style:none}
.y-rank a{display:flex;gap:14px;align-items:center;color:var(--fg)}
.y-rank b{font-family:var(--serif);font-style:italic;font-weight:400;font-size:44px;line-height:1;color:var(--dim);width:24px;flex:none}
.y-rank img,.y-rank .none{width:68px;flex:none;border-radius:9px;aspect-ratio:2/3;object-fit:cover;background:var(--panel)}
.y-rank strong{display:-webkit-box;-webkit-line-clamp:3;-webkit-box-orient:vertical;overflow:hidden;font-size:15px;line-height:1.25;font-weight:600}
.y-rank span span{display:block;margin-top:3px;font-size:13px;color:var(--dim)}
.y-wall{display:grid;grid-template-columns:repeat(8,1fr);gap:12px}
.y-wall img{width:100%;aspect-ratio:2/3;object-fit:cover;border-radius:10px;background:var(--panel)}
.y-bars{display:grid;grid-template-columns:repeat(12,1fr);gap:10px;height:250px;margin:34px 0 0;padding:0;list-style:none}
.y-bars li{position:relative;display:flex;flex-direction:column;justify-content:flex-end;align-items:center;outline:none}
.y-bars .track{flex:1;width:100%;display:flex;flex-direction:column;justify-content:flex-end;align-items:center;border-bottom:1px solid var(--rule)}
.y-bars i{display:block;width:100%;max-width:38px;border-radius:4px 4px 0 0;background:var(--rest);transform-origin:bottom}
.y-bars .max i{background:var(--mark)}
.y-bars .n{font-size:14px;font-weight:600;margin-bottom:6px;opacity:0;transition:opacity .15s;font-variant-numeric:tabular-nums}
.y-bars .max .n,.y-bars li:hover .n,.y-bars li:focus-visible .n{opacity:1}
.y-bars .m{margin-top:9px;font-size:13px;color:var(--dim);white-space:nowrap}
.y-lede{margin:-14px 0 0;color:var(--dim);font-size:17px}
.y-music{display:grid;grid-template-columns:340px 1fr;gap:44px;align-items:center}
.y-music>img,.y-music>.none{width:100%;aspect-ratio:1;border-radius:20px;object-fit:cover;background:var(--panel)}
.y-songs{list-style:none;margin:0;padding:0}
.y-songs li{display:flex;align-items:center;gap:16px;padding:13px 0;border-bottom:1px solid var(--rule)}
.y-songs li:last-child{border:0}
.y-songs img,.y-songs .none{width:50px;height:50px;border-radius:8px;object-fit:cover;background:var(--panel);flex:none}
.y-songs div{min-width:0;flex:1}
.y-songs strong,.y-songs div span{display:block;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.y-songs strong{font-size:17px;font-weight:600}
.y-songs div span,.y-songs em{font-size:14px;font-style:normal;color:var(--dim)}
.y-songs em{flex:none;font-variant-numeric:tabular-nums}
.y-books{display:grid;grid-template-columns:repeat(5,1fr);gap:22px;margin:0;padding:0;list-style:none}
.y-books .cover{width:100%;aspect-ratio:3/4;border-radius:4px 10px 10px 4px;object-fit:cover;background:var(--panel);display:flex;flex-direction:column;justify-content:space-between;padding:16px 14px 14px 18px;border-left:5px solid var(--rule)}
.y-books img.cover{padding:0;border-left:0}
.y-books .cover b{font-family:var(--serif);font-weight:400;font-size:25px;line-height:1.12;overflow-wrap:anywhere}
.y-books .cover b.cjk{font-size:21px;line-height:1.3}
.y-books .cover span{font-size:12px;color:var(--dim)}
.y-books strong{display:block;margin-top:10px;font-size:14px;line-height:1.3;font-weight:600}
.y-books strong.sr{position:absolute;width:1px;height:1px;overflow:hidden;clip-path:inset(50%)}
.y-books li{position:relative}
.y-books li>span{display:block;margin-top:9px;font-size:13px;color:var(--dim)}
.y-pair{display:grid;grid-template-columns:1fr 1fr;gap:18px}
.y-pair a{position:relative;display:flex;align-items:flex-end;aspect-ratio:16/10;border-radius:22px;overflow:hidden;background:#0b0b0d;color:#fff}
.y-pair a>span{position:relative;z-index:1;padding:24px}
.y-pair small{display:block;font-size:14px;opacity:.82}
.y-pair strong{display:block;margin-top:2px;font-size:25px;line-height:1.18;font-weight:600;letter-spacing:-.02em}
.in-app .y-share{padding-bottom:calc(40px + env(safe-area-inset-bottom,0px))}
.y-share{display:flex;justify-content:center;gap:12px;margin-top:80px}
.y-share button{font:600 17px/1 Inter,-apple-system,"PingFang SC",sans-serif;border:0;border-radius:980px;padding:16px 30px;min-width:140px;cursor:pointer;background:var(--fg);color:var(--bg)}
.y-share button.second{background:var(--panel);color:var(--fg)}
.y-share button:focus-visible,.y-bars li:focus-visible{outline:3px solid var(--mark);outline-offset:3px}

@font-face{font-family:Inter;font-weight:900;font-display:block;src:url(/share/fonts/inter-900.woff2) format("woff2")}
.film{display:none}
.film-on .film{display:block;position:relative;width:var(--w,100vw);margin-left:calc(50% - var(--w,100vw)/2);min-height:100vh;background:#000;color:#fff}
.film-on .f-alt{position:absolute!important;width:1px!important;height:1px!important;min-height:0!important;margin:0!important;overflow:hidden!important;clip-path:inset(50%)}
.film-on .f-alt img{display:none}
.film-on .y>section:not(.f-alt){margin-top:110px}
.film-on .y>section.y-sum{margin-top:26px}
.f-stage{position:sticky;top:0;height:100vh;height:100svh;overflow:hidden;touch-action:pan-y;user-select:none;-webkit-user-select:none}
.f-stage canvas{position:absolute;inset:0;width:100%;height:100%}
.film-under,.film-under body,.film-under .film{background:none!important}
.film-under body{position:relative}
.f-below{position:absolute;left:0;right:0;bottom:0;z-index:-1;background:#0b0b0d}
.f-stage[data-part=hall],.f-stage[data-part=ring],.f-stage:is([data-part=discs],[data-part=books]){cursor:grab}
.f-stage.held{cursor:grabbing!important}
.f-3d{opacity:0}
.f-2d{pointer-events:none}
.f-stage p{margin:0}
.f-intro{position:absolute;left:0;right:0;top:calc(45% + min(94vw,145vh,1250px)*.21 + 14px - var(--rise,0px));text-align:center;opacity:0;pointer-events:none;padding:0 20px}
.f-intro b{display:block;font-size:clamp(20px,2.3vw,32px);font-weight:600;letter-spacing:-.01em}
.f-intro span{display:block;margin-top:4px;font-size:clamp(14px,1.2vw,17px);color:rgba(255,255,255,.66)}
.f-reel{position:absolute;left:0;top:0;width:920px;height:400px;overflow:hidden;background:#000;transform-origin:0 0;opacity:0;pointer-events:none}
.f-reel video{width:100%;height:100%;object-fit:cover;display:block}
.y-wish{position:relative;width:var(--w,100vw);margin-left:calc(50% - var(--w,100vw)/2);height:100vh;height:100svh;display:flex;flex-direction:column;justify-content:center;align-items:center;gap:18px;padding:0 24px;box-sizing:border-box;text-align:center;background:#ff4a1c;color:#fff2d9;font-weight:700;font-style:italic;font-size:clamp(16px,2vw,26px);cursor:pointer;-webkit-tap-highlight-color:transparent;user-select:none;-webkit-user-select:none}
.y-wish h2{margin:0;font:italic 900 clamp(56px,12vw,170px)/.98 Inter,"PingFang SC","Hiragino Sans",sans-serif;letter-spacing:-.03em;color:inherit}
.y-wish p{margin:0;color:inherit}
.y-wish canvas{position:absolute;inset:0;width:100%;height:100%}
.y-wish.on{background:none}
.y-wish.on h2,.y-wish.on p{opacity:0}
.f-foot{position:absolute;left:0;right:0;bottom:0;height:20%;background:linear-gradient(rgba(11,11,13,0),#0b0b0d);opacity:0;pointer-events:none}
.f-still{position:absolute;inset:0;width:100%;height:100%;pointer-events:none}
.f-still.gone{opacity:0;transition:opacity .75s ease-in-out}
.turning :is(.f-head,.f-cap){opacity:0!important;transition-duration:.16s}
.f-nav{display:none}
.film-ready.film-on .f-nav{display:block}
.in-app .f-nav .f-sound{top:calc(76px + env(safe-area-inset-top,0px))}
.f-nav button{position:fixed;z-index:5;width:48px;height:48px;padding:0;border:0;border-radius:50%;display:grid;place-items:center;color:#fff;background:rgba(70,70,74,.62);-webkit-backdrop-filter:blur(18px);backdrop-filter:blur(18px);cursor:pointer;transition:background .2s,color .2s,opacity .25s,transform .2s;-webkit-tap-highlight-color:transparent;touch-action:manipulation}
.f-nav svg{height:19px;width:auto;fill:currentColor;display:block}
.f-nav .f-up svg,.f-nav .f-down svg{height:auto;width:19px}
.f-nav .f-up svg{transform:rotate(180deg)}
@media (hover:hover){.f-nav button:hover{background:#fff;color:#000}}
.f-nav button:active{transform:scale(.92)}
.f-nav button:focus-visible{outline:2px solid #fff;outline-offset:3px}
.f-nav button:disabled{opacity:.3;pointer-events:none}
.f-left,.f-right{top:calc(50% - 24px);opacity:0;visibility:hidden}
.f-left{left:22px}
.f-right{right:22px}
.f-nav.items .f-left,.f-nav.items .f-right{visibility:visible;opacity:1}
.f-nav.items .f-left:disabled,.f-nav.items .f-right:disabled{opacity:0}
.f-nav .f-sound{top:calc(24px + env(safe-area-inset-top,0px));right:22px;width:auto;height:40px;padding:0 18px;border-radius:20px;font:600 14px/40px inherit;font-family:inherit;opacity:0;visibility:hidden}
.f-nav.sound .f-sound{opacity:1;visibility:visible}
.f-up{right:22px;bottom:calc(80px + env(safe-area-inset-bottom,0px))}
.f-down{right:22px;bottom:calc(22px + env(safe-area-inset-bottom,0px))}
@media (max-width:640px){.f-nav button{width:44px;height:44px}.f-nav .f-sound{top:calc(76px + env(safe-area-inset-top,0px));right:50%;transform:translateX(50%)!important;height:36px;line-height:36px}.f-left{left:10px}.f-right,.f-up,.f-down{right:10px}.f-up{bottom:calc(72px + env(safe-area-inset-bottom,0px))}.f-down{bottom:calc(20px + env(safe-area-inset-bottom,0px))}.f-cap[data-part=hall],.f-cap[data-part=discs]{right:66px!important}.f-stage[data-part=books] .f-head{top:calc(82px + env(safe-area-inset-top,0px))}}
.f-hint{opacity:0;position:absolute;left:50%;bottom:calc(26px + env(safe-area-inset-bottom,0px));width:1px;height:46px;overflow:hidden;background:rgba(255,255,255,.18)}
.f-hint::after{content:"";position:absolute;inset:0;background:#fff;animation:f-hint 2.2s cubic-bezier(.6,0,.2,1) infinite}
@keyframes f-hint{0%{transform:translateY(-100%)}60%,100%{transform:translateY(100%)}}
.f-head{position:absolute;top:calc(82px + env(safe-area-inset-top,0px));left:0;right:0;text-align:center;font-family:var(--serif);font-style:italic;font-size:clamp(24px,2.5vw,36px);opacity:0;transition:opacity .25s;pointer-events:none;text-shadow:0 1px 16px rgba(0,0,0,.6)}
.f-stage[data-part=hall] .f-head{top:calc(30px + env(safe-area-inset-top,0px))}
.f-head.cjk{font-weight:500;font-size:clamp(21px,2vw,29px)}
.f-cap{position:absolute;pointer-events:none;opacity:0;transition:opacity .3s;text-shadow:0 1px 22px rgba(0,0,0,.55)}
.f-cap.on{opacity:1}
.f-big{font-weight:600;letter-spacing:-.03em;line-height:1.08;text-wrap:balance;animation:f-rise .7s cubic-bezier(.16,1,.3,1)}
.f-small{color:rgba(255,255,255,.74);animation:f-rise .7s .06s cubic-bezier(.16,1,.3,1) backwards}
.f-rank{animation:f-rise .7s cubic-bezier(.16,1,.3,1)}
@keyframes f-rise{from{opacity:0;transform:translateY(22px)}}
.f-cap[data-part=hall]{left:max(22px,calc(50% - 560px));right:22px;bottom:calc(6.5% + env(safe-area-inset-bottom,0px));display:grid;grid-template-columns:auto 1fr;column-gap:24px;align-items:center}
[data-part=hall] .f-rank{grid-row:1/3;font-family:var(--serif);font-style:italic;font-size:clamp(88px,11vw,150px);line-height:.8;padding-right:8px}
[data-part=hall] .f-big{font-size:clamp(27px,4vw,54px);align-self:end}
[data-part=hall] .f-small{max-width:44em;text-wrap:pretty;font-size:clamp(15px,1.4vw,19px);align-self:start;padding-top:5px}
.f-cap[data-part=ring]{left:22px;right:22px;top:79%;text-align:center}
[data-part=ring] .f-big{font-size:clamp(20px,2vw,28px);letter-spacing:-.02em;animation:none}
[data-part=ring] .f-small{margin-top:5px!important;font-size:13px;font-variant-numeric:tabular-nums;animation:none}
.f-cap[data-part=discs]{left:max(22px,3.4vw);right:22px;bottom:calc(5% + env(safe-area-inset-bottom,0px))}
[data-part=discs] .f-big{font-size:clamp(34px,5.4vw,80px);font-weight:600;letter-spacing:-.045em}
[data-part=discs] .f-small{margin-top:8px!important;font-size:clamp(15px,1.4vw,19px)}
.f-stage[data-part=books] .f-head{top:calc(44px + env(safe-area-inset-top,0px))}
.f-cap[data-part=books]{left:70px;right:70px;bottom:calc(5% + env(safe-area-inset-bottom,0px));text-align:center}
[data-part=books] .f-big{font-size:clamp(19px,1.7vw,25px);letter-spacing:-.02em}
[data-part=books] .f-small{margin-top:5px!important;font-size:15px}
@media (orientation:portrait){.f-cap[data-part=ring]{top:75%}}

body.premiere{background:#0b0b0d;color:#f5f5f7}
.premiere .y{--bg:#0b0b0d;--fg:#f5f5f7;--dim:#a1a1a6;--panel:#1c1c1f;--mark:#e3b85c;--rest:#5a4c2f;--rule:rgba(255,255,255,.14)}
.premiere .nav{position:absolute;left:0;right:0;background:none;border:0;-webkit-backdrop-filter:none;backdrop-filter:none}
.premiere .nav .brand{color:#fff}
.premiere .nav .btn{background:#fff;color:#1d1d1f}
.premiere main{padding-top:0}
.premiere .y-cover{border-radius:0;width:var(--w,100vw);margin-left:calc(50% - var(--w,100vw)/2);min-height:100vh;min-height:100svh}
.premiere .y-cover .in{max-width:1024px;margin:0 auto;padding:44px 22px 56px}
.premiere .y-cover .shot{object-position:50% 25%}
.premiere .y-totals dd{font-size:80px;color:#fff}
.premiere .y-one{border-radius:0;width:var(--w,100vw);margin-left:calc(50% - var(--w,100vw)/2);min-height:78vh}
.premiere .y-one::after{background:linear-gradient(180deg,#0b0b0d 0,rgba(11,11,13,0) 24%,rgba(11,11,13,.2) 50%,#0b0b0d 100%)}
.premiere .y-one .in{max-width:1024px;width:100%;margin:0 auto;padding:22px}
.premiere .y-one h3{font-size:72px}
.premiere .y-wall{display:flex;flex-direction:column;gap:14px;width:var(--w,100vw);margin-left:calc(50% - var(--w,100vw)/2);overflow:hidden}
.premiere .y-lane{display:flex;width:max-content}
.premiere .y-lane img{width:168px;margin-right:14px;flex:none}
.premiere .cta{background:#1c1c1f}
.premiere .cta p{color:#a1a1a6}
.premiere .cta .btn{background:#fff;color:#1d1d1f}
.premiere footer{border-color:rgba(255,255,255,.14);color:#a1a1a6}
@media (prefers-reduced-motion:no-preference){
  .premiere .y-cover .shot{animation:y-drift 28s ease-in-out infinite alternate}
  .premiere .y-cover.many .shot{opacity:0;animation:y-turn calc(var(--of)*6s) linear infinite;animation-delay:calc(var(--i)*6s - 1s)}
  .premiere .y-lane{animation:y-lane 90s linear infinite}
  .premiere .y-lane.back{animation-direction:reverse}
  .premiere .y-bars i{transition:transform .9s cubic-bezier(.2,.8,.2,1);transition-delay:calc(var(--i)*45ms)}
  .premiere.js .y-bars:not(.seen) i{transform:scaleY(0)}
}
@keyframes y-drift{to{transform:scale(1.08)}}
@keyframes y-lane{to{transform:translateX(-50%)}}
/*TURN*/
@media (max-width:720px){
  .y section{margin-top:64px}
  .y h2{font-size:36px;margin-bottom:20px}
  .y h2.cjk{font-size:28px}
  .y-cover{min-height:560px;border-radius:22px}
  .y-cover .in{padding:24px}
  .y-year{font-size:44vw;margin-bottom:26px}
  .y-by h1{font-size:23px}
  .y-totals{display:grid;grid-template-columns:repeat(3,auto);gap:0 20px}
  .y-totals dd,.premiere .y-totals dd{font-size:46px}
  .y-totals dt{font-size:14px}
  .y-one{min-height:380px}
  .y-one .in{padding:22px}
  .y-one h3,.premiere .y-one h3{font-size:38px}
  .premiere .y-one{min-height:62vh}
  .y-rank{grid-template-columns:1fr;gap:14px}
  .y-wall{grid-template-columns:repeat(4,1fr);gap:8px}
  .premiere .y-lane img{width:112px;margin-right:10px}
  .premiere .y-wall{gap:10px}
  .y-bars{gap:5px;height:200px}
  .y-bars .m{font-size:11px}
  .y-music{grid-template-columns:1fr;gap:20px}
  .y-books{display:flex;overflow-x:auto;gap:14px;margin:0 -16px;padding:0 16px 8px;scrollbar-width:none}
  .y-books li{flex:none;width:134px}
  .y-pair{grid-template-columns:1fr}
}
`;


const navButton = (name: string, icon: string, label: string) => {
  const [width, height, transform, path] = SF[icon];
  return `<button type="button" class="f-${name}" aria-label="${label}" title="${label}"><svg viewBox="0 0 ${width} ${height}" aria-hidden="true"><path transform="${transform}" d="${path}"/></svg></button>`;
};

// Before anything shows: whether this browser gets the film (src/recap/main.ts) or the plain page.
const DETECT = `if(window.yingxia)document.documentElement.classList.add("in-app");try{if(matchMedia("(prefers-reduced-motion:no-preference)").matches&&document.createElement("canvas").getContext("webgl2"))document.documentElement.classList.add("film-on")}catch{}`;

// Runs on the page: numbers count up and bars grow as they come into view (Pro's look), and the share buttons.
const SCRIPT = `(()=>{const d=document,b=d.body,still=matchMedia("(prefers-reduced-motion:reduce)").matches;b.classList.add("js");
const fit=()=>d.documentElement.style.setProperty("--w",d.documentElement.clientWidth+"px");fit();addEventListener("resize",fit);
const copy=d.querySelector("[data-copy]"),share=d.querySelector("[data-share]"),url=location.origin+location.pathname;
if(copy)copy.onclick=async()=>{try{await navigator.clipboard.writeText(url);const t=copy.textContent;copy.textContent=copy.dataset.copy;setTimeout(()=>copy.textContent=t,1600)}catch{prompt("",url)}};
if(share){if(navigator.share)share.onclick=()=>navigator.share({title:d.title,url}).catch(()=>{});else share.remove()}
if(!b.classList.contains("premiere")||still||!("IntersectionObserver"in window)){d.querySelectorAll(".y-bars").forEach(e=>e.classList.add("seen"));return}
const count=e=>{const n=+e.dataset.n,f=new Intl.NumberFormat(d.documentElement.lang),s=performance.now(),step=t=>{const p=Math.min(1,(t-s)/1100);e.textContent=f.format(Math.round(n*(1-Math.pow(1-p,4))));if(p<1)requestAnimationFrame(step)};requestAnimationFrame(step)};
const o=new IntersectionObserver(es=>es.forEach(x=>{if(!x.isIntersecting)return;o.unobserve(x.target);x.target.dataset.n?count(x.target):x.target.classList.add("seen")}),{threshold:.3});
d.querySelectorAll("[data-n],.y-bars").forEach(e=>o.observe(e))})()`;

// A year someone else opened earns its person points, once (yingxia-accounts src/recap.ts): said after three seconds on
// screen, so a link's preview doesn't count, and never in the app, which shows people their own.
const opened = (url: string) => `;(()=>{if(window.yingxia||navigator.webdriver||!navigator.sendBeacon)return;const d=document;let t;
const go=()=>{clearTimeout(t);if(d.visibilityState==="visible")t=setTimeout(()=>{d.removeEventListener("visibilitychange",go);navigator.sendBeacon(${JSON.stringify(url)})},3000)};
d.addEventListener("visibilitychange",go);go()})()`;

// The cover's pictures take turns, six seconds each with a one-second cross-fade.
const turn = (count: number) => {
  const slot = 100 / count, fade = slot / 6;
  const p = (value: number) => `${value.toFixed(2)}%`;
  return `@keyframes y-turn{0%{opacity:0;transform:scale(1)}${p(fade)}{opacity:1}${p(slot)}{opacity:1}${p(slot + fade)}{opacity:0;transform:scale(1.07)}100%{opacity:0}}`;
};

const TOTALS = ["movies", "shows", "episodes", "songs", "novels", "comics"] as const;

export async function recapPage(recap: Recap, lang: RecapLang, kit: RecapKit) {
  const { esc, fill } = kit;
  const top = (recap.top ?? []).slice(0, 5), wall = (recap.watched ?? []).slice(0, 24);
  const works = [...new Set([...top.map((item) => item.work), ...wall, ...[recap.first, recap.last].flatMap((item) => (item ? [item.work] : []))])];
  const found = new Map(await Promise.all(works.map(async (work) => [work, await kit.details(work)] as const)));
  // The film needs something to show; a recap with only a song or two is better printed.
  const premiere = recap.style === "premiere" && (top.some(({ work }) => found.get(work)) || wall.filter((work) => found.get(work)?.poster).length >= 6 || (recap.songs ?? []).length >= 3 || (recap.books ?? []).length >= 3);
  const name = kit.name(recap.person.name);
  // A personal recap opens with its person's words or name where a year has its figures, and speaks of no year.
  const personal = recap.kind === "profile", year = recap.year ?? 0, hero = personal ? recap.title || name : String(year);
  const title = !personal ? fill(S.title[lang], { name, year }) : recap.title ? `${recap.title} \u00b7 ${name}` : name;
  const say = (key: keyof typeof S): string => !personal ? S[key][lang] : key === "most" && recap.topKind ? P.recommended[lang]
    : key === "months" ? (recap.monthsYear ? fill(P.months[lang], { year: recap.monthsYear }) : S.months[lang]) : (P as Partial<typeof S>)[key]?.[lang] ?? S[key][lang];
  const number = new Intl.NumberFormat(lang);
  const day = (seconds: number, year = false) => new Intl.DateTimeFormat(lang, { month: "long", day: "numeric", ...(year ? { year: "numeric" } : {}) }).format(new Date(seconds * 1000));
  const cjk = (text: string) => (kit.isCJK(text) ? ' class="cjk"' : "");
  const heading = (key: keyof typeof S) => `<h2${cjk(say(key))}>${esc(say(key))}</h2>`;
  const link = (d: Details) => (d.link ? ` href="${esc(d.link)}" target="_blank" rel="noopener"` : "");
  const shot = (d: Details | null | undefined, extra = "") => {
    const url = kit.picture(d?.backdrop, "w1280") || kit.picture(d?.poster, "w780");
    return url ? `<img class="shot" src="${esc(url)}" alt=""${extra}>` : "";
  };
  const facts = (item: RecapWork, d: Details) => item.note || (item.episodes ? fill(S.episodeCount[lang], { n: number.format(item.episodes) }) : [d.year, d.genres?.[0]].filter(Boolean).join(" · "));

  const lead = [...top.map((item) => item.work), ...wall].map((work) => found.get(work)).filter((d): d is Details => !!d?.backdrop);
  const shots = [...new Set(lead)].slice(0, 4);
  const cover = `<div class="y-cover${shots.length > 1 ? " many" : ""}" style="--of:${shots.length}">${shots.map((d, i) => shot(d, ` style="--i:${i}"`)).join("")}
<div class="in"><div class="y-year" aria-hidden="true"${personal ? ` style="font-size:clamp(44px,${Math.min(22, fit(hero, 84, 40).size).toFixed(1)}vw,230px);line-height:1"` : ""}>${esc(hero)}</div><div class="y-by">${kit.avatar(recap.person, 60)}<div><h1>${esc(name)}${kit.tier(recap.person.tier)}</h1><p>${esc(say("subtitle"))}${personal ? "" : ` · ${esc(fill(S.through[lang], { date: day(recap.until) }))}`}</p></div></div></div></div>`;

  const totals = TOTALS.filter((key) => recap.totals[key])
    .map((key) => `<div><dt>${esc(S[key][lang])}</dt><dd data-n="${Number(recap.totals[key])}">${number.format(recap.totals[key]!)}</dd></div>`).join("");

  const ranked = top.map((item) => ({ item, d: found.get(item.work) })).filter((entry): entry is { item: RecapWork; d: Details } => !!entry.d);
  const most = ranked.length ? `<section>${heading("most")}<a class="y-one"${link(ranked[0].d)}>${shot(ranked[0].d, ' loading="lazy"')}<div class="in"><h3>${esc(ranked[0].d.name)}</h3><p>${esc(facts(ranked[0].item, ranked[0].d))}</p></div></a>
${ranked.length > 1 ? `<ol class="y-rank" start="2">${ranked.slice(1).map(({ item, d }, i) => `<li><a${link(d)}><b aria-hidden="true">${i + 2}</b>${d.poster ? `<img src="${esc(kit.picture(d.poster, "w185"))}" alt="" loading="lazy">` : '<span class="none"></span>'}<span><strong>${esc(d.name)}</strong><span>${esc(facts(item, d))}</span></span></a></li>`).join("")}</ol>` : ""}</section>` : "";

  const posters = wall.map((work) => found.get(work)).filter((d): d is Details => !!d?.poster);
  const tile = (d: Details, hidden = false) => `<img src="${esc(kit.picture(d.poster, "w342"))}" alt="${hidden ? "" : esc(d.name)}" loading="lazy">`;
  // Drifting lanes need enough posters to cross a wide screen: each lane is filled up, then doubled so it loops.
  const lane = (items: Details[], back: boolean) => {
    const full = Array.from({ length: items.length * Math.ceil(14 / items.length) }, (_, i) => items[i % items.length]);
    return `<div class="y-lane${back ? " back" : ""}">${full.map((d, i) => tile(d, i >= items.length)).join("")}${full.map((d) => tile(d, true)).join("")}</div>`;
  };
  const half = Math.ceil(posters.length / 2);
  const wallHTML = posters.length < 4 ? "" : `<section>${heading("wall")}<div class="y-wall">${lane(posters.slice(0, half), false)}${lane(posters.slice(half), true)}</div></section>`;

  const months = (recap.months ?? []).slice(0, 12).map((n) => Math.max(0, Number(n) || 0));
  const peak = Math.max(0, ...months);
  const month = (i: number, style: "long" | "narrow" | "short") => new Intl.DateTimeFormat(lang, { month: style, timeZone: "UTC" }).format(new Date(Date.UTC(2026, i, 1)));
  const monthName = (i: number) => (lang === "en" || lang === "ko" ? month(i, "short") : `${i + 1}月`);
  const best = months.indexOf(peak);
  const chart = months.length === 12 && months.filter(Boolean).length > 1 ? `<section>${heading("months")}<p class="y-lede">${esc(fill(S.busiest[lang], { month: month(best, "long"), n: peak }))}</p>
<ul class="y-bars">${months.map((n, i) => `<li tabindex="0"${i === best ? ' class="max"' : ""} aria-label="${esc(fill(S.titles[lang], { month: month(i, "long"), n }))}"><div class="track" aria-hidden="true"><span class="n">${n}</span><i style="height:${n ? Math.max(2, (n / peak) * 86).toFixed(1) : 0}%;--i:${i}"></i></div><span class="m" aria-hidden="true">${esc(monthName(i))}</span></li>`).join("")}</ul></section>` : "";

  const songs = (recap.songs ?? []).slice(0, 5);
  const art = (i: number) => (kit.art("s", i) ? `<img src="${esc(kit.art("s", i))}" alt="" loading="lazy">` : '<span class="none"></span>');
  const music = songs.length ? `<section>${heading("music")}<div class="y-music">${art(0)}<ol class="y-songs">${songs.map((song, i) => `<li>${art(i)}<div><strong>${esc(song.title)}</strong><span>${esc(song.artists.join(" / "))}</span></div>${song.plays ? `<em>${esc(fill(S.plays[lang], { n: number.format(song.plays) }))}</em>` : ""}</li>`).join("")}</ol></div></section>` : "";

  const books = (recap.books ?? []).slice(0, 5);
  const shelf = books.length ? `<section>${heading("books")}<ul class="y-books">${books.map((book, i) => `<li>${kit.art("b", i) ? `<img class="cover" src="${esc(kit.art("b", i))}" alt="" loading="lazy">` : `<div class="cover" aria-hidden="true"><b${cjk(book.title)}>${esc(book.title)}</b><span>${esc(book.author ?? "")}</span></div>`}<strong${kit.art("b", i) ? "" : ' class="sr"'}>${esc(book.title)}</strong>${book.chapters ? `<span>${esc(fill(S.chapters[lang], { n: number.format(book.chapters) }))}</span>` : ""}</li>`).join("")}</ul></section>` : "";

  const ends = ([["first", recap.first], ["last", recap.last]] as const).flatMap(([key, item]) => {
    const d = item && found.get(item.work);
    return d ? [`<a${link(d)}>${shot(d, ' loading="lazy"')}<span><small>${esc(S[key][lang])}${item!.at ? ` · ${esc(day(item!.at))}` : ""}</small><strong>${esc(d.name)}</strong></span></a>`] : [];
  });
  const pair = ends.length === 2 ? `<section><div class="y-pair">${ends.join("")}</div></section>` : "";

  const summary = TOTALS.filter((key) => recap.totals[key])
    .map((key) => (lang.startsWith("zh") ? `${number.format(recap.totals[key]!)} ${S[key][lang]}` : `${S[key][lang]} ${number.format(recap.totals[key]!)}`)).join(" · ");
  const head = {
    title: `${title} · ${say("subtitle")}`,
    description: summary,
    image: kit.picture(lead[0]?.backdrop, "w1280") || kit.https(recap.songs?.[0]?.artwork) || kit.https(recap.books?.[0]?.cover),
  };
  if (!premiere) {
    const wide = (d: Details) => kit.picture(d.backdrop, "w1280") || kit.picture(d.poster, "w780");
    return {
      ...head, css: PRINT_CSS, script: personal ? PRINT_SCRIPT : PRINT_SCRIPT + opened(kit.opened), bodyClass: "print", themeColor: "#ff4a1c", headScript: PRINT_HEAD, module: "",
      body: printPage({
        lang, year, hero: personal ? hero : "", message: personal ? recap.message || P.closing[lang] : "", say, name, person: kit.avatar(recap.person, 56), through: personal ? "" : fill(S.through[lang], { date: day(recap.until) }),
        totals: TOTALS.filter((key) => recap.totals[key]).map((key) => ({ label: S[key][lang], n: number.format(recap.totals[key]!) })),
        top: ranked.map(({ item, d }) => ({ name: d.name, facts: facts(item, d), link: d.link ?? "", wide: wide(d) })),
        posters: posters.map((d) => ({ name: d.name, src: kit.picture(d.poster, "w342") })),
        months: chart ? months.map((n, i) => ({ short: monthName(i), label: fill(S.titles[lang], { month: month(i, "long"), n }), n })) : [],
        busiest: fill(S.busiest[lang], { month: month(best, "long"), n: peak }),
        ends: ([["first", recap.first], ["last", recap.last]] as const).flatMap(([key, item]) => {
          const d = item && found.get(item.work);
          return d ? [{ name: d.name, facts: "", link: d.link ?? "", wide: wide(d), label: [S[key][lang], item!.at && day(item!.at)].filter(Boolean).join(" · ") }] : [];
        }),
        songs: songs.map((song, i) => ({ title: song.title, artists: song.artists.join(" / "), plays: song.plays ? fill(S.plays[lang], { n: number.format(song.plays) }) : "", art: kit.art("s", i) })),
        books: books.map((book, i) => ({ title: book.title, author: book.author ?? "", facts: book.chapters ? fill(S.chapters[lang], { n: number.format(book.chapters) }) : "", cover: kit.art("b", i) })),
        esc, fill, isCJK: kit.isCJK,
      }) + kit.cta(),
    };
  }

  // The Pro film's own copy of the year. "<" is escaped so no title can close the script.
  const data = {
    title: hero,
    headings: { most: say("most"), wall: say("wall"), music: say("music"), books: say("books") },
    top: ranked.map(({ item, d }) => ({ name: d.name, facts: facts(item, d), picture: kit.local(d.backdrop, "w1280") || kit.local(d.poster, "w780"), trailer: d.trailer ?? "" })),
    wall: posters.map((d) => ({ name: d.name, poster: kit.local(d.poster, "w500") })),
    songs: (recap.songs ?? []).slice(0, 12).map((song, i) => ({ title: song.title, artists: song.artists.join(" / "), plays: song.plays ? fill(S.plays[lang], { n: number.format(song.plays) }) : "", art: kit.art("s", i) })),
    books: (recap.books ?? []).slice(0, 10).map((book, i) => ({
      title: book.title, author: book.author ?? "", kind: book.kind, chapters: Number(book.chapters) || 0, cover: kit.art("b", i),
      facts: [book.author, book.chapters ? fill(S.chapters[lang], { n: number.format(book.chapters) }) : ""].filter(Boolean).join(" \u00b7 "),
    })),
  };
  const film = `<div class="film" aria-hidden="true"><div class="f-stage"><canvas class="f-3d"></canvas><canvas class="f-2d"></canvas>
<div class="f-intro">${hero === name ? "" : `<b>${esc(name)}</b>`}<span>${esc(say("subtitle"))}</span></div><div class="f-hint"></div>
<p class="f-head${kit.isCJK(say("wall")) ? " cjk" : ""}"></p><div class="f-cap"><p class="f-rank"></p><p class="f-big"></p><p class="f-small"></p></div><div class="f-foot"></div></div></div>
<nav class="f-nav">${navButton("left", "chevron.left", TURN.before[lang])}${navButton("right", "chevron.right", TURN.after[lang])}${navButton("up", "chevron.down", TURN.up[lang])}${navButton("down", "chevron.down", TURN.down[lang])}<button type="button" class="f-sound" aria-pressed="false" data-on="${TURN.sound[lang]}" data-off="${TURN.mute[lang]}">${TURN.sound[lang]}</button></nav>
<script type="application/json" id="film-data">${JSON.stringify(data).replace(/</g, "\\u003c")}</script>`;
  const alt = (html: string) => html.replace(/^<(section|div) class="/, '<$1 class="f-alt ').replace(/^<section>/, '<section class="f-alt">');

  // It ends with a wish to whoever is looking; a personal recap with its person's own words.
  const wish = personal ? `<section class="y-wish" data-lang="${lang}" data-words><p>${esc(name)}</p><h2>${esc(recap.message || P.closing[lang])}</h2><p>${esc(P.end[lang])}</p></section>`
    : `<section class="y-wish" data-lang="${lang}"><p>${esc(fill(WISH.from[lang], { name }))}</p><h2>${WISH.greeting[lang]}</h2><p>${esc(fill(WISH.wish[lang], { year: String(year + 1) }))}</p></section>`;
  const share = `<div class="y-share"><button type="button" data-share>${esc(S.share[lang])}</button><button type="button" class="second" data-copy="${esc(S.copied[lang])}">${esc(S.copy[lang])}</button></div>`;
  return {
    ...head,
    css: CSS.replace("/*TURN*/", turn(Math.max(2, shots.length))),
    script: personal ? SCRIPT : SCRIPT + opened(kit.opened),
    bodyClass: "premiere",
    themeColor: "#0b0b0d",
    headScript: DETECT,
    module: "/share/recap.js",
    body: `<div class="y">${film}${alt(cover)}${totals ? `<section class="y-sum"><dl class="y-totals">${totals}</dl></section>` : ""}${alt(most)}${wall.length >= 6 ? alt(wallHTML) : wallHTML}${chart}${songs.length >= 3 ? alt(music) : music}${(recap.books ?? []).length >= 3 ? alt(shelf) : shelf}${pair}${wish}${share}</div>${kit.cta()}`,
  };
}
