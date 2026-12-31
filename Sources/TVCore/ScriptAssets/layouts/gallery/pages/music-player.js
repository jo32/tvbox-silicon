import { look } from "../shared/look.js";

// The record and the turntable are in scenes/turntable.js; here are the words over them and what a hand needs.
const DARK = "#ffffff14", SOFT = "#ffffff9c";

const title = (page, large) => HStack({ spacing: 8, align: "top" },
  VStack({ align: "leading", spacing: 3 },
    Text(page.song.artist || " ", { lines: 1 }).font(15, "medium").color(SOFT),
    Text(page.song.name, { lines: large ? 2 : 1 }).font(large ? 30 : 24, "bold").color("#ffffff"),
    HStack({ spacing: 8 }, page.song.album && Text(page.song.album, { lines: 1 }).font(13).color("#ffffff70"), Format()),
  ).frame({ width: "fill", align: "leading" }),
  Favorite(), Menu(),
);

const controls = (page) => VStack({ spacing: 0 }, Scrubber(), Status(), Transport(), Options());

// The song after this one; a tap opens the queue.
const after = (page) => {
  const song = page.upNext[0];
  return song && HStack({ spacing: 10 },
    Cover(song, { ratio: 1, radius: 16 }).width(32),
    Text(song.name, { lines: 1 }).font(14, "semibold").color("#ffffff"),
    Text(song.artist, { lines: 1 }).font(13).color(SOFT),
    Spacer(),
    Icon("list.bullet").size(13).color(SOFT),
  ).padding({ left: 7, right: 16, vertical: 7 }).background(Capsule().fill(DARK)).onTap(() => page.show("queue"));
};

export default ({ page }) => {
  const panel = page.panel === "lyrics" ? Lyrics() : page.panel === "queue" ? Queue() : null, back = () => page.show(null);
  // Without the scene (it needs ThreeRT) the cover stands there.
  const middle = page.scene ? SceneSpace().align("center") : Artwork().align("center").padding({ vertical: 12 });
  if (page.sideways) return HStack({ spacing: 26 },
    panel ?? middle,
    VStack({ spacing: 10 }, Spacer(), title(page), controls(page), Spacer()).width("fill"),
  ).padding({ horizontal: 24 });
  return VStack({ spacing: 12 },
    panel ? [HStack({ spacing: 12 }, Artwork({ size: 58 }).onTap(back), Heading()), panel.align("center")] : [title(page, true).padding({ top: 6 }), middle, after(page)],
    controls(page),
  ).padding({ horizontal: look.side + 4 }).maxWidth(page.wide ? 640 : "fill");
};
