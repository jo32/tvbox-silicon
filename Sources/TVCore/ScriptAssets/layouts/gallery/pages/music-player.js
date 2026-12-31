import { look } from "../shared/look.js";

// The cover, or the lyrics or the queue in its place, over a plate with everything a hand needs.
const plate = (page) => VStack({ spacing: 0 }, Scrubber(), Status(), Transport(), Options())
  .padding({ horizontal: 18, top: 16, bottom: 8 }).glass({ radius: 34 });

// The song after this one; a tap opens the queue.
const after = (page) => {
  const song = page.upNext[0];
  return song && HStack({ spacing: 10 },
    Cover(song, { ratio: 1, radius: 7 }).width(36),
    VStack({ align: "leading", spacing: 1 }, Text(song.name, { lines: 1 }).font(14, "semibold"), Text(song.artist, { lines: 1 }).font(12).color("#ffffffa0")),
    Spacer(),
    Icon("list.bullet").size(14).color("#ffffffa0"),
  ).padding({ horizontal: 10, vertical: 8 }).background(RoundedRectangle(14).fill("#ffffff1a")).onTap(() => page.show("queue"));
};

export default ({ page }) => {
  const panel = page.panel === "lyrics" ? Lyrics() : page.panel === "queue" ? Queue() : null;
  const back = () => page.show(null);
  if (page.sideways) return HStack({ spacing: 26 },
    panel ?? Artwork().onTap(() => page.show("lyrics")),
    VStack({ spacing: 10 }, Spacer(), Heading(), plate(page)).width("fill"),
  ).padding({ horizontal: 24 });
  return VStack({ spacing: 14 },
    panel ? [HStack({ spacing: 12 }, Artwork({ size: 58 }).onTap(back), Heading()), panel.align("center")]
      : [Spacer(), Artwork().onTap(() => page.show("lyrics")).padding({ horizontal: 14 }), Spacer(), Heading(), after(page)],
    plate(page),
  ).padding({ horizontal: look.side }).maxWidth(page.wide ? 640 : "fill");
};
