
// src/lib/host.ts
var request = (url, options = {}) => globalThis.req(url, options);
function randomHex(count2) {
  let out = "";
  for (let i = 0; i < count2; i++) out += "0123456789abcdef"[Math.floor(Math.random() * 16)];
  return out;
}
function extension(ext) {
  if (ext && typeof ext === "object") return ext;
  try {
    const value = JSON.parse(String(ext || "{}"));
    return value && typeof value === "object" ? value : {};
  } catch {
    return {};
  }
}

// src/lib/i18n.ts
var tables = {
  "zh-Hans": {
    // Signing in to Hongguo (src/sites/hongguo/account.ts), as the app worded it before it moved here.
    "Hongguo didn't answer. Try again.": "红果没有响应，请重试。",
    "Couldn't get a sign-in code. Try again.": "无法获取登录二维码，请重试。",
    "Sign-in was approved, but Hongguo didn't return a login. Try again.": "已确认登录，但红果没有返回登录信息，请重试。",
    "Hongguo often won't play for devices that aren't signed in. Open the Hongguo app on your phone, scan this code, and confirm the sign-in.": "红果常常不为未登录的设备播放。请在手机上打开红果短剧 App，扫描此码并确认登录。",
    "Hongguo episodes play as this account. Sign-in details stay on this device.": "红果短剧以此账号播放。登录信息只保存在本机。",
    // Music channels (src/music/resolve.ts), as the app worded them before they moved here.
    "GD Music": "GD音乐台",
    "Migu": "咪咕",
    "Nianxin": "念心",
    "Xinghai": "星海",
    "Migu Music": "咪咕音乐",
    "Kuwo Music and NetEase Cloud Music": "酷我音乐和网易云音乐",
    "QQ Music": "QQ 音乐",
    "NetEase Cloud Music": "网易云音乐",
    "Kuwo Music and NetEase Cloud Music, when the others fail": "酷我音乐和网易云音乐，其他通道失败时使用",
    "QQ Music, when VKeys fails": "QQ 音乐，VKeys 失败时使用",
    "HYW key": "HYW 密钥",
    "Source: GD Music (music.gdstudio.xyz)": "音源：GD音乐台(music.gdstudio.xyz)",
    "Source: Xinghai (yy.zddyr.top)": "音源：星海（yy.zddyr.top）",
    "HYW stays off until you enter the key from its published script. GD Music (music.gdstudio.xyz) is for personal, non-commercial use and allows 50 requests every 5 minutes.": "填入 HYW 公开脚本中的密钥后才会启用。GD音乐台(music.gdstudio.xyz)仅限个人非商业使用，每 5 分钟最多 50 次请求。",
    "Xinghai (yy.zddyr.top) asks to be credited and not overused, so it is only asked when the other channels fail.": "星海（yy.zddyr.top）要求注明来源且勿滥用，因此只在其他通道失败时使用。",
    "Following": "关注",
    "Original": "原画",
    "Super HD": "超清",
    "HD": "高清",
    "SD": "标清",
    "Sign in to Douyin to search its live rooms.": "登录抖音后即可搜索直播间。",
    "Douyin no longer accepts this sign-in. Sign in again in Settings.": "抖音登录已失效，请在设置中重新登录。",
    "All": "全部",
    "Bilibili": "哔哩哔哩",
    "Bilibili Live": "哔哩哔哩直播",
    "Douyu Live": "斗鱼直播",
    "Huya Live": "虎牙直播",
    "Douyin Live": "抖音直播",
    "Hongguo": "红果短剧",
    "Xifan": "西饭短剧",
    "Hema": "河马短剧",
    "Recommended": "推荐",
    "Episode %@": "第 %@ 集",
    "%@ Episodes": "共 %@ 集",
    "%@ of %@ episodes free": "免费 %@/%@ 集",
    "Live-action Drama": "真人剧",
    "Animated Drama": "漫剧",
    "AI Drama": "AI 剧",
    "Trending Dramas": "综合热播榜",
    "Trending Live-action": "真人热播榜",
    "Trending Animation": "漫剧热播榜",
    "Trending AI Drama": "AI 热播榜",
    "%@ could not be reached. Try again later.": "无法连接%@，请稍后再试。",
    "%@ returned incomplete data. Please refresh and try again.": "%@返回的数据不完整，请刷新后重试。",
    "This episode isn't free on %@.": "%@的这一集需要付费。",
    "Hongguo could not be reached. Try again later.": "暂时无法连接红果，请稍后重试。",
    "Hongguo returned incomplete data. Please refresh and try again.": "红果返回的数据不完整，请刷新后重试。",
    "Hongguo did not provide a playable source for this episode. Try again later.": "红果暂未提供本集的可用片源，请稍后重试。",
    "Hongguo is turning away playback requests right now. Try again later, or on another network if this keeps happening.": "红果暂时拒绝了播放请求，请稍后重试；如果一直这样，可以换个网络试试。",
    "Hongguo only offers this episode in ByteVC2, which this device can't play. Watch it in the Hongguo app.": "红果只提供了本集的 ByteVC2 编码版本，本设备无法播放，请在红果 App 中观看。",
    "Bilibili refused the request. Try again later.": "哔哩哔哩拒绝了请求，请稍后再试。",
    "Bilibili's video servers could not be reached. Try again later.": "无法连接哔哩哔哩的视频服务器，请稍后再试。",
    "This episode needs a Bilibili premium membership. Only a short preview is available.": "本集需要哔哩哔哩大会员，目前只能看到试看片段。",
    "This live room is not broadcasting right now.": "该直播间当前未开播。",
    "This live room has no stream this device can play.": "该直播间没有本设备可播放的视频流。"
  },
  "zh-Hant": {
    // Signing in to Hongguo (src/sites/hongguo/account.ts), as the app worded it before it moved here.
    "Hongguo didn't answer. Try again.": "紅果沒有回應，請重試。",
    "Couldn't get a sign-in code. Try again.": "無法取得登入 QR 碼，請重試。",
    "Sign-in was approved, but Hongguo didn't return a login. Try again.": "已確認登入，但紅果沒有回傳登入資訊，請重試。",
    "Hongguo often won't play for devices that aren't signed in. Open the Hongguo app on your phone, scan this code, and confirm the sign-in.": "紅果常常不為未登入的裝置播放。請在手機上打開紅果短劇 App，掃描此碼並確認登入。",
    "Hongguo episodes play as this account. Sign-in details stay on this device.": "紅果短劇以此帳號播放。登入資訊只保存在本機。",
    // Music channels (src/music/resolve.ts), as the app worded them before they moved here.
    "GD Music": "GD音樂台",
    "Migu": "咪咕",
    "Nianxin": "念心",
    "Xinghai": "星海",
    "Migu Music": "咪咕音樂",
    "Kuwo Music and NetEase Cloud Music": "酷我音樂和網易雲音樂",
    "QQ Music": "QQ 音樂",
    "NetEase Cloud Music": "網易雲音樂",
    "Kuwo Music and NetEase Cloud Music, when the others fail": "酷我音樂和網易雲音樂，其他通道失敗時使用",
    "QQ Music, when VKeys fails": "QQ 音樂，VKeys 失敗時使用",
    "HYW key": "HYW 金鑰",
    "Source: GD Music (music.gdstudio.xyz)": "音源：GD音樂台(music.gdstudio.xyz)",
    "Source: Xinghai (yy.zddyr.top)": "音源：星海（yy.zddyr.top）",
    "HYW stays off until you enter the key from its published script. GD Music (music.gdstudio.xyz) is for personal, non-commercial use and allows 50 requests every 5 minutes.": "填入 HYW 公開腳本中的金鑰後才會啟用。GD音樂台(music.gdstudio.xyz)僅限個人非商業使用，每 5 分鐘最多 50 次請求。",
    "Xinghai (yy.zddyr.top) asks to be credited and not overused, so it is only asked when the other channels fail.": "星海（yy.zddyr.top）要求註明來源且勿濫用，因此只在其他通道失敗時使用。",
    "Following": "關注",
    "Original": "原畫",
    "Super HD": "超清",
    "HD": "高清",
    "SD": "標清",
    "Sign in to Douyin to search its live rooms.": "登入抖音後即可搜尋直播間。",
    "Douyin no longer accepts this sign-in. Sign in again in Settings.": "抖音登入已失效，請在設定中重新登入。",
    "All": "全部",
    "Bilibili": "嗶哩嗶哩",
    "Bilibili Live": "嗶哩嗶哩直播",
    "Douyu Live": "鬥魚直播",
    "Huya Live": "虎牙直播",
    "Douyin Live": "抖音直播",
    "Hongguo": "紅果短劇",
    "Xifan": "西飯短劇",
    "Hema": "河馬短劇",
    "Recommended": "推薦",
    "Episode %@": "第 %@ 集",
    "%@ Episodes": "共 %@ 集",
    "%@ of %@ episodes free": "免費 %@/%@ 集",
    "Live-action Drama": "真人劇",
    "Animated Drama": "漫劇",
    "AI Drama": "AI 劇",
    "Trending Dramas": "綜合熱播榜",
    "Trending Live-action": "真人熱播榜",
    "Trending Animation": "漫劇熱播榜",
    "Trending AI Drama": "AI 熱播榜",
    "%@ could not be reached. Try again later.": "無法連線%@，請稍後再試。",
    "%@ returned incomplete data. Please refresh and try again.": "%@傳回的資料不完整，請重新整理後重試。",
    "This episode isn't free on %@.": "%@的這一集需要付費。",
    "Hongguo could not be reached. Try again later.": "暫時無法連接紅果，請稍後重試。",
    "Hongguo returned incomplete data. Please refresh and try again.": "紅果傳回的資料不完整，請重新整理後再試。",
    "Hongguo did not provide a playable source for this episode. Try again later.": "紅果暫未提供本集的可用片源，請稍後重試。",
    "Hongguo is turning away playback requests right now. Try again later, or on another network if this keeps happening.": "紅果暫時拒絕了播放請求，請稍後重試；如果一直這樣，可以換個網路試試。",
    "Hongguo only offers this episode in ByteVC2, which this device can't play. Watch it in the Hongguo app.": "紅果只提供本集的 ByteVC2 編碼版本，本裝置無法播放，請在紅果 App 中觀看。",
    "Bilibili refused the request. Try again later.": "嗶哩嗶哩拒絕了請求，請稍後再試。",
    "Bilibili's video servers could not be reached. Try again later.": "無法連線至嗶哩嗶哩的影片伺服器，請稍後再試。",
    "This episode needs a Bilibili premium membership. Only a short preview is available.": "本集需要嗶哩嗶哩大會員，目前只能觀看試看片段。",
    "This live room is not broadcasting right now.": "該直播間目前未開播。",
    "This live room has no stream this device can play.": "該直播間沒有本裝置可播放的影音串流。"
  },
  "ja": {
    // Signing in to Hongguo (src/sites/hongguo/account.ts), as the app worded it before it moved here.
    "Hongguo didn't answer. Try again.": "Hongguo から応答がありません。もう一度お試しください。",
    "Couldn't get a sign-in code. Try again.": "ログイン用コードを取得できませんでした。もう一度お試しください。",
    "Sign-in was approved, but Hongguo didn't return a login. Try again.": "サインインは承認されましたが、Hongguo からログイン情報が返ってきませんでした。もう一度お試しください。",
    "Hongguo often won't play for devices that aren't signed in. Open the Hongguo app on your phone, scan this code, and confirm the sign-in.": "Hongguo はサインインしていないデバイスでは再生しないことがよくあります。スマートフォンで Hongguo アプリを開き、このコードをスキャンしてサインインを確認してください。",
    "Hongguo episodes play as this account. Sign-in details stay on this device.": "Hongguo のエピソードはこのアカウントで再生します。サインイン情報はこのデバイスにのみ保存されます。",
    // Music channels (src/music/resolve.ts), as the app worded them before they moved here.
    "GD Music": "GD音乐台",
    "Migu": "咪咕",
    "Nianxin": "念心",
    "Xinghai": "星海",
    "Migu Music": "咪咕音楽",
    "Kuwo Music and NetEase Cloud Music": "酷我音楽と NetEase Cloud Music",
    "QQ Music": "QQ Music",
    "NetEase Cloud Music": "NetEase Cloud Music",
    "Kuwo Music and NetEase Cloud Music, when the others fail": "酷我音楽と NetEase Cloud Music（ほかが失敗したとき）",
    "QQ Music, when VKeys fails": "QQ Music（VKeys が失敗したとき）",
    "HYW key": "HYW キー",
    "Source: GD Music (music.gdstudio.xyz)": "音源：GD音乐台 (music.gdstudio.xyz)",
    "Source: Xinghai (yy.zddyr.top)": "音源：星海（yy.zddyr.top）",
    "HYW stays off until you enter the key from its published script. GD Music (music.gdstudio.xyz) is for personal, non-commercial use and allows 50 requests every 5 minutes.": "HYW は、公開スクリプトのキーを入力するまでオフのままです。GD音乐台 (music.gdstudio.xyz) は個人の非商用利用に限られ、5 分ごとに 50 リクエストまでです。",
    "Xinghai (yy.zddyr.top) asks to be credited and not overused, so it is only asked when the other channels fail.": "星海（yy.zddyr.top）は出典の明記と使いすぎないよう求めているため、ほかのチャンネルが失敗したときだけ使います。",
    "Following": "フォロー中",
    "Original": "オリジナル",
    "Super HD": "超高画質",
    "HD": "高画質",
    "SD": "標準画質",
    "Sign in to Douyin to search its live rooms.": "ライブルームを検索するにはDouyinにサインインしてください。",
    "Douyin no longer accepts this sign-in. Sign in again in Settings.": "Douyinがこのサインインを受け付けなくなりました。設定でもう一度サインインしてください。",
    "All": "すべて",
    "Bilibili": "ビリビリ",
    "Bilibili Live": "ビリビリ生配信",
    "Douyu Live": "斗魚ライブ",
    "Huya Live": "虎牙ライブ",
    "Douyin Live": "Douyinライブ",
    "Hongguo": "Hongguo",
    "Xifan": "Xifan",
    "Hema": "Hema",
    "Recommended": "おすすめ",
    "Episode %@": "エピソード %@",
    "%@ Episodes": "全 %@ 話",
    "%@ of %@ episodes free": "無料 %@/%@ 話",
    "Live-action Drama": "実写ドラマ",
    "Animated Drama": "アニメドラマ",
    "AI Drama": "AI ドラマ",
    "Trending Dramas": "総合人気ランキング",
    "Trending Live-action": "実写人気ランキング",
    "Trending Animation": "アニメ人気ランキング",
    "Trending AI Drama": "AI 人気ランキング",
    "%@ could not be reached. Try again later.": "%@に接続できませんでした。しばらくしてからもう一度お試しください。",
    "%@ returned incomplete data. Please refresh and try again.": "%@ から届いたデータが不完全です。更新してお試しください。",
    "This episode isn't free on %@.": "このエピソードは %@ では有料です。",
    "Hongguo could not be reached. Try again later.": "Hongguo に接続できません。しばらくしてから再試行してください。",
    "Hongguo returned incomplete data. Please refresh and try again.": "Hongguo のデータが不完全です。更新して再試行してください。",
    "Hongguo did not provide a playable source for this episode. Try again later.": "このエピソードの再生ソースがありません。しばらくしてから再試行してください。",
    "Hongguo is turning away playback requests right now. Try again later, or on another network if this keeps happening.": "Hongguo が現在再生リクエストを受け付けていません。しばらくしてから、それでも続く場合は別のネットワークで再試行してください。",
    "Hongguo only offers this episode in ByteVC2, which this device can't play. Watch it in the Hongguo app.": "このエピソードは本機で再生できない ByteVC2 形式でのみ提供されています。Hongguo アプリでご覧ください。",
    "Bilibili refused the request. Try again later.": "ビリビリがリクエストを拒否しました。しばらくしてからもう一度お試しください。",
    "Bilibili's video servers could not be reached. Try again later.": "ビリビリの動画サーバーに接続できません。しばらくしてからもう一度お試しください。",
    "This episode needs a Bilibili premium membership. Only a short preview is available.": "このエピソードはビリビリの大会員限定です。視聴できるのは短いプレビューのみです。",
    "This live room is not broadcasting right now.": "この配信ルームは現在配信していません。",
    "This live room has no stream this device can play.": "この配信ルームにはこのデバイスで再生できるストリームがありません。"
  }
};
function language(tag) {
  const value = String(tag || "").toLowerCase();
  if (value.startsWith("zh")) return /hant|tw|hk|mo/.test(value) ? "zh-Hant" : "zh-Hans";
  if (value.startsWith("ja")) return "ja";
  return "en";
}
function text(lang, key, ...args) {
  const template = (lang === "en" ? void 0 : tables[lang][key]) ?? key;
  let next = 0;
  return template.replace(/%@/g, () => String(args[next++] ?? ""));
}

