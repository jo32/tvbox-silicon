import type { Source } from "./agent.ts";
import type { MediaType } from "./tmdb.ts";

// Prefetch: before the model's first turn the Worker runs the searches the model would start with — the cleaned title
// and the title as the source gives it, as a series and/or a movie — and hands their results over in the first
// message, so a clear match can be submitted in one turn. The model still decides everything.
// PREFETCH_PERCENT (wrangler.jsonc) of titles get it, by a stable hash of the cache key; matches.variant records which
// ('prefetch' or 'control') so the two can be compared.

const DECOR = /[\p{Extended_Pictographic}\u2500-\u259F\u25A0-\u25FF\u2B00-\u2BFF\uFE0F\u200D★☆✔✓✅⚡❤♥]/gu;
const BRACKETS = /【[^】]*】|\[[^\]]*\]|（[^）]*）|\([^)]*\)|「[^」]*」|〔[^〕]*〕|〖[^〗]*〗/g;
const NAMED = /《([^》]+)》/;
const NUMBER = "[0-9一二三四五六七八九十百千零两〇]+";
const MARKERS: RegExp[] = [
  // 第二季, 第1-3季, 第一至三季, 第200话, 第八期
  new RegExp(`第\\s*${NUMBER}\\s*(?:[至到\\-~～]\\s*${NUMBER}\\s*)?[季部集话話期回篇章卷]`, "g"),
  /\b(?:season|series)\s*\d+\b/gi,
  /\bS\d{1,2}(?:\s*[-~]\s*S?\d{1,2})?(?:E\d{1,4})?\b/gi,
  /\bEP?\d{1,4}\b/gi,
  // 全30集, 共8集, 40集全, 更新至16集, 更至16集, 更46集, 更11.13, 完结…
  /(?:全|共)\s*\d+\s*[集季话期]|\d+\s*集全|更新?(?:至|到)?\s*第?\s*\d+(?:\.\d+)?\s*[集话期]?|全集|完结|完結|大结局|大結局|最新一期|超前完结|超前点映|先行版|抢先版/g,
  /(?:^|(?<=[\s.·_\-]))\d+\s*[集话話期](?=$|[\s.·_\-])/g,
  // Resolution and file tags.
  /\b(?:[248]K|HDR10\+?|HDR|SDR|UHD|FHD|HD|1080[PI]?|2160P|720P|480P|\d{2,3}\s?FPS|WEB-?DL|WEB-?Rip|BluRay|Blu-ray|REMUX|HEVC|AVC|x26[45]|H\.?26[45]|AAC|DDP?(?:\d\.\d)?|DTS|Atmos|DoVi)\b/gi,
  /(?:国语|國語|粤语|粵語|普通话|普通話|原声|原聲|台配|港配|双语|雙語|中英双字|中英字幕|中文字幕|简体中文字幕|繁体中文字幕)版?|中字|简中|繁中|简繁|国音|双音轨|多音轨|蓝光原盘|原盘|高码率|完整版|高清|超清|蓝光|藍光|臻彩|杜比视界|杜比視界|高码|高碼|无水印|無水印|纯净版?|资源|未删减|无删减|未刪減|無刪減|导演剪辑版|加长版|特别版|修复版|珍藏版|收藏版|深度修复|电影解说|剧场版|劇場版/g,
  // Cloud-drive listings: "7天前", "提取码：6666", "名称：".
  /\d+\s*(?:天|小时|分钟|个月|月|周)前|今天|昨天|前天|提取码[:：]?\s*\w*|名称[:：]/g,
];
const MAX_LENGTH = 100;
const TRIM = /^[\s\-_·.,，。:：!！~～、|｜/／+&]+|[\s\-_·.,，。:：!！~～、|｜/／+&]+$/g;

function tidy(text: string): string {
  return text.replace(/\s+/g, " ").replace(TRIM, "").trim();
}

/** A title without its season, episode, edition, language and file tags. */
export function cleanTitle(text: string): string {
  let value = text;
  for (const marker of MARKERS) value = value.replace(marker, " ");
  value = tidy(value);
  value = tidy(value.replace(/\s[.·]+(?=\s)/g, " "));
  // A trailing year ("一点就到家 2020", "空枪.2026"), unless the year is the whole name ("2012").
  const withoutYear = tidy(value.replace(/[\s.]+(?:19|20)\d\d$/, ""));
  return withoutYear || value;
}

/** The title the way TMDB names works: 《》's name when there is one, else the title without bracketed tags (【国语中字】,
 * (4K)), season and episode markers, edition, language and file tags. A title that is all brackets
 * (【野兽之心】【4K】) gives its first bracket that holds a name. */
export function searchTitle(title: string): string {
  let value = title.normalize("NFKC").replace(DECOR, " ");
  // A release name: "中国通史.第007集.殷商兴亡.2016.YTB-DL.1080p" → "中国通史".
  const parts = value.split(".");
  if (parts.length >= 3 && /\p{Script=Han}/u.test(parts[0])) value = parts[0];
  // A Latin release name: "The.Super.Mario.Bros.Movie.2023.UHD.BluRay" → "The Super Mario Bros Movie".
  const release = /^([^\p{Script=Han}]*?[A-Za-z][^\p{Script=Han}]*?)[\s.]+(?:19|20)\d\d[\s.].*\b(?:1080p|2160p|720p|WEB-?DL|BluRay|REMUX|UHD|HDR)\b/iu.exec(value);
  if (release) value = release[1].replace(/\./g, " ");
  const named = NAMED.exec(value)?.[1];
  if (named && cleanTitle(named)) return cleanTitle(named).slice(0, MAX_LENGTH);
  const cleaned = cleanTitle(value.replace(BRACKETS, " "));
  if (cleaned.replace(/[\d\s]/g, "").length >= 2) return cleaned.slice(0, MAX_LENGTH);
  // Only 【】 and [] hold names; () holds tags or other names (剧版, 粤).
  const bracketed = (value.match(/【[^】]*】|\[[^\]]*\]|〖[^〗]*〗/g) ?? [])
    .map((part) => cleanTitle(part.slice(1, -1).replace(/\([^)]*\)|（[^）]*）/g, " ")))
    .find((part) => part.replace(/[\d\s]/g, "").length >= 2);
  return (bracketed || cleaned).slice(0, MAX_LENGTH);
}

export interface PlannedSearch {
  query: string;
  type: MediaType;
}

/** The searches to run before the model's first turn: the cleaned title, then the title as given when it differs; as
 * the source's type, or as both a series and a movie when it doesn't say. */
export function plannedSearches(source: Pick<Source, "title" | "type">): PlannedSearch[] {
  const raw = tidy(source.title.normalize("NFKC")).slice(0, MAX_LENGTH);
  const queries = [...new Set([searchTitle(source.title), raw].filter(Boolean))];
  const types: MediaType[] = source.type === "tv" || source.type === "movie" ? [source.type] : ["tv", "movie"];
  return queries.flatMap((query) => types.map((type) => ({ query, type })));
}

export type Variant = "prefetch" | "control";

/** Which variant a title gets: the same every time for the same cache key (FNV-1a), `percent` of keys prefetch. */
export function variantFor(key: string, percent: number): Variant {
  let hash = 0x811c9dc5;
  for (const char of key) {
    hash ^= char.codePointAt(0)!;
    hash = Math.imul(hash, 0x01000193) >>> 0;
  }
  return hash % 100 < Math.min(Math.max(percent || 0, 0), 100) ? "prefetch" : "control";
}
