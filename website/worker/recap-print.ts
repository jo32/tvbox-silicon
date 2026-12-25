// The free look of /y/<id>: the year as a pile of printed color sheets. Each sheet slides over the one before; the most
// watched titles are dealt onto a pile, a record plays the song that is tapped. HTML, CSS and one small script, no 3D
// (Pro's film is worker/recap.ts with src/recap). Without scripts every sheet simply follows the last.
import { SF } from "../src/sf-icons";
import { fit, P, pieces, S, TURN, WISH, type RecapLang } from "./recap-text";

export interface PrintTitle { name: string; facts: string; link: string; wide: string }
export interface PrintYear {
  lang: RecapLang; year: number; name: string; person: string; through: string;
  hero: string; message: string; // a personal recap's opening and closing words; empty for a year
  say: (key: keyof typeof S) => string;
  totals: { label: string; n: string }[];
  top: PrintTitle[];
  posters: { name: string; src: string }[];
  months: { short: string; label: string; n: number }[]; busiest: string;
  ends: (PrintTitle & { label: string })[];
  songs: { title: string; artists: string; plays: string; art: string }[];
  books: { title: string; author: string; facts: string; cover: string }[];
  esc: (value: unknown) => string; fill: (text: string, values: Record<string, string | number>) => string; isCJK: (text: string) => boolean;
}

