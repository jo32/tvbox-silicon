import { look } from "../shared/look.js";
import { glow, side } from "../shared/blocks.js";

const SIZE = 236;

// The record looks out of its sleeve, further while it plays.
const record = (page, playing) => ZStack(
  Circle().fill(Gradient("#2a2a2e", "#0a0a0b")),
  [0.9, 0.78, 0.66, 0.54].map((part) => Circle().fill("#00000000").stroke("#ffffff14", 1).width(SIZE * 0.96 * part)),
  Cover(page.title, { ratio: 1, radius: 1000 }).width(SIZE * 0.36),
  Circle().fill("#0a0a0b").width(9),
).frame({ width: SIZE * 0.96, height: SIZE * 0.96 }).offset(playing ? SIZE * 0.42 : SIZE * 0.2);

export default ({ page }) => {
  const playing = page.items.some((song) => song.current);
  return VStack({ spacing: look.gap },
    page.scene ? SceneSpace().height(page.wide ? 420 : 330)
      : ZStack(record(page, playing), Artwork({ size: SIZE })).offset(playing ? -SIZE * 0.2 : -SIZE * 0.1).padding({ top: 12, bottom: 6 }).width("fill"),
    side(Heading()),
    side(Actions().frame({ width: "fill", align: "leading" })),
    side(Songs()),
    side(About()),
    side(Related()),
  ).padding({ bottom: 40 }).background(page.scene ? "#00000000" : glow(page));
};