// src/live/common.ts
var desktopAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36";
var mobileAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1";
var settings = { lang: "en", cookie: "", cdn: "" };
function configure(ext) {
  const options = extension(ext);
  settings.lang = language(options.lang);
  settings.cookie = String(options.cookie || "");
  settings.cdn = String(options.cdn || "");
}
var t = (key, ...args) => text(settings.lang, key, ...args);
var recommended = () => ({ id: "", name: t("Recommended") });
function fetchText(url, options = {}) {
  const headers = { "User-Agent": desktopAgent, ...options.headers || {} };
  const reply = request(url, { timeout: 15e3, ...options, headers });
  if (!(reply.code >= 200 && reply.code < 300)) throw new Error(`HTTP ${reply.code || 0} from ${hostOf(url)}`);
  return { content: reply.content || "", headers: reply.headers || {} };
}
var fetchJSON = (url, options = {}) => JSON.parse(fetchText(url, options).content || "{}");
var hostOf = (url) => {
  try {
    return new URL(url).host;
  } catch {
    return url;
  }
};
function address(base, query) {
  const encoded = query.map(([k, v]) => `${encodeURIComponent(k)}=${encodeURIComponent(String(v))}`).join("&");
  return encoded ? `${base}?${encoded}` : base;
}
var plain = (value) => String(value ?? "").replace(/<[^>]+>/g, "").replace(/&amp;/g, "&").replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&quot;/g, '"').replace(/&#39;/g, "'").trim();
function image(value) {
  const textValue = String(value ?? "");
  if (!textValue) return "";
  return textValue.startsWith("//") ? "https:" + textValue : textValue.replace(/^http:\/\//, "https://");
}
function count(value) {
  if (typeof value === "number") return value;
  let textValue = String(value ?? "").trim();
  if (!textValue) return 0;
  let scale = 1;
  if (textValue.endsWith("万")) {
    scale = 1e4;
    textValue = textValue.slice(0, -1);
  } else if (textValue.endsWith("亿")) {
    scale = 1e8;
    textValue = textValue.slice(0, -1);
  }
  return Math.round((Number(textValue) || 0) * scale);
}
var room = (id, title, host, cover, online, area) => ({ id: String(id), title: plain(title), host: plain(host), cover: image(cover), online: count(online), area: plain(area) });
var page = (pg) => Math.max(1, parseInt(String(pg), 10) || 1);
var quality = (flag) => {
  const n = parseInt(String(flag ?? ""), 10);
  return Number.isFinite(n) ? n : null;
};

// src/live/douyu.ts
var device = randomHex(32);

// Native Douyu v0.3: adapt 2.0.36 QR flow to SourceSignIn and ScriptHTTP jars.
// Only first-party web cookies are returned to SourceAccount (Keychain).
// LTP0 renewal is intentionally out of scope for this probe.
const loginHeaders = {
  Referer: "https://passport.douyu.com/member/login",
  "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/146.0.0.0 Safari/537.36",
  "X-Requested-With": "XMLHttpRequest"
};
function loginJSON(body) {
  const str = String(body || "").trim();
  const match = str.match(/^[\w$.]+\((\{[\s\S]*\})\);?$/);
  return JSON.parse(str[0] === "{" ? str : (match ? match[1] : "{}"));
}
function webCookies(value) {
  const fields = Object.create(null);
  const items = typeof value === "string" ? value.split(";").map(x => {const i=x.indexOf("="); return i>0?[x.slice(0,i).trim(),x.slice(i+1).trim()]:["",""];}) : Object.entries(value || {});
  for (const [k,v] of items) if (/^(?:acf_[a-z0-9_]+|dy_auth|dy_did)$/i.test(k) && typeof v === "string" && v && !/[\r\n;]/.test(v)) fields[k]=v;
  return fields;
}
function cookieHeader(fields) { return Object.keys(fields).sort().map(k=>k+"="+fields[k]).join("; "); }
function validLoginURL(value) { return /^https:\/\/(?:[a-z0-9-]+\.)*douyu\.com(?::443)?(?:[/?#]|$)/i.test(String(value || "")); }
function loginRequest(url, jar, opts={}) {
  if (!validLoginURL(url)) throw new Error("斗鱼登录地址不受信任");
  const reply = request(url, {...opts, jar, redirect:false, timeout:15000, headers:{...loginHeaders,...opts.headers}});
  if (!reply || !reply.code) throw new Error("斗鱼登录网络请求失败");
  return reply;
}
function loginOK(reply) {
  if (reply.code < 200 || reply.code >= 300) throw new Error("斗鱼登录请求失败 (HTTP " + reply.code + ")");
  return loginJSON(reply.content);
}
function checkedAccount(cookie) {
  const fields = webCookies(cookie);
  if (!(fields.acf_auth || fields.dy_auth || fields.acf_jwt_token)) return {valid:false};
  const reply=request("https://www.douyu.com/lapi/member/api/getInfo?client_type=0&d="+Date.now(), {
    headers:{"User-Agent":loginHeaders["User-Agent"],Referer:"https://www.douyu.com/",Accept:"application/json",Cookie:cookieHeader(fields)},
    cookies:false,redirect:false,timeout:15000
  });
  if (reply.code===401 || (reply.code>=300 && reply.code<400 && /https:\/\/passport\.douyu\.com\/member\/login(?:[/?#]|$)/i.test(String(reply.headers?.location || "")))) return {valid:false};
  if (reply.code!==200) throw new Error("暂时无法校验斗鱼账号 (HTTP "+reply.code+")");
  const obj=loginJSON(reply.content);
  if (Number(obj.error)===1) return {valid:false};
  const account=obj.msg || {};
  if (obj.error == null || Number(obj.error)!==0 || !/^[1-9]\d*$/.test(String(account.uid||""))) throw new Error("斗鱼账号校验未确认用户身份");
  return {valid:true,name:String(account.info?.nn || "")};
}
function account(action, input={}) {
  if (action==="start") {
    const jar="douyu-native-"+randomHex(32);
    const obj=loginOK(loginRequest("https://passport.douyu.com/scan/generateCode",jar,{method:"POST",headers:{"Content-Type":"application/x-www-form-urlencoded"},body:"client_id=1&isMultiAccount=0"}));
    const data=obj.data||{};
    if(obj.error==null || Number(obj.error)!==0 || !data.code || !/^https:\/\//i.test(String(data.url||""))) throw new Error("斗鱼二维码获取失败");
    const seconds=Number(data.expire);
    const deadline=Date.now()+1000*(Number.isFinite(seconds)&&seconds>0?Math.min(seconds,300):300);
    return {code:String(data.url),token:JSON.stringify({jar,code:String(data.code),deadline})};
  }
  if(action==="poll") {
    let tx; try {tx=JSON.parse(String(input.token||""));} catch {return {status:"expired"};}
    if(!tx || !/^douyu-native-[a-f0-9]{32}$/.test(tx.jar) || !tx.code || !(tx.deadline>Date.now())) return {status:"expired"};
    const obj=loginOK(loginRequest("https://passport.douyu.com/japi/scan/auth?time="+Date.now()+"&code="+encodeURIComponent(tx.code),tx.jar));
    const status=Number(obj.error);
    if(status===-1) return {status:"expired"};
    if(status===1) return {status:"scanned"};
    if(obj.error==null || status!==0) return {status:"waiting"};
    let url=String(obj.data?.url||"");
    if(!validLoginURL(url)) throw new Error("斗鱼登录回调地址无效");
    if(!/[?&]callback=/.test(url)) url+=(url.includes("?")?"&":"?")+"callback=appClient_json_callback";
    let finish;
    for(let i=0;i<6;i++) {
      finish=loginRequest(url,tx.jar,{cookiesFor:"https://www.douyu.com/",headers:{"X-Requested-With":"XMLHttpRequest"}});
      if(finish.code<300||finish.code>=400) break;
      const location=finish.headers?.location;
      if(!location) throw new Error("斗鱼登录回调缺少跳转地址");
      url=new URL(location,url).href;
      if(!validLoginURL(url)) throw new Error("斗鱼登录回调跳转不受信任");
    }
    const done=loginOK(finish);
    if(done.error==null || Number(done.error)!==0) throw new Error("斗鱼扫码登录完成失败");
    const fields=webCookies(finish.cookies);
    // Do not mark sign-in successful from the callback alone; require actual account identity.
    if(!fields.acf_jwt_token) throw new Error("扫码完成，但未取得斗鱼播放授权 Cookie");
    const cookie=cookieHeader(fields);
    const checked=checkedAccount(cookie);
    if(!checked.valid) throw new Error("扫码完成，但斗鱼账号凭据未通过校验");
    return {status:"signedIn",cookie,name:checked.name};
  }
  if(action==="check") return checkedAccount(input.cookie || settings.cookie);
  throw new Error("不支持的账号操作");
}

function areas() {
  const reply = fetchJSON("https://m.douyu.com/api/cate/list");
  const categories = (reply.data || {}).cate1Info || [];
  return [recommended(), ...categories.filter((c) => c.cate1Id != null && c.cate1Name).map((c) => ({ id: `1_${c.cate1Id}`, name: String(c.cate1Name) }))];
}
function rooms(area, pg) {
  const url = area ? `https://www.douyu.com/gapi/rkc/directory/mixList/${area}/${pg}` : `https://www.douyu.com/japi/weblist/apinc/allpage/6/${pg}`;
  const list = (fetchJSON(url).data || {}).rl || [];
  return list.filter((r) => r.type === 1 && r.rid != null).map((r) => room(r.rid, r.rn, r.nn, r.rs16 || r.rs1, r.ol, r.c2name || ""));
}
function search(keyword, pg) {
  const reply = fetchJSON(
    address("https://www.douyu.com/japi/search/api/searchShow", [["kw", keyword], ["page", pg], ["pageSize", 20]]),
    { headers: { Referer: "https://www.douyu.com/search/", Cookie: `dy_did=${device}; acf_did=${device}` } }
  );
  if (reply.error !== 0) throw new Error(String(reply.msg || "") || t("%@ could not be reached. Try again later.", t("Douyu Live")));
  return ((reply.data || {}).relateShow || []).filter((r) => r.rid != null).map((r) => room(r.rid, r.roomName, r.nickName, r.roomSrc, r.hot, r.cateName || t("Douyu Live")));
}
function sign(script, rid, time, did = device) {
  const g = globalThis;
  if (!g.window) g.window = globalThis;
  if (!g.CryptoJS || typeof g.CryptoJS.MD5 !== "function") {
    const native = g.nativeCrypto;
    g.CryptoJS = { ...g.CryptoJS || {}, MD5: (value) => {
      const hex = native({ op: "hash", alg: "md5", dataText: String(value) }).hex;
      return { toString: () => hex };
    } };
  }
  const indirect = eval;
  indirect(script);
  const signed = indirect(`ub98484234(${JSON.stringify(rid)}, ${JSON.stringify(did)}, ${JSON.stringify(String(time))})`);
  if (!signed) throw new Error("The sign function returned nothing");
  return String(signed);
}
// v0.3.6: explicit CDN selection probe; preserve v0.3 QR and PC authentication.
function stream(rid, rate) {
  const fields = webCookies(settings.cookie);
  if (!fields.acf_jwt_token) throw new Error("原生斗鱼 PC 测试：缺少登录播放凭据，请检查斗鱼账号");
  const did = [fields.dy_did, fields.acf_did].find(v => typeof v === "string" && /^[a-z0-9]{16,64}$/i.test(v)) || "10000000000000000000000000001501";
  const auth = cookieHeader(fields);
  const agent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/114.0.0.0 Safari/537.36 Edg/114.0.1823.43";
  const headers = { "User-Agent": agent, Referer: "https://www.douyu.com/", Cookie: auth };
  function ask(url, options = {}) {
    const reply = request(url, {cookies:false, redirect:false, timeout:15000, ...options, headers:{...headers,...options.headers}});
    if (reply.code !== 200) throw new Error("斗鱼 PC 取流请求失败 (HTTP " + reply.code + ")");
    const obj = JSON.parse(reply.content || "{}");
    if (obj.error == null || Number(obj.error) !== 0 || !obj.data) throw new Error("斗鱼 PC 接口失败 (code " + String(obj.error) + ")");
    return {data:obj.data, headers:reply.headers || {}};
  }
  function fetchLine(cdn) {
  const enc = ask("https://www.douyu.com/wgapi/livenc/liveweb/websec/getEncryption?did=" + encodeURIComponent(did));
  const d = enc.data, iterations = Number(d.enc_time);
  if (!d.key || !d.rand_str || !d.enc_data || d.enc_time == null || String(d.enc_time).trim() === "" || !Number.isSafeInteger(iterations) || iterations < 0 || iterations > 10000) throw new Error("斗鱼 PC 签名参数无效");
  const date = Date.parse(enc.headers.date || enc.headers.Date || "");
  const tt = String(Math.floor((Number.isFinite(date) ? date : Date.now()) / 1000));
  const md5 = value => globalThis.nativeCrypto({op:"hash",alg:"md5",dataText:String(value)}).hex;
  let value = String(d.rand_str);
  for (let i=0;i<iterations;i++) value=md5(value+String(d.key));
  const hash = md5(value+String(d.key)+(Number(d.is_special)===1?"":rid+tt));
  const params = {enc_data:String(d.enc_data),tt,did,auth:hash,cdn,rate:String(rate ?? 0),hevc:"0",fa:"0",ive:"0"};
  const body = Object.keys(params).map(k=>encodeURIComponent(k)+"="+encodeURIComponent(params[k])).join("&");
  const reply=ask("https://www.douyu.com/lapi/live/getH5PlayV1/"+encodeURIComponent(rid),{method:"POST",headers:{Referer:"https://www.douyu.com/"+rid,"Content-Type":"application/x-www-form-urlencoded"},body}).data;
  return reply;
  }
  // Discover lines from the actual response. Never guess a CDN code or rewrite a signed stream URL.
  const initial = fetchLine("");
  const validCode = value => typeof value === "string" && /^[a-z0-9_.-]{1,60}$/i.test(value);
  const lines = (Array.isArray(initial.cdnsWithName) ? initial.cdnsWithName : [])
    .filter(x => x && validCode(x.cdn));
  const defaultCode = validCode(initial.cdn) ? initial.cdn : "";
  const huawei = lines.find(x => /^(?:hw|huawei)(?:[0-9_.-]|$)/i.test(x.cdn) || /华为|huawei/i.test(String(x.name || "")));
  const alternative = lines.find(x => x.cdn !== defaultCode);
  const selected = lines.find(x => x.cdn === settings.cdn) || huawei || alternative || lines[0];
  const chosen = selected ? selected.cdn : "";
  // No hidden guest/HLS fallback. If explicit selection fails, keep its error visible.
  const reply = chosen ? fetchLine(chosen) : initial;
  const reported = validCode(reply.cdn) ? reply.cdn : "unknown";
  const safeHost = value => { try { return new URL(String(value || "")).hostname; } catch { return "unknown"; } };
  console.log("[036-CDN] room="+rid+" offered="+lines.map(x=>x.cdn).join(",")+" default="+(defaultCode||"unknown")+" asked="+(chosen||"auto")+" served="+reported+" host="+safeHost(reply.rtmp_url));
  const base=String(reply.rtmp_url||""), path=String(reply.rtmp_live||"");
  if (!/^https?:\/\//i.test(base)||!path) throw new Error("斗鱼 PC 接口未返回直播流");
  const url=base.replace(/\/$/,"")+"/"+path;
  const actual=reply.rate==null||String(reply.rate).trim()===""?null:Number(reply.rate);
  const confirmed=Number.isSafeInteger(actual)?actual:null;
  const qualities=(Array.isArray(reply.multirates)?reply.multirates:[]).filter(q=>q&&q.rate!=null&&String(q.rate).trim()!==""&&Number.isSafeInteger(Number(q.rate))&&q.name).map(q=>({id:Number(q.rate),label:String(q.name)}));
  console.log("[douyu native PC] room="+rid+" requested="+(rate??0)+" actual="+(confirmed??"unknown")+" format="+(/\.flv(?:[?#]|$)/i.test(url)?"flv":"unknown")+" qualities="+qualities.map(q=>q.id+":"+q.label).join(","));
  // No guest/HLS fallback, no cookie sent to CDN. A failure must remain observable.
  return {url,header:{"User-Agent":"libmpv",Referer:"https://www.douyu.com/"},qualities,...(confirmed===null?{}:{current:confirmed})};
}
var douyu_default = {
  init: configure,
  account,
  home: () => ({ areas: areas() }),
  category: (area, pg) => ({ rooms: rooms(area, page(pg)) }),
  search: (keyword, _quick, pg) => ({ rooms: search(String(keyword), page(pg)) }),
  play: (flag, id) => stream(String(id).replace(/\D/g, ""), quality(flag))
};
export {
  douyu_default as default
};