export const PRINT_CSS = `
@font-face{font-family:Inter;font-weight:900;font-display:block;src:url(/share/fonts/inter-900.woff2) format("woff2")}
html{overflow-x:clip}
:root{--top:env(safe-area-inset-top,0px);--foot:env(safe-area-inset-bottom,0px);--u:calc((100svh - var(--top) - var(--foot))/100)}
.in-app :is(.nav,.cta,footer){display:none}
body.print{--ink:#17130f;--paper:#fff2d9;--red:#ff4a1c;--sun:#ffc62e;--blue:#2443e6;--pink:#ffb5d2;--leaf:#0d5a3a;background:var(--paper);color:var(--ink)}
.print .nav{position:absolute;left:0;right:0;z-index:6;background:none;border:0;-webkit-backdrop-filter:none;backdrop-filter:none}
.print .nav .in{max-width:none;padding:0 var(--pad);height:72px}
.print .nav .btn{background:var(--ink);color:var(--paper);padding:9px 18px}
.print,.p-stack{--pad:clamp(20px,4vw,64px)}
.print main{max-width:none;padding:0}
.p-stack{position:relative}
.p{position:relative;margin:0;min-height:100vh;min-height:100svh;overflow:clip;background:var(--bg);color:var(--fg,var(--ink))}
.live .p{position:sticky;top:0}
.p+.p{border-radius:clamp(22px,3vw,44px) clamp(22px,3vw,44px) 0 0}
.p-in{min-height:100vh;min-height:100svh;padding:calc(clamp(38px,6vh,68px) + var(--top)) var(--pad) calc(clamp(38px,6vh,68px) + var(--foot));display:flex;flex-direction:column}
.p h2{margin:0;font-weight:900;font-size:clamp(38px,6.4vw,104px);line-height:.94;letter-spacing:-.055em;text-wrap:balance}
.p .han{letter-spacing:-.02em;line-height:1.12}
.p h2.han{word-break:keep-all;overflow-wrap:anywhere}
.p h2.han{font-size:clamp(34px,5.4vw,88px)}
.p a{color:inherit}

.p-cover{--bg:var(--red)}
.p-cover .p-in{padding-bottom:0;padding-top:calc(84px + var(--top))}
.in-app .p-cover .p-in{padding-top:calc(18px + var(--top))}
.p-who{display:flex;align-items:center;gap:14px;position:relative;z-index:3}
.p-who h1{margin:0;font-size:clamp(22px,2.3vw,34px);line-height:1.1;font-weight:900;letter-spacing:-.035em}
.p-who h1.han{letter-spacing:0}
.p-who p{margin:3px 0 0;font-size:clamp(14px,1.1vw,17px)}
.p-year{position:relative;flex:1;display:flex;align-items:center;justify-content:center;min-height:0}
.p-year b{font-weight:900;font-size:min(42vw,82vh);line-height:.74;letter-spacing:-.075em;margin-left:-.075em;white-space:nowrap}
.p-hero{align-items:flex-start;padding-top:clamp(20px,5vh,56px)}
.p-hero b{margin:0;text-align:center;line-height:.92;letter-spacing:-.06em;font-size:var(--wide)}
.p-hero b.han{letter-spacing:-.03em;line-height:1.06}
.p-hero b span{display:block}
.p-hero .tall{display:none}
.p-hero .p-fan{bottom:3%}
.p-fan{position:absolute;left:0;right:0;bottom:-4%;display:flex;justify-content:center;gap:clamp(8px,3.4vw,60px)}
.p-fan img{width:clamp(62px,min(12vw,22vh),210px);aspect-ratio:2/3;object-fit:cover;box-shadow:0 14px 30px rgba(60,12,0,.34);border:clamp(4px,.5vw,8px) solid #fff;background:#fff;transform:translateY(var(--y)) rotate(var(--r))}
.p-band{margin:0 calc(var(--pad)*-1);padding-bottom:var(--foot);background:var(--ink);color:var(--paper);overflow:hidden;position:relative;z-index:3}
.p-run{display:flex;width:max-content}
.p-run ul{display:flex;list-style:none;margin:0;padding:clamp(13px,2vh,22px) 0;flex:none}
.p-run li{display:flex;align-items:baseline;gap:.28em;padding:0 clamp(16px,2vw,34px);font-size:clamp(18px,1.8vw,28px);white-space:nowrap}
.p-run b{font-weight:900;font-size:1.65em;line-height:1;letter-spacing:-.04em;color:var(--sun);font-variant-numeric:tabular-nums}

.p-top{--bg:var(--sun);overflow:visible}
.live .p-top{height:calc(100svh + (var(--n) - 1)*78svh)}
.live .p-stage{position:sticky;top:0;height:100svh;overflow:clip;border-radius:inherit}
.p-pile{list-style:none;margin:0;padding:0;display:grid;gap:22px}
.p-pile img,.p-pile .none{display:block;width:100%;aspect-ratio:16/10;object-fit:cover;background:var(--ink)}
.p-names{list-style:none;margin:20px 0 0;padding:0}
.p-names b{font-weight:900;display:block;letter-spacing:-.07em;line-height:.78;font-variant-numeric:tabular-nums}
.p-names strong{display:block;font-weight:900;font-size:clamp(28px,3.6vw,60px);line-height:1;letter-spacing:-.05em;text-wrap:balance;overflow-wrap:anywhere}
.p-names strong.han{font-size:clamp(26px,3.2vw,52px);line-height:1.12;letter-spacing:-.02em}
.p-names li>span{display:block;margin-top:12px;font-size:clamp(16px,1.35vw,21px)}
.live .p-stage .p-in{height:100%;position:relative}
.live .p-stage h2{position:relative;z-index:9;font-size:clamp(25px,2.6vw,42px);letter-spacing:-.045em}
.live .p-names{position:relative;flex:1;margin:0;width:33vw}
.live .p-names li{position:absolute;left:0;right:0;bottom:0;opacity:0;visibility:hidden;transform:translateY(34px);transition:opacity .22s,transform .5s cubic-bezier(.16,1,.3,1),visibility 0s .22s}
.live .p-names li.on{opacity:1;visibility:visible;transform:none;transition-delay:.06s,.06s,0s}
.live .p-names b{font-size:min(23vw,46vh);margin:0 0 .16em -.05em}
.live .p-pile{position:absolute;display:block;right:var(--pad);top:50%;width:min(56vw,118vh);aspect-ratio:16/10;translate:0 -50%}
.live .p-pile li{position:absolute;inset:0;will-change:transform;background:#fff;padding:clamp(6px,.8vw,13px);box-shadow:0 20px 44px rgba(80,48,0,.3)}
.live .p-pile img,.live .p-pile .none{height:100%;aspect-ratio:auto}
.live .p-pile li:nth-child(n+2){transform:translateY(130vh)}

.p-wall{--bg:var(--paper)}
.p-wall .p-in{padding-bottom:0;gap:clamp(22px,4vh,44px)}
.p-lanes{flex:1;display:flex;flex-direction:column;justify-content:center;gap:clamp(10px,1.2vw,18px);margin:0 -8vw -6vh;rotate:-4deg}
.p-lane{display:flex;width:max-content;will-change:transform}
.p-lane>div{display:flex;flex:none}
.p-lane img{flex:none;height:clamp(150px,29vh,330px);width:auto;aspect-ratio:2/3;object-fit:cover;margin-right:clamp(10px,1.2vw,18px);background:rgba(0,0,0,.1)}

.p-months{--bg:var(--blue);--fg:var(--paper)}
.p-row{display:flex;justify-content:space-between;gap:40px;align-items:flex-start}
.p-row h2{max-width:11em;font-size:clamp(34px,5vw,80px)}
.p-row h2.han{font-size:clamp(31px,4.4vw,70px)}
.p-ends{display:flex;gap:clamp(12px,1.6vw,24px);flex:none}
.p-ends a{display:block;width:clamp(150px,17vw,270px);background:var(--paper);color:var(--ink);padding:8px 8px 13px;rotate:2deg;transition:rotate .3s}
.p-ends a+a{rotate:-1.6deg;margin-top:26px}
.p-ends img{width:100%;aspect-ratio:16/10;object-fit:cover}
.p-ends small{display:block;margin:10px 4px 0;font-size:13px;line-height:1.3}
.p-ends strong{display:block;margin:1px 4px 0;font-weight:600;font-size:clamp(16px,1.3vw,20px);line-height:1.18;letter-spacing:-.02em}
.p-bars{list-style:none;margin:clamp(26px,5vh,54px) 0 0;padding:0;flex:1;min-height:260px;display:grid;grid-template-columns:repeat(12,1fr);gap:clamp(4px,.8vw,12px)}
.p-bars li{display:flex;flex-direction:column;min-width:0}
.p-bars div{flex:1;position:relative}
.p-bars i{position:absolute;left:0;right:0;bottom:0;height:var(--h);background:var(--paper);transform-origin:bottom}
.p-bars b{position:absolute;left:0;right:0;bottom:calc(var(--h) + 8px);text-align:center;font-weight:900;font-size:clamp(14px,1.9vw,30px);line-height:1;letter-spacing:-.04em}
.p-bars .max i{background:var(--sun)}
.p-bars .max b{color:var(--sun)}
.p-bars span{margin-top:10px;text-align:center;font-size:clamp(11px,1.1vw,17px);white-space:nowrap}

.p-music{--bg:var(--pink)}
.p-play{flex:1;display:grid;grid-template-columns:auto minmax(0,1fr);gap:clamp(40px,6vw,110px);align-items:center;margin-top:20px}
.p-deck{position:relative;--s:min(30vw,56vh);width:calc(var(--s)*1.5);height:var(--s)}
.p-sleeve{position:absolute;left:0;top:0;width:var(--s);height:var(--s);overflow:hidden;background:var(--red);box-shadow:0 18px 40px rgba(110,20,60,.3)}
.p-sleeve b{position:absolute;left:8%;right:8%;top:8%;font-weight:900;font-size:calc(var(--s)*.15);line-height:.98;letter-spacing:-.05em;overflow-wrap:break-word}
.p-sleeve img{position:absolute;inset:0;width:100%;height:100%;object-fit:cover}
.p-disc{position:absolute;left:calc(var(--s)*.52);top:2%;width:96%;width:calc(var(--s)*.96);aspect-ratio:1;border-radius:50%;transition:transform .42s cubic-bezier(.5,0,.2,1)}
.p-deck.swap .p-disc{transform:translateX(-52%)}
.p-disc>span{position:absolute;inset:0;border-radius:50%;background:radial-gradient(circle,#0000 0 17%,#17130f 17.4%),#17130f;overflow:hidden}
.p-disc>span::before{content:"";position:absolute;inset:0;border-radius:50%;background:repeating-radial-gradient(circle,#17130f 0 1.2px,#2c2723 1.6px 2.6px)}
.p-disc>span::after{content:"";position:absolute;inset:0;border-radius:50%;background:conic-gradient(from 20deg,#fff0 0 8%,#ffffff2e 13%,#fff0 19% 56%,#ffffff24 63%,#fff0 70%)}
.p-label{position:absolute;inset:31%;width:38%;height:38%;border-radius:50%;object-fit:cover;background:var(--sun)}
.p-disc::after{content:"";position:absolute;inset:48.6%;border-radius:50%;background:var(--pink)}
.p-songs{list-style:none;margin:0;padding:0}
.p-songs button{display:grid;grid-template-columns:minmax(0,1fr) auto;gap:2px 20px;align-items:baseline;width:100%;padding:clamp(9px,1.5vh,17px) 0;border:0;border-top:2px solid var(--ink);background:none;color:inherit;font:inherit;text-align:left;cursor:pointer;-webkit-tap-highlight-color:transparent}
.p-songs strong{font-weight:900;font-size:clamp(21px,2.1vw,34px);line-height:1.12;letter-spacing:-.045em;transform-origin:0 100%;transition:color .2s}
.p-songs strong.han{letter-spacing:-.01em}
.p-songs small{grid-column:1;font-size:clamp(14px,1.1vw,17px)}
.p-songs em{font-style:normal;font-size:clamp(14px,1.1vw,17px);font-variant-numeric:tabular-nums;white-space:nowrap}
.p-songs [aria-pressed=true] strong{color:#c4200a}
@media (hover:hover){.p-songs button:hover strong{color:#c4200a}.p-ends a:hover{rotate:0deg}}

.p-read{--bg:var(--leaf);--fg:var(--paper)}
.p-books{list-style:none;margin:0;padding:clamp(20px,4vh,40px) 0 0;flex:1;display:flex;justify-content:center;align-items:center}
.p-books li{flex:0 1 auto;width:min(18.6vw,42vh);margin:0 -.35vw;transform:translateY(var(--y)) rotate(var(--r));transition:transform .45s cubic-bezier(.16,1,.3,1);position:relative;outline:none}
.p-books .art{position:relative;display:block;width:100%;aspect-ratio:5/7.4;object-fit:cover;overflow:hidden;box-shadow:0 18px 36px rgba(0,24,12,.42);background:var(--c);color:var(--d)}
.p-books .art::after{content:"";position:absolute;inset:0 auto 0 0;width:5%;background:linear-gradient(90deg,#0000 55%,#0002 70%,#0000)}
.p-books .art svg{position:absolute;inset:0;width:100%;height:100%;fill:currentColor}
.p-books .art b,.p-books .art em{position:absolute;left:11%;right:9%;color:var(--t)}
.p-books .art b{top:7%;font-weight:900;font-size:clamp(17px,min(2.1vw,4.2vh),36px);line-height:1;letter-spacing:-.045em;overflow-wrap:break-word;hyphens:auto}
.p-books .art b.han{letter-spacing:0;line-height:1.14}
.p-books .art em{bottom:6%;font-style:normal;font-size:clamp(11px,.95vw,15px);line-height:1.25}
.p-books .n{display:block;margin-top:16px;text-align:center;font-size:clamp(13px,1.1vw,17px);line-height:1.3}
.p-books .n strong{display:block;font-weight:600}
.p-books li:is(:hover,:focus-visible){transform:translateY(calc(var(--y) - 22px)) rotate(0deg) scale(1.05);z-index:3}

.p-wish{--bg:var(--red)}
.p-wish .p-in{justify-content:center;align-items:center;text-align:center;gap:clamp(18px,3.4vh,34px);font-size:clamp(17px,1.7vw,26px)}
.p-wish h2{font-size:clamp(66px,15.5vw,250px);line-height:.82;letter-spacing:-.07em;color:var(--paper)}
.p-wish h2.han{font-size:clamp(58px,14vw,220px);line-height:1.06}
.p-wish h2.own,.p-wish h2.han.own{font-size:var(--wide);line-height:1;letter-spacing:-.055em}
.p-wish h2.han.own{letter-spacing:-.01em;line-height:1.14}
.p-wish h2 span{display:inline-block;white-space:nowrap}
.p-wish h2 i{display:inline-block;font-style:normal}
.p-wish p{margin:0;max-width:32em;text-wrap:balance}
.p-share{display:flex;flex-wrap:wrap;justify-content:center;gap:12px;margin-top:8px}
.p-share button{font:600 17px/1 Inter,-apple-system,"PingFang SC",sans-serif;border:2px solid var(--ink);border-radius:980px;padding:15px 30px;min-width:140px;cursor:pointer;background:var(--ink);color:var(--paper)}
.p-share button.second{background:none;color:var(--ink)}
.print :is(button,a,li):focus-visible{outline:3px solid currentColor;outline-offset:4px}
.print .cta{position:relative;margin:0;max-width:none;border-radius:0;background:var(--paper);padding:clamp(60px,11vh,110px) 24px 72px}
.print .cta h2,.print .cta h2.cjk{font:900 clamp(34px,4.6vw,68px)/1 Inter,"PingFang SC","Hiragino Sans",sans-serif!important;letter-spacing:-.05em!important;margin:22px 0 12px}
.print .cta p{color:var(--ink)}
.print .cta .btn{background:var(--ink)}
.print footer{background:var(--paper);color:#6b5f4f;border-color:rgba(23,19,15,.14)}

.p-nav{display:none}
.live .p-nav{display:block}
.p-nav button{position:fixed;z-index:8;right:10px;width:40px;height:40px;padding:0;border:0;border-radius:50%;display:grid;place-items:center;background:var(--ink);color:var(--paper);box-shadow:0 0 0 1.5px var(--paper);cursor:pointer;transition:opacity .2s,scale .2s;-webkit-tap-highlight-color:transparent;touch-action:manipulation}
.p-nav svg{width:16px;height:auto;fill:currentColor;display:block}
.p-nav .up{bottom:calc(70px + var(--foot))}
.p-nav .up svg{rotate:180deg}
.p-nav .down{bottom:calc(22px + var(--foot))}
.p-nav button:active{scale:.92}
.p-nav button:disabled{opacity:0;pointer-events:none}

@media (prefers-reduced-motion:no-preference){
  .p-fan img{animation:p-deal .8s cubic-bezier(.16,1,.3,1) calc(.15s + var(--i)*.09s) backwards}
  .live .p-run{animation:p-run 34s linear infinite paused}
  .live .p-lane>div{animation:p-half 90s linear infinite paused}
  .live .p-disc>span{animation:p-spin 4.5s linear infinite paused}
  .live .on :is(.p-run,.p-lane>div,.p-disc>span){animation-play-state:running}
  .live .p-bars i{transform:scaleY(0);transition:transform .8s cubic-bezier(.16,1,.3,1) calc(var(--i)*40ms)}
  .live .p-bars b{opacity:0;transition:opacity .3s calc(.35s + var(--i)*40ms)}
  .live .seen .p-bars i{transform:none}
  .live .seen .p-bars b{opacity:1}
  .live .p-books li{transition-delay:calc(var(--i)*50ms)}
  .live .p-read:not(.seen) .p-books li{transform:translateY(70vh) rotate(0deg)}
  .live .p-read.done .p-books li{transition-delay:0s}
  .live .p-wish h2 i{transform:translateY(-110vh) rotate(var(--r))}
  .live .p-wish.seen h2 i{transform:none;transition:transform .9s cubic-bezier(.3,1.35,.5,1) calc(var(--i)*45ms)}
}
@keyframes p-deal{from{transform:translateY(90vh) rotate(calc(var(--r)*-4))}}
@keyframes p-run{to{transform:translateX(-50%)}}
@keyframes p-half{to{transform:translateX(-100%)}}
@keyframes p-spin{to{transform:rotate(1turn)}}

@media (max-width:760px),(orientation:portrait){
  .p-year b{font-size:min(74vw,calc(var(--u)*38));line-height:.76;text-align:center}
  .p-year b span{display:block}
  .p-hero b{font-size:var(--tall)}
  .p-hero{align-items:center;padding:0 0 min(26vw,20vh)}
  .p-hero .wide{display:none}
  .p-hero .tall{display:block}
  .p-fan{bottom:1%;gap:2vw}
  .p-wish h2.own,.p-wish h2.han.own{font-size:var(--tall)}
  .p-fan img{width:min(19vw,15vh);margin:0 -1vw}
  .live .p-stage h2{font-size:26px}
  .live .p-pile{left:var(--pad);right:var(--pad);width:auto;top:calc(100px + var(--top) + var(--u)*21);height:calc(var(--u)*42);aspect-ratio:auto}
  .live .p-nav{display:none}
  .live .p-names{width:auto}
  .live .p-names b{font-size:calc(var(--u)*19);margin-bottom:.2em}
  .p-lane img{height:calc(var(--u)*25 + var(--foot)*.34)}
  .p-lanes{justify-content:flex-start;padding-top:5vw}
  .p-wish h2{font-size:21.5vw}
  .p-wish h2.han{font-size:20vw}
  .p-row{flex-direction:column;gap:26px}
  .p-ends{width:100%}
  .p-ends a{flex:1;width:0;min-width:0}
  .p-ends a+a{margin-top:10px}
  .p-bars{min-height:200px}
  .p-months .p-in,.p-music .p-in{padding-bottom:calc(30px + var(--foot))}
  .p-play{grid-template-columns:minmax(0,1fr);gap:24px;align-content:space-evenly}
  .p-deck{--s:min(56vw,calc(var(--u)*31))}
  .p-songs button{padding:8px 0}
  .p-books{flex-wrap:wrap;align-content:center;gap:26px 0}
  .p-books li{width:min(29.5vw,calc(var(--u)*21));margin:0 -.6vw}
  .p-books .art b{font-size:min(4.1vw,2.6svh)}
  .p-books .art em{font-size:10.5px}
  .p-books .n{margin-top:9px;font-size:12px}
}
`;

