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

// The up, down, left and right buttons; the arrow keys do the same.
export const TURN = {
  up: { en: "Previous section", ja: "前のセクション", ko: "이전 섹션", "zh-Hant": "上一節", "zh-Hans": "上一节" },
  down: { en: "Next section", ja: "次のセクション", ko: "다음 섹션", "zh-Hant": "下一節", "zh-Hans": "下一节" },
  sound: { en: "Play Sound", ja: "音声を再生", ko: "소리 켜기", "zh-Hant": "打開聲音", "zh-Hans": "打开声音" },
  mute: { en: "Mute", ja: "消音", ko: "음소거", "zh-Hant": "靜音", "zh-Hans": "静音" },
  before: { en: "Previous", ja: "前へ", ko: "이전", "zh-Hant": "上一個", "zh-Hans": "上一个" },
  after: { en: "Next", ja: "次へ", ko: "다음", "zh-Hant": "下一個", "zh-Hans": "下一个" },
};
