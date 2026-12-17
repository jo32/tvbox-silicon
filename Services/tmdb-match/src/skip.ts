import type { Source } from "./agent.ts";

// Titles TMDB doesn't list, answered "not found" without asking the model. Adult videos made up most of the model's
// work and cost, and they end "not found" (December 2026: 84% of runs were "not found", most of them adult videos).
// Only clear signs count, so a real film or series isn't skipped: the rules were checked against every answer kept
// in `matches` (test/skip.test.ts has the cases).

// A Japanese adult video's code: letters, a dash and its number (MIAA-087, FC2-PPV-1234567), or its 3-digit-prefixed
// form (300MIUM-123). Years (ABC-2024) are not codes, and neither are release tags in brackets ([CHD-50358] on a
// 4K disc copy), which are taken out first.
const CODE = /(?:^|[^A-Za-z0-9])(?:FC2-?PPV-?\d{5,8}|\d{3}[A-Z]{2,6}-\d{3,4}|[A-Z]{2,6}-(?!(?:19|20)\d\d(?!\d))\d{3,5})(?![A-Za-z0-9])/;
// Without the dash (CAWD884), but not inside a file name (WEB-DLAAC868) or a chart (TOP100).
const CODE_NO_DASH = /(?:^|[^A-Za-z0-9.\-])(?!TOP\d)[A-Z]{3,5}(?!(?:19|20)\d\d(?!\d))\d{3,4}(?![A-Za-z0-9])/;
const BRACKETS = /\[[^\]]*\]|【[^】]*】/g;
// Words only explicit videos use. Words that also name real films and series are left out (风骚律师, 屌丝男士, 富贵逼人,
// 和机器人啪啪啪…, 换妻俱乐部, 无法隐藏的本能：偷拍, 海角七号), and so is 中出, which ordinary words contain (家中出).
const EXPLICIT = [
  "内射", "內射", "口交", "乳交", "足交", "无套", "無套", "约炮", "淫水", "骚穴", "骚逼", "肉棒", "潮吹", "爆操",
  "狂操", "操逼", "吞精", "鸡巴", "私拍", "反差婊", "嫩穴", "抽插", "精液", "射精", "露脸", "成人短剧",
  "爆乳", "美乳", "浪叫", "叫床", "轮奸", "自拍", "泄密", "素人", "打飞机", "白浆", "干炮", "91制片", "破处",
];
// A source's own category (its type or genre tags) for adult videos or short dramas.
const ADULT_CATEGORY = /成人|自拍|偷拍|有码|无码|有碼|無碼|番号|番號|网黄|網黃|色情|情色|福利姬/;
// Only the category says so: a title with 短剧 in it is as often a video about short dramas.
const SHORT_DRAMA = /短剧|短劇|微剧|微劇|竖屏剧|豎屏劇/;

/** Why TMDB won't have this video, or null when the model should look it up. */
export function skipReason(source: Pick<Source, "title" | "category">): string | null {
  const title = source.title ?? "";
  const category = source.category ?? "";
  const bare = title.replace(BRACKETS, " ");
  if (CODE.test(bare) || CODE_NO_DASH.test(bare)) return "Skipped: an adult video code; TMDB doesn't list adult videos.";
  if (EXPLICIT.some((word) => title.includes(word)) || ADULT_CATEGORY.test(category)) return "Skipped: an adult video; TMDB doesn't list adult videos.";
  if (SHORT_DRAMA.test(category)) return "Skipped: a short drama; TMDB lists almost none.";
  return null;
}
