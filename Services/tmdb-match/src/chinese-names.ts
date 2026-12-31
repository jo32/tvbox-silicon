// Chinese names for titles TMDB's lists give in English (#11328). A list asked for in zh-CN carries TMDB's zh-CN name or, where
// nobody wrote one, the English or original one, though the title may well have a Hong Kong or Taiwan name, or a Chinese one
// among its alternative titles. Those are only on the title's own page: it is read once for each title without one.
import { type MediaType, type TMDB } from "./tmdb.ts";

const list = (value: unknown): any[] => (Array.isArray(value) ? value : []);
const REGIONS: Record<string, string[]> = { "zh-CN": ["CN", "SG", "TW", "HK"], "zh-TW": ["TW", "HK", "CN", "SG"], "zh-HK": ["HK", "TW", "CN", "SG"] };

/** Chinese characters, and no kana or Hangul: a Japanese or Korean name is not a Chinese one. */
export const isChinese = (name: string) => /\p{Script=Han}/u.test(name) && !/[\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}]/u.test(name);

/** The best Chinese name on a title's page: its translations first, the viewer's own region before the others. */
export function chineseName(page: any, type: MediaType, language: string): string | null {
  const regions = REGIONS[language] ?? [];
  const translations = list(page?.translations?.translations).filter((x) => x?.iso_639_1 === "zh");
  const others = list(page?.alternative_titles?.results ?? page?.alternative_titles?.titles);
  const names = [
    ...regions.map((region) => translations.find((x) => x.iso_3166_1 === region)?.data?.[type === "tv" ? "name" : "title"]),
    ...regions.flatMap((region) => others.filter((x) => x?.iso_3166_1 === region).map((x) => x.title)),
  ];
  const name = names.find((name) => typeof name === "string" && isChinese(name));
  return name ? name.trim().slice(0, 200) : null;
}

/**
 * Gives `titles` their Chinese names where they lack one, for a Chinese viewer. At most `most` pages are read, the first titles
 * first, six at a time; a page that can't be read leaves the name as it was.
 */
export async function nameInChinese<T>(tmdb: TMDB, titles: T[], language: string, title: (value: T) => { type: MediaType; id: number; name: string }, rename: (value: T, name: string) => void, most = 60): Promise<void> {
  if (!REGIONS[language]) return;
  const missing = new Map<string, T[]>();
  for (const value of titles) {
    const { type, id, name } = title(value);
    if (isChinese(name)) continue;
    const key = `${type}/${id}`;
    const same = missing.get(key);
    if (same) same.push(value); else if (missing.size < most) missing.set(key, [value]);
  }
  const queue = [...missing.entries()];
  await Promise.all(Array.from({ length: 6 }, async () => {
    for (let next = queue.shift(); next; next = queue.shift()) {
      const [key, same] = next;
      const page = await tmdb.get(`/${key}`, { language, append_to_response: "alternative_titles,translations" }).catch(() => null);
      const name = chineseName(page, title(same[0]).type, language);
      if (name) for (const value of same) rename(value, name);
    }
  }));
}

/** The same for the works every catalog list is made of. */
export const nameWorks = <T extends { id: number; mediaType: MediaType; name: string }>(tmdb: TMDB, works: T[], language: string, most?: number) =>
  nameInChinese(tmdb, works, language, (work) => ({ type: work.mediaType, id: work.id, name: work.name }), (work, name) => { work.name = name; }, most);