// Set before anything shows, so sheets never jump into place.
export const PRINT_HEAD = `if(window.yingxia)document.documentElement.classList.add("in-app");if(CSS.supports("height","100svh"))document.documentElement.classList.add("live")`;

export const PRINT_SCRIPT = `(()=>{const d=document,root=d.documentElement,$=s=>d.querySelector(s),all=s=>[...d.querySelectorAll(s)],still=matchMedia("(prefers-reduced-motion:reduce)").matches;
const copy=$("[data-copy]"),share=$("[data-share]"),url=location.origin+location.pathname;
copy.onclick=async()=>{try{await navigator.clipboard.writeText(url);const t=copy.textContent;copy.textContent=copy.dataset.copy;setTimeout(()=>copy.textContent=t,1600)}catch{prompt("",url)}};
if(navigator.share)share.onclick=()=>navigator.share({title:d.title,url}).catch(()=>{});else share.remove();
const songs=all(".p-songs button"),deck=$(".p-deck");let swap;
songs.forEach(b=>b.onclick=()=>{if(b.getAttribute("aria-pressed")==="true")return;songs.forEach(o=>o.setAttribute("aria-pressed",o===b));clearTimeout(swap);deck.classList.add("swap");
swap=setTimeout(()=>{const art=b.dataset.art,name=$(".p-sleeve b"),from=b.querySelector("strong"),old=$(".p-sleeve img"),label=d.createElement(art?"img":"span");name.textContent=from.textContent;name.className=from.className;old&&old.remove();label.className="p-label";if(art){label.alt="";label.src=art;const cover=d.createElement("img");cover.alt="";cover.src=art;$(".p-sleeve").append(cover)}$(".p-label").replaceWith(label);deck.classList.remove("swap")},still?0:430)});
if(!root.classList.contains("live"))return;
const stack=$(".p-stack"),sheets=all(".p"),pile=$(".p-top"),cards=all(".p-pile li"),names=all(".p-names li"),lanes=all(".p-lane"),up=$(".p-nav .up"),down=$(".p-nav .down");
const lean=[-2.2,2.6,-1.2,3.2,-2.8],clamp=v=>Math.min(1,Math.max(0,v));let tops=[],stops=[],vh=0,queued=false;
const measure=()=>{vh=innerHeight;let y=stack.getBoundingClientRect().top+scrollY;const h=sheets.map(s=>s.offsetHeight);tops=[];stops=[];
sheets.forEach((s,i)=>{s.style.top=Math.min(0,vh-h[i])+"px";tops.push(y);if(s===pile&&cards.length>1){const step=(h[i]-vh)/(cards.length-1);cards.forEach((_,k)=>stops.push(y+step*k))}else{stops.push(y);if(h[i]>vh+60)stops.push(y+h[i]-vh)}y+=h[i]});
stops.push(root.scrollHeight-vh);stops=stops.map(Math.round);draw()};
const draw=()=>{queued=false;const y=scrollY;
sheets.forEach((s,i)=>{const on=tops[i]<y+vh&&(i+1===sheets.length||tops[i+1]>y);s.classList.toggle("on",on);if(on&&y+vh>tops[i]+vh*.45&&!s.classList.contains("seen")){s.classList.add("seen");setTimeout(()=>s.classList.add("done"),1200)}});
if(pile){const i=sheets.indexOf(pile),run=pile.offsetHeight-vh,at=run>0?clamp((y-tops[i])/run)*(cards.length-1):0,near=Math.round(at);
cards.forEach((c,k)=>{let t=k?clamp((at-k+1)*1.15):1;if(still)t=k<=near?1:0;const e=1-Math.pow(1-t,3),r=lean[k%5];c.style.transform="translate("+(k%2?1:-1)*k*.35+"%,"+((1-e)*125).toFixed(2)+"vh) rotate("+(r+(1-e)*(k%2?16:-16)).toFixed(2)+"deg)"});
names.forEach((n,k)=>n.classList.toggle("on",k===near))}
lanes.forEach((l,i)=>{const w=sheets.indexOf(l.closest(".p")),x=still?0:(y-tops[w])*.32*(i%2?1:-1);l.style.transform="translateX("+(x-vh*.5).toFixed(1)+"px)"});
up.disabled=y<stops[0]+8;down.disabled=y>stops[stops.length-1]-8};
const ask=()=>{if(!queued){queued=true;requestAnimationFrame(draw)}};let trip=0,goal=null;
const go=(to,swiped)=>{cancelAnimationFrame(trip);goal=to;if(still){scrollTo(0,to);goal=null;return}const from=scrollY,long=Math.min(1100,520+Math.abs(to-from)*.5),s=performance.now();
const step=t=>{const p=clamp((t-s)/long),e=swiped?1-Math.pow(1-p,3):p<.5?4*p*p*p:1-Math.pow(2-2*p,3)/2;scrollTo(0,from+(to-from)*e);if(p<1)trip=requestAnimationFrame(step);else goal=null};trip=requestAnimationFrame(step)};
const turn=way=>{const y=goal??scrollY,to=way>0?stops.find(s=>s>y+8):stops.findLast(s=>s<y-8);if(to!==undefined)go(to)};
up.onclick=()=>turn(-1);down.onclick=()=>turn(1);
const drop=()=>{cancelAnimationFrame(trip);goal=null};addEventListener("wheel",drop,{passive:true});
let hold=null;if(!still){addEventListener("touchstart",e=>{if(e.target.closest(".p-nav"))return;if(e.touches.length>1){hold=null;return}const t=e.touches[0],aim=goal;drop();hold={x:t.clientX,y:t.clientY,from:scrollY,aim,axis:"",trail:[[e.timeStamp,t.clientY]]}},{passive:true});
addEventListener("touchmove",e=>{if(!hold||e.touches.length>1)return;if(e.cancelable)e.preventDefault();const t=e.touches[0],x=t.clientX-hold.x,y=t.clientY-hold.y;hold.trail.push([e.timeStamp,t.clientY]);if(!hold.axis&&Math.hypot(x,y)>7)hold.axis=Math.abs(y)>=Math.abs(x)?"y":"x";if(hold.axis==="y")scrollTo(0,hold.from-y)},{passive:false});
const lift=e=>{if(!hold||e.touches.length)return;const {axis,aim,from,trail,y:began}=hold,now=e.timeStamp,last=trail[trail.length-1];hold=null;if(axis!=="y"){if(aim!==null)go(aim,1);return}
const near=trail.filter(p=>now-p[0]<100),fast=near.length>1&&now-last[0]<60?(near[0][1]-last[1])/Math.max(8,last[0]-near[0][0]):0,moved=began-last[1];
const way=e.type==="touchcancel"?0:Math.abs(fast)>.2&&Math.abs(moved)>14?(fast*moved>0?Math.sign(moved):0):Math.abs(moved)>40?Math.sign(moved):0,base=aim??from,close=stops.reduce((a,b)=>Math.abs(b-scrollY)<Math.abs(a-scrollY)?b:a);
let to=way?(way>0?stops.find(s=>s>base+8):stops.findLast(s=>s<base-8))??close:aim??close;if(way&&(close-to)*way>0)to=close;go(to,1)};addEventListener("touchend",lift,{passive:true});addEventListener("touchcancel",lift,{passive:true})}
addEventListener("keydown",e=>{if(e.metaKey||e.ctrlKey||e.altKey||e.shiftKey)return;const way={ArrowDown:1,ArrowUp:-1}[e.key];if(way){e.preventDefault();turn(way);return}
const side={ArrowRight:1,ArrowLeft:-1}[e.key];if(side&&songs.length&&deck.closest(".p").classList.contains("on")){const at=songs.findIndex(b=>b.getAttribute("aria-pressed")==="true");songs[(at+side+songs.length)%songs.length].click()}});
addEventListener("scroll",ask,{passive:true});addEventListener("resize",measure);addEventListener("load",measure);measure()})()`;

