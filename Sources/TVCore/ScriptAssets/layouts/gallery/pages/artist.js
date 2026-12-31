import { look, colors } from "../shared/look.js";
import { glow, side } from "../shared/blocks.js";

// The photo in a ring, the name under it, then the albums before the songs.
export default ({ page }) => {
  const c = colors(page);
  return VStack({ spacing: look.gap },
    Artwork({ size: 190 }).padding(8).overlay(Circle().fill("#00000000").stroke("accent", 3)).padding({ top: 12 }),
    Text(page.title.name, { align: "center" }).font(32, "heavy").color(c.ink).padding({ horizontal: look.side }),
    side(Actions()),
    side(Albums()),
    side(Songs()),
    side(About()),
  ).padding({ bottom: 40 }).background(glow(page));
};
