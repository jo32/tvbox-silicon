// The words of /y/<id>, for both looks: Pro's film (recap.ts) and the printed sheets (recap-print.ts).
export type RecapLang = "en" | "ja" | "ko" | "zh-Hant" | "zh-Hans";

export const S = {
  title: { en: "{name}’s {year}", ja: "{name}さんの{year}年", ko: "{name}님의 {year}년", "zh-Hant": "{name} 的 {year}", "zh-Hans": "{name} 的 {year}" },
  subtitle: { en: "A year on Yingxia", ja: "映匣で過ごした一年", ko: "Yingxia와 함께한 한 해", "zh-Hant": "在映匣的一年", "zh-Hans": "在映匣的一年" },
  through: { en: "Through {date}", ja: "{date}まで", ko: "{date}까지", "zh-Hant": "截至 {date}", "zh-Hans": "截至 {date}" },
  movies: { en: "Films", ja: "映画", ko: "영화", "zh-Hant": "部電影", "zh-Hans": "部电影" },
  shows: { en: "Series", ja: "シリーズ", ko: "시리즈", "zh-Hant": "部劇集", "zh-Hans": "部剧集" },
  episodes: { en: "Episodes", ja: "エピソード", ko: "에피소드", "zh-Hant": "集", "zh-Hans": "集" },
  songs: { en: "Songs", ja: "曲", ko: "곡", "zh-Hant": "首歌", "zh-Hans": "首歌" },
  novels: { en: "Novels", ja: "小説", ko: "소설", "zh-Hant": "本小說", "zh-Hans": "本小说" },
  comics: { en: "Comics", ja: "マンガ", ko: "만화", "zh-Hant": "部漫畫", "zh-Hans": "部漫画" },
  most: { en: "Most watched", ja: "いちばん観た作品", ko: "가장 많이 본 작품", "zh-Hant": "看得最多", "zh-Hans": "看得最多" },
  episodeCount: { en: "{n} episodes", ja: "{n} 話", ko: "{n}화", "zh-Hant": "{n} 集", "zh-Hans": "{n} 集" },
  wall: { en: "The year in posters", ja: "ポスターで振り返る一年", ko: "포스터로 보는 한 해", "zh-Hant": "海報裡的這一年", "zh-Hans": "海报里的这一年" },
  months: { en: "Month by month", ja: "月ごとの記録", ko: "월별 기록", "zh-Hant": "每個月", "zh-Hans": "每个月" },
  busiest: { en: "{month} was the busiest, with {n} titles.", ja: "いちばん多かったのは{month}、{n} 作品。", ko: "가장 많이 본 달은 {month}, {n}편.", "zh-Hant": "{month}看得最多，共 {n} 部。", "zh-Hans": "{month}看得最多，共 {n} 部。" },
  titles: { en: "{month}: {n} titles", ja: "{month}：{n} 作品", ko: "{month}: {n}편", "zh-Hant": "{month}：{n} 部", "zh-Hans": "{month}：{n} 部" },
  music: { en: "On repeat", ja: "くり返し聴いた曲", ko: "반복해서 들은 노래", "zh-Hant": "單曲循環", "zh-Hans": "单曲循环" },
  plays: { en: "{n} plays", ja: "{n} 回再生", ko: "{n}회 재생", "zh-Hant": "播放 {n} 次", "zh-Hans": "播放 {n} 次" },
  books: { en: "The year in books", ja: "読んだ本", ko: "읽은 책", "zh-Hant": "讀過的書", "zh-Hans": "读过的书" },
  chapters: { en: "{n} chapters", ja: "{n} 章", ko: "{n}화", "zh-Hant": "{n} 章", "zh-Hans": "{n} 章" },
  first: { en: "First of the year", ja: "今年の一本目", ko: "올해의 첫 작품", "zh-Hant": "今年第一部", "zh-Hans": "今年第一部" },
  last: { en: "Most recent", ja: "いちばん最近", ko: "가장 최근 작품", "zh-Hant": "最近一部", "zh-Hans": "最近一部" },
  share: { en: "Share", ja: "共有", ko: "공유", "zh-Hant": "分享", "zh-Hans": "分享" },
  copy: { en: "Copy Link", ja: "リンクをコピー", ko: "링크 복사", "zh-Hant": "拷貝連結", "zh-Hans": "拷贝链接" },
  copied: { en: "Copied", ja: "コピーしました", ko: "복사됨", "zh-Hant": "已拷貝", "zh-Hans": "已拷贝" },
} satisfies Record<string, Record<RecapLang, string>>;

export const WISH = {
  from: { en: "A wish from {name}", ja: "{name}より", ko: "{name}님이 전하는 인사", "zh-Hant": "{name} 祝你", "zh-Hans": "{name} 祝你" },
  greeting: { en: "Happy New Year", ja: "良いお年を", ko: "새해 복 많이 받으세요", "zh-Hant": "新年快樂", "zh-Hans": "新年快乐" },
  wish: { en: "May {year} bring you good films, good songs and good books", ja: "{year}年も、いい映画と音楽と本に出会えますように", ko: "{year}년에도 좋은 영화와 음악, 책과 함께하세요", "zh-Hant": "願 {year} 年有好片、好歌和好書相伴", "zh-Hans": "愿 {year} 年有好片、好歌和好书相伴" },
};

