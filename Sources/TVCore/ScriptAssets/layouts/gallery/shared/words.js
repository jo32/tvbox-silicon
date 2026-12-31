// The words that aren't in the data, in the app's languages.
const ALL = {
  en: { details: "Details", movie: "Movie", tv: "TV", resume: "Continue", left: (n) => `${n} min left`, trending: "Trending This Week", empty: "Nothing here yet", hint: "What you watch and your favorites show up on this page.", search: "Search" },
  hans: { details: "详情", movie: "电影", tv: "剧集", resume: "继续播放", left: (n) => `剩余 ${n} 分钟`, trending: "本周热门", empty: "还没有内容", hint: "看过的视频和收藏会出现在这里。", search: "搜索" },
  hant: { details: "詳情", movie: "電影", tv: "劇集", resume: "繼續播放", left: (n) => `剩餘 ${n} 分鐘`, trending: "本週熱門", empty: "還沒有內容", hint: "看過的影片和收藏會出現在這裡。", search: "搜尋" },
  ja: { details: "詳細", movie: "映画", tv: "テレビ", resume: "続きから再生", left: (n) => `残り${n}分`, trending: "今週の人気", empty: "まだ何もありません", hint: "視聴した作品とお気に入りがここに表示されます。", search: "検索" },
  ko: { details: "상세 정보", movie: "영화", tv: "TV", resume: "이어보기", left: (n) => `${n}분 남음`, trending: "이번 주 인기", empty: "아직 아무것도 없습니다", hint: "시청한 영상과 즐겨찾기가 여기에 표시됩니다.", search: "검색" },
};
export function words(page) {
  const language = (page.data ?? page).language ?? "en";
  return ALL[/^zh/.test(language) ? (/TW|HK|Hant/.test(language) ? "hant" : "hans") : language.slice(0, 2)] ?? ALL.en;
}
// "2026 · Movie · Drama, Comedy"
export const facts = (item, say) => [item.year, say[item.kind], (item.genres ?? "").split(/\s*[/,、·]\s*/).filter(Boolean).slice(0, 2).join(", ")].filter(Boolean).join(" · ");
export function clock(seconds) {
  const s = Math.max(0, Math.round(seconds || 0)), two = (n) => String(n).padStart(2, "0"), hours = Math.floor(s / 3600);
  return hours ? `${hours}:${two(Math.floor(s / 60) % 60)}:${two(s % 60)}` : `${Math.floor(s / 60)}:${two(s % 60)}`;
}
