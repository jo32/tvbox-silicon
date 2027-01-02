// What plays in a layout's preview, without sound: real albums whose artists share them under CC BY 4.0. The page of the layout
// (worker/layout.ts, ALBUMS) names them and who made the covers; a new one goes there too.
import letYourselfBeHuge from "./covers/let-yourself-be-huge.jpg?inline";
import slamFunk from "./covers/slam-funk.jpg?inline";
import unending from "./covers/unending.jpg?inline";
import theWake from "./covers/the-wake.jpg?inline";
import cylinders from "./covers/cylinders.jpg?inline";
import librarySongs6 from "./covers/library-songs-6.jpg?inline";

export type Song = { name: string; artist: string; album: string; duration: number; cover: string };

export const SONGS: Song[] = [
  { name: "Explore, be curious", artist: "Cloudkicker", album: "Let Yourself Be Huge", duration: 332, cover: letYourselfBeHuge },
  { name: "Caught In The Beat", artist: "Broke For Free", album: "Slam Funk", duration: 263, cover: slamFunk },
  { name: "Night", artist: "Cloudkicker", album: "Unending", duration: 139, cover: unending },
  { name: "Invisible Light", artist: "Josh Woodward", album: "The Wake", duration: 251, cover: theWake },
  { name: "Cylinder Five", artist: "Chris Zabriskie", album: "Cylinders", duration: 174, cover: cylinders },
  { name: "Helios", artist: "Scott Buckley", album: "Library Songs 6", duration: 358, cover: librarySongs6 },
];

/** Nobody's words: most of these songs have none. */
export const LINES: Record<string, string[]> = {
  "en": ["These are sample lyrics", "Each line lights up in time", "Tap a line to jump to it", "Your own songs look like this"],
  "ja": ["これはサンプルの歌詞です", "曲に合わせて一行ずつ光ります", "行をタップするとそこへ移動します", "あなたの曲もこのように表示されます"],
  "ko": ["이것은 예시 가사입니다", "노래에 맞춰 한 줄씩 밝아집니다", "줄을 탭하면 그 부분으로 이동합니다", "내 노래도 이렇게 표시됩니다"],
  "zh-Hant": ["這是示範歌詞", "每一行會隨著歌曲亮起", "點一行就能跳到那裡", "你的歌曲也會這樣顯示"],
  "zh-Hans": ["这是示例歌词", "每一行会随着歌曲亮起", "点一行就能跳到那里", "你的歌曲也会这样显示"],
};

/** A song's cover as a data: address; the frame has no other way to get one. */
export const cover = (index: number): string => SONGS[index]?.cover ?? "";