// A personal recap (kind "profile"): not one year, but what someone wants to show of themselves. Says these in place of S.
export const P = {
  subtitle: { en: "On Yingxia", ja: "映匣にて", ko: "Yingxia에서", "zh-Hant": "在映匣", "zh-Hans": "在映匣" },
  recommended: { en: "You should watch", ja: "これ、観てほしい", ko: "꼭 봐야 할 작품", "zh-Hant": "推薦你看", "zh-Hans": "推荐你看" },
  wall: { en: "On my wall", ja: "わたしのポスター", ko: "나의 포스터", "zh-Hant": "我的海報牆", "zh-Hans": "我的海报墙" },
  books: { en: "On my shelf", ja: "わたしの本棚", ko: "나의 책장", "zh-Hant": "我的書架", "zh-Hans": "我的书架" },
  months: { en: "{year}, month by month", ja: "{year}年、月ごとの記録", ko: "{year}년 월별 기록", "zh-Hant": "{year} 年的每個月", "zh-Hans": "{year} 年的每个月" },
  closing: { en: "Watch with me", ja: "いっしょに観よう", ko: "같이 봐요", "zh-Hant": "一起看吧", "zh-Hans": "一起看吧" },
  end: { en: "Films, songs and books on Yingxia", ja: "映画も音楽も本も、映匣で", ko: "영화, 음악, 책을 Yingxia에서", "zh-Hant": "看片、聽歌、讀書，都在映匣", "zh-Hans": "看片、听歌、读书，都在映匣" },
} satisfies Record<string, Record<RecapLang, string>>;

// How wide text is in heavy type, in ems, near enough to pick a size before the page is drawn.
export const ems = (text: string) => [...text].reduce((sum, c) => sum + (/[\u2e80-\u9fff\uf900-\uffef]/.test(c) ? 1.02 : /[\uac00-\ud7af]/.test(c) ? 0.94 : /[ijlI.,'!|:;]/.test(c) ? 0.32 : /[mwMW@]/.test(c) ? 0.95 : c === " " ? 0.24 : /[A-Z0-9]/.test(c) ? 0.71 : /[a-z]/.test(c) ? 0.6 : 1.1), 0);
// What may not be parted: words, and each Chinese or Japanese letter with the mark after it.
export const pieces = (text: string) => text.match(/[\u2e80-\u9fff\uf900-\ufaff\uff66-\uff9f][\u3001\u3002\u30fc\uff01\uff0c\uff1f\u3041\u3043\u3045\u3047\u3049\u3063\u3083\u3085\u3087]*\s*|[^\s\u2e80-\u9fff\uf900-\ufaff\uff66-\uff9f]+\s*/g) ?? [text];
// The lines that let `text` be largest in a box `across` by `high`, and the size it then has, in the box's units.
export function fit(text: string, across: number, high: number, leading = 1, most = 5, wide = ems): { lines: string[]; size: number } {
  const parts = pieces(text), widest = Math.max(...parts.map((part) => wide(part.trim())));
  let best = { lines: [text], size: 0 };
  const total = wide(text);
  for (let n = 1; n <= Math.min(most, parts.length); n++) {
    // The narrowest measure that needs only n lines, so they come out even.
    let low = Math.max(widest, total / n), lines: string[] = [];
    for (; ; low *= 1.03) {
      lines = [""];
      for (const part of parts) { if (lines[lines.length - 1] && wide((lines[lines.length - 1] + part).trimEnd()) > low + 0.001) lines.push(part); else lines[lines.length - 1] += part; }
      if (lines.length <= n) break;
    }
    lines = lines.map((one) => one.trim());
    const size = Math.min(across / Math.max(...lines.map(wide)), high / (lines.length * leading));
    if (size > best.size * 1.04) best = { lines, size };
  }
  return best;
}

// The up, down, left and right buttons; the arrow keys do the same.
export const TURN = {
  up: { en: "Previous section", ja: "前のセクション", ko: "이전 섹션", "zh-Hant": "上一節", "zh-Hans": "上一节" },
  down: { en: "Next section", ja: "次のセクション", ko: "다음 섹션", "zh-Hant": "下一節", "zh-Hans": "下一节" },
  sound: { en: "Play Sound", ja: "音声を再生", ko: "소리 켜기", "zh-Hant": "打開聲音", "zh-Hans": "打开声音" },
  mute: { en: "Mute", ja: "消音", ko: "음소거", "zh-Hant": "靜音", "zh-Hans": "静音" },
  before: { en: "Previous", ja: "前へ", ko: "이전", "zh-Hant": "上一個", "zh-Hans": "上一个" },
  after: { en: "Next", ja: "次へ", ko: "다음", "zh-Hant": "下一個", "zh-Hans": "下一个" },
};