// Drawn covers for books without one: [paper, shape, lettering] and a shape on a 100 x 148 page.
const COVERS: [string, string, string, string][] = [
  ["#ff4a1c", "#17130f", "#17130f", '<circle cx="62" cy="94" r="33"/>'],
  ["#fff2d9", "#2443e6", "#17130f", '<path d="M0 148v-37a50 50 0 0 1 100 0v37H76v-37a26 26 0 0 0-52 0v37z"/>'],
  ["#ffc62e", "#0d5a3a", "#17130f", '<path d="M0 124 25 74l25 50 25-50 25 50v24H0z"/>'],
  ["#ffb5d2", "#c4200a", "#17130f", '<path d="M14 66h72v12H14zm0 20h72v12H14zm0 20h72v12H14z"/>'],
  ["#2443e6", "#ffc62e", "#fff2d9", '<path d="M50 60a37 37 0 0 1 0 74z"/><path d="M46 60a37 37 0 0 0 0 74z" fill="#ff4a1c"/>'],
];

export function printPage(y: PrintYear) {
  const { esc, fill, lang } = y;
  const han = (text: string) => (y.isCJK(text) || /[\uac00-\ud7af]/.test(text) ? ' class="han"' : "");
  const heading = (text: string) => `<h2${han(text)}>${esc(text)}</h2>`;
  const open = (title: PrintTitle) => (title.link ? ` href="${esc(title.link)}" target="_blank" rel="noopener"` : "");
  const image = (src: string, alt = "", extra = ' loading="lazy"') => `<img src="${esc(src)}" alt="${esc(alt)}"${extra}>`;
  const sheet = (name: string, inside: string) => `<section class="p p-${name}"><div class="p-in">${inside}</div></section>`;

  const lean = [-7, 4, -3, 6, -5], drop = [4, -9, 6, -5, 8];
  const fan = y.posters.slice(0, 5).map(({ src }, i) => image(src, "", ` style="--i:${i};--r:${lean[i]}deg;--y:${drop[i]}%"`)).join("");
  // The band is one list, repeated until it is wider than any screen, twice over so it loops.
  const list = y.totals.map(({ n, label }) => `<li><b>${esc(n)}</b>${esc(label)}</li>`).join("");
  const again = y.totals.length ? Math.ceil(16 / y.totals.length) : 0;
  const band = list ? `<div class="p-band"><div class="p-run"><ul>${list}</ul>${`<ul aria-hidden="true">${list}</ul>`.repeat(again * 2 - 1)}</div></div>` : "";
  // Words of any length, as large as their lines allow: one setting for wide screens, one for tall.
  const sized = (text: string, wideHigh: number, tallHigh: number, leading: number) => {
    const wide = fit(text, 86, wideHigh, leading, 3), tall = fit(text, 88, tallHigh, leading);
    return { wide, tall, style: `--wide:min(${wide.size.toFixed(2)}vw,${(wide.size * 1.7).toFixed(2)}svh);--tall:min(${tall.size.toFixed(2)}vw,${(tall.size * 0.52).toFixed(2)}svh)` };
  };
  const hero = y.hero ? sized(y.hero, 27, 74, y.isCJK(y.hero) ? 1.06 : 0.92) : null, lines = (all: string[]) => all.map((line) => `<span>${esc(line)}</span>`).join("");
  const opening = hero ? `<div class="p-year p-hero" aria-label="${esc(y.hero)}" role="img" style="${hero.style}"><b class="wide${han(y.hero) ? " han" : ""}">${lines(hero.wide.lines)}</b><b class="tall${han(y.hero) ? " han" : ""}">${lines(hero.tall.lines)}</b>`
    : `<div class="p-year" aria-label="${y.year}" role="img"><b><span>${String(y.year).slice(0, 2)}</span><span>${String(y.year).slice(2)}</span></b>`;
  const cover = sheet("cover", `<div class="p-who">${y.person}<div><h1${han(y.name)}>${esc(y.name)}</h1><p>${esc(y.say("subtitle"))}${y.through ? ` · ${esc(y.through)}` : ""}</p></div></div>
${opening}<div class="p-fan">${fan}</div></div>${band}`);

  const top = y.top.length ? `<section class="p p-top" style="--n:${y.top.length}"><div class="p-stage"><div class="p-in">${heading(y.say("most"))}
<ol class="p-pile" aria-hidden="true">${y.top.map((title) => `<li>${title.wide ? image(title.wide) : '<span class="none"></span>'}</li>`).join("")}</ol>
<ol class="p-names">${y.top.map((title, i) => `<li${i ? "" : ' class="on"'}><b aria-hidden="true">${i + 1}</b><a${open(title)}><strong${han(title.name)}>${esc(title.name)}</strong></a><span>${esc(title.facts)}</span></li>`).join("")}</ol></div></div></section>` : "";

  // Three lanes with the posters shared out, each long enough to cross a wide screen, twice over.
  const lanes = [0, 1, 2].map((row) => y.posters.filter((_, i) => i % 3 === row)).filter((lane) => lane.length);
  const wall = y.posters.length < 6 ? "" : sheet("wall", `${heading(y.say("wall"))}<div class="p-lanes">${lanes.map((lane) => {
    const times = Math.ceil(14 / lane.length), run = (alt: boolean) => lane.map(({ name, src }) => image(src, alt ? name : "")).join("");
    return `<div class="p-lane"><div>${run(true)}${run(false).repeat(times - 1)}</div><div aria-hidden="true">${run(false).repeat(times)}</div></div>`;
  }).join("")}</div>`);

  const peak = Math.max(1, ...y.months.map(({ n }) => n)), best = y.months.findIndex(({ n }) => n === peak);
  const ends = y.ends.length === 2 ? `<div class="p-ends">${y.ends.map((title) => `<a${open(title)}>${title.wide ? image(title.wide) : ""}<small>${esc(title.label)}</small><strong>${esc(title.name)}</strong></a>`).join("")}</div>` : "";
  const months = y.months.length ? sheet("months", `<div class="p-row">${heading(y.busiest)}${ends}</div>
<ul class="p-bars">${y.months.map(({ short, label, n }, i) => `<li${i === best ? ' class="max"' : ""} aria-label="${esc(label)}"><div aria-hidden="true"><i style="--h:${n ? Math.max(1.5, (n / peak) * 86).toFixed(1) : 0}%;--i:${i}"></i>${n ? `<b style="--h:${Math.max(1.5, (n / peak) * 86).toFixed(1)}%;--i:${i}">${n}</b>` : ""}</div><span aria-hidden="true">${esc(short)}</span></li>`).join("")}</ul>`) : "";

  const art = (src: string, name: string) => (src ? `<img class="${name}" src="${esc(src)}" alt="">` : `<span class="${name}"></span>`);
  const music = y.songs.length ? sheet("music", `${heading(y.say("music"))}<div class="p-play"><div class="p-deck" aria-hidden="true"><div class="p-disc"><span>${art(y.songs[0].art, "p-label")}</span></div><div class="p-sleeve"><b${han(y.songs[0].title)}>${esc(y.songs[0].title)}</b>${y.songs[0].art ? image(y.songs[0].art, "", "") : ""}</div></div>
<ol class="p-songs">${y.songs.map((song, i) => `<li><button type="button" aria-pressed="${!i}" data-art="${esc(song.art)}"><strong${han(song.title)}>${esc(song.title)}</strong><em>${esc(song.plays)}</em><small>${esc(song.artists)}</small></button></li>`).join("")}</ol></div>`) : "";

  const tilt = [-5, 3, -2, 4, -4], rise = [10, -12, 8, -8, 12];
  const books = y.books.length ? sheet("read", `${heading(y.say("books"))}<ul class="p-books">${y.books.map((book, i) => {
    const [paper, shape, ink, drawing] = COVERS[i % COVERS.length];
    const face = book.cover ? `<img class="art" src="${esc(book.cover)}" alt="" loading="lazy">`
      : `<div class="art" style="--c:${paper};--d:${shape};--t:${ink}" lang="${han(book.title) ? "" : "en"}"><svg viewBox="0 0 100 148" preserveAspectRatio="xMidYMax slice" aria-hidden="true">${drawing}</svg><b${han(book.title)}>${esc(book.title)}</b>${i % 5 === 0 || i % 5 === 3 ? `<em>${esc(book.author)}</em>` : ""}</div>`;
    return `<li tabindex="0" style="--i:${i};--r:${tilt[i % 5]}deg;--y:${rise[i % 5]}px">${face}<span class="n">${book.cover ? `<strong>${esc(book.title)}</strong>` : ""}${esc(book.facts)}</span></li>`;
  }).join("")}</ul>`) : "";

  let letter = 0;
  const greeting = y.message || WISH.greeting[lang], own = y.message ? sized(y.message, 27, 96, y.isCJK(y.message) ? 1.14 : 1) : null;
  const letters = (own ? pieces(greeting) : greeting.split(" ").map((word) => `${word} `)).map((word) => `<span>${[...word.trim()].map((c) => `<i style="--i:${letter};--r:${((letter++ * 37) % 50) - 25}deg">${esc(c)}</i>`).join("")}</span>${/\s$/.test(word) ? " " : "<wbr>"}`).join("");
  const wish = sheet("wish", `<p>${esc(own ? y.name : fill(WISH.from[lang], { name: y.name }))}</p><h2 class="${[han(greeting) && "han", own && "own"].filter(Boolean).join(" ")}"${own ? ` style="${own.style}"` : ""} aria-label="${esc(greeting)}">${letters}</h2><p>${esc(own ? P.end[lang] : fill(WISH.wish[lang], { year: String(y.year + 1) }))}</p>
<div class="p-share"><button type="button" data-share>${esc(S.share[lang])}</button><button type="button" class="second" data-copy="${esc(S.copied[lang])}">${esc(S.copy[lang])}</button></div>`);

  const [width, height, transform, path] = SF["chevron.down"];
  const arrow = (name: "up" | "down") => `<button type="button" class="${name}" aria-label="${TURN[name][lang]}" title="${TURN[name][lang]}"><svg viewBox="0 0 ${width} ${height}" aria-hidden="true"><path transform="${transform}" d="${path}"/></svg></button>`;
  return `<div class="p-stack">${cover}${top}${wall}${months}${music}${books}${wish}</div><nav class="p-nav">${arrow("up")}${arrow("down")}</nav>`;
}
